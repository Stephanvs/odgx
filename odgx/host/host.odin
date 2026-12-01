// Package host is the imperative shell. It owns the loop, the OS windows, the
// GPU device, and the shared services, and it runs ui.frame for a window only
// when that window needs one. Applications call init, open_window, run, waker,
// and window_of; the rest of this package is wiring.
//
// The path from an OS event to pixels:
//   platform.pump            OS message -> ui.Event, tagged with its window
//   tick                     events -> that window's queue; decide which windows are due
//   run_frame                ui.frame(cx, Frame_Input, build, user) -> Frame_Result
//                              route (prev frame) -> build -> layout -> paint -> draw.List
//   gpu.upload               atlas pixels from the list
//   gpu.retained_sync        retained layers' dirty ranges
//   gpu.render               the list's commands -> the swap chain -> present
//   platform.window_publish  cursor, IME caret, hit regions for the next OS question
//
// Files of this package:
//   host.odin      Host, the loop, windows, wakers, window actions, the move to the
//                  hardware device, device-loss recovery
//   schedule.odin  the loop's decisions as pure procedures: which windows are due,
//                  how long to wait, whether to present
//   script.odin    the line format of ODGX_SCRIPT and ODGX_RECORD
//   observe.odin   ODGX_TRACE, ODGX_CAPTURE, ODGX_SCRIPT, and ODGX_RECORD at run time
package host

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:time"
import "odgx:draw"
import "odgx:gpu"
import "odgx:platform"
import "odgx:text"
import "odgx:ui"

MAX_WINDOWS :: platform.MAX_WINDOWS

// The services the host owns when the application does not inject its own.
Owned :: struct {
	fonts:  text.Font_Set,
	theme:  ui.Theme,
	keymap: ui.Keymap,
	store:  draw.Retained_Store,
}

// The host must not move after init: platform callbacks and wakers point at it.
// Keep it in main's frame, as the examples do.
//
// The fields are `platform_layer` and `text_system`, not `platform` and `text`:
// inside a struct, a field named after an imported package hides that package
// from every field declared after it.
Host :: struct {
	platform_layer: platform.Platform,
	device:         ^gpu.Device, // what every window draws with; nil until the first window needs it: see device_ready
	creation:       ^gpu.Device_Creation, // the device init started; nil once device_ready has it
	// The software-first start. The hardware device being created while the
	// windows draw on the software device; nil once it is there. Then the
	// software device, while a window still shows a frame of it; nil once every
	// window has presented on the hardware device.
	upgrade:        ^gpu.Device_Creation,
	retired:        ^gpu.Device,
	text_system:    text.System,
	atlas:          text.System_Desc, // text_desc of the host's Desc: the atlas shape of the text system and of every device
	fonts:          ^text.Font_Set,
	theme:          ^ui.Theme,
	keymap:         ^ui.Keymap,
	store:          ^draw.Retained_Store,
	owned:          Owned,
	adapter:        gpu.Adapter, // what a recovery recreates the device on
	limits:         ui.Limits,
	windows:        [MAX_WINDOWS]Window_Slot,
	wake_cells:     [MAX_WINDOWS]Wake_Cell, // written by init only: wakers read them from any thread
	rung:           u64, // atomic: bit i set by a waker for window slot i
	inbox:          [dynamic]platform.Event_Out,
	event_arena:    virtual.Arena, // event strings; reset when every queued event is consumed
	in_tick:        bool,
	quit:           bool,
	failure:        Error, // why `run` stopped early; nil on a normal exit
	recoveries:     int, // device-loss recoveries in a row without a successful present
	capture_dir:    string,
	trace:          bit_set[Trace], // what ODGX_TRACE asked for
	observe:        Observe, // what ODGX_CAPTURE, ODGX_SCRIPT, and ODGX_RECORD asked for
}

Window :: distinct u32 // (generation << 8) | slot index; 0 = invalid

// Wakers point here. A cell names a slot, not a window, and it lives as long
// as the host, so a waker stays safe to ring after its window closed. A ring
// for a window that has closed is dropped: its slot is dead, and opening a
// newer window in the slot clears what was rung before. A ring made after the
// slot holds a newer window cannot be told apart from that window's own, and
// costs it one frame, which presents nothing unless the window changed.
Wake_Cell :: struct {
	host:  ^Host,
	index: u32,
}

Window_Slot :: struct {
	alive:       bool,
	generation:  u32,
	os:          platform.Window,
	surface:     gpu.Surface,
	// On h.retired: what the window shows until its first present on h.device. 0 = none.
	retired_surface: gpu.Surface,
	cx:          ui.Context,
	build:       ui.Build_Proc,
	user:        rawptr,
	events:      [dynamic]ui.Event, // queued, oldest first
	next:        ui.Next_Frame,
	presented:   u64, // hash of the last frame actually presented in this window
	finished_ns: i64, // when the window's last frame was presented or dropped
	pending:     Frame_Reasons, // First, Window, Wake: why the window wants a frame besides its events and its last Next_Frame
	shown:       bool, // platform.window_show was called, after its first presented frame
	// The window's last frame set Next_Frame.asap and asked platform.window_refresh
	// for the next refresh, whose signal this is (nil when the platform has none).
	refresh_asked:  bool,
	refresh_signal: rawptr,
	// The id of the window's dialog request that has no answer yet; 0 = none.
	dialog:         ui.Id,
}

Desc :: struct {
	app_name:    string,
	fonts:       ^text.Font_Set, // nil = text.font_set_load_default
	icon_font:   []u8, // the application's icon font, added to the Icons stack of the host's own font set; empty = none; ignored when `fonts` is given
	theme:       ^ui.Theme, // nil = zero-initialized presentation settings
	keymap:      ^ui.Keymap, // nil = the framework defaults only
	store:       ^draw.Retained_Store, // nil = an internal store
	adapter:     gpu.Adapter,
	// With adapter = .Hardware, the first frame waits for the hardware device.
	// false: the first frame comes from the software device, which is ready far
	// sooner, and every window moves to the hardware device once that is ready,
	// in a frame that nobody sees change. Ignored with adapter = .Software.
	wait_for_hardware: bool,
	limits:      ui.Limits,
	capture_dir: string, // where F12 (or ODGX_CAPTURE) writes presented frames as PNG
	// The Color atlas, whose pages pictures share with color glyphs: how many
	// pages, and their side in texels. One description made from these
	// (text_desc) feeds the text system and every GPU device, so the two
	// cannot disagree. A page holds a picture level of at most its side less
	// 2. The text system adds pages as they fill, and a GPU device holds every
	// page from the start: 4 MiB per page of 1024. 0 = 2 pages of 1024. A count
	// is brought into 1 ..= text.MAX_PAGES and a side into 64 ..= 4096.
	// gpu.capture_list and gpu.reference_render draw with the default shape only.
	color_atlas_pages:     int,
	color_atlas_page_size: i32,
}

// The text system's description for `desc`: the atlas shape that the text
// system and every GPU device of a host are made from.
text_desc :: proc(desc: Desc) -> text.System_Desc {
	return {
		mono_page_size  = 2048,
		mono_pages_max  = 8,
		color_page_size = clamp(desc.color_atlas_page_size, 64, 4096) if desc.color_atlas_page_size != 0 else 1024,
		color_pages_max = clamp(desc.color_atlas_pages, 1, text.MAX_PAGES) if desc.color_atlas_pages != 0 else 2,
	}
}

Error :: union #shared_nil {
	platform.Error,
	gpu.Error,
	text.Error,
	ui.Error,
	Script_Error,
}

// Starts the creation of the GPU device on a thread of its own, then the
// platform and the text system. The device takes the longest, so the first
// open_window waits for it only after its window has opened. Unless
// desc.wait_for_hardware, that is the software device, and the hardware device
// is created on another thread meanwhile: see move_to_hardware. Nothing is
// shown yet. On an error the host holds nothing.
init :: proc(h: ^Host, desc: Desc) -> (err: Error) {
	h^ = {
		adapter     = desc.adapter,
		limits      = desc.limits,
		capture_dir = desc.capture_dir,
		atlas       = text_desc(desc),
	}
	h.observe.startup.lap = platform.process_start_ns()
	startup_lap(h, .Before_Init)
	for &cell, i in h.wake_cells {cell = {host = h, index = u32(i)}}
	if e := observe_init(h); e != .None {
		observe_destroy(h)
		h^ = {}
		return e
	}
	// On Linux a window draws through the platform's one OpenGL context, so
	// there is no second device to show the first frame with.
	software_first := desc.adapter == .Hardware && !desc.wait_for_hardware && ODIN_OS != .Linux
	h.creation = gpu.device_create_start(device_desc(h, .Software if software_first else desc.adapter))
	defer if err != nil {destroy(h)}
	platform.init(&h.platform_layer, {app_name = desc.app_name, on_modal_tick = modal_tick, user = h, hidden = h.observe.hidden}) or_return
	// After platform.init: the creating thread wakes the loop through the platform.
	if software_first {h.upgrade = gpu.device_create_start(device_desc(h, .Hardware), upgrade_ready, h)}
	startup_lap(h, .Platform)

	h.fonts = desc.fonts
	if h.fonts == nil {
		h.fonts = &h.owned.fonts
		text.font_set_load_default(h.fonts) or_return
		if len(desc.icon_font) > 0 {text.font_set_add_face(h.fonts, .Icons, desc.icon_font) or_return}
	}
	startup_lap(h, .Fonts)
	text.system_init(&h.text_system, h.fonts, h.atlas) or_return
	startup_lap(h, .Text_System)
	h.theme = desc.theme
	if h.theme == nil {
		h.theme = &h.owned.theme
	}
	h.keymap = desc.keymap
	if h.keymap == nil {
		ui.keymap_init(&h.owned.keymap, ui.DEFAULT_OS)
		ui.keymap_add_defaults(&h.owned.keymap)
		h.keymap = &h.owned.keymap
	}
	h.store = desc.store
	if h.store == nil {
		draw.retained_store_init(&h.owned.store)
		h.store = &h.owned.store
	}
	startup_lap(h, .Services)
	return nil
}

// The device's atlas arrays have the shape of the text system's, h.atlas. The
// device is created before the text system exists, so both read that record.
@(private)
device_desc :: proc(h: ^Host, adapter: gpu.Adapter) -> gpu.Device_Desc {
	return {
		adapter         = adapter,
		mono_page_size  = h.atlas.mono_page_size,
		mono_pages      = h.atlas.mono_pages_max,
		color_page_size = h.atlas.color_page_size,
		color_pages     = h.atlas.color_pages_max,
		max_instances   = clamp(h.limits.max_instances, 0, gpu.MAX_INSTANCES),
	}
}

// The device init started, finished when a window first needs it. When that
// creation failed, each later window tries again.
@(private)
device_ready :: proc(h: ^Host) -> Error {
	if h.creation != nil {
		creation := h.creation
		h.creation = nil
		h.device = gpu.device_create_finish(creation) or_return
	}
	if h.device == nil {h.device = gpu.device_create(device_desc(h, h.adapter)) or_return}
	return nil
}

// Runs on the thread that created the hardware device: the loop moves the windows.
@(private)
upgrade_ready :: proc "contextless" (data: rawptr) {
	platform.wake(&(^Host)(data).platform_layer)
}

// The hardware device is there: every window moves to it. Each window keeps
// showing its last frame of the software device until its next frame is
// presented on the hardware device, which the frame this sets pending does.
// A hardware device that could not be created, or that fell back to the
// software adapter, leaves the windows where they are.
@(private)
move_to_hardware :: proc(h: ^Host) {
	device, err := gpu.device_create_finish(h.upgrade)
	h.upgrade = nil
	if err == .None && device.adapter != .Hardware {
		gpu.device_destroy(device)
		err = .No_Adapter
	}
	if err != .None {
		if h.trace != {} {fmt.eprintfln("odgx: no hardware device (%v): the windows stay on the software device", err)}
		return
	}
	observe_hardware_ready(h, device)
	if h.device == nil {
		h.device = device
		return
	}
	h.retired = h.device
	h.device = device
	for &slot in h.windows {
		if !slot.alive {continue}
		surface, move_err := gpu.surface_move(h.retired, slot.surface, h.device)
		if move_err != .None {
			// Recovery puts every window on a device of its own again.
			lost_device(h)
			return
		}
		slot.retired_surface = slot.surface
		slot.surface = surface
	}
	redraw_on_new_device(h, paced = true)
	retire_software_device(h)
}

// The device the windows draw with is new: the atlas and every retained layer
// go to it again from their CPU copies, and every window draws a frame on it.
// The move to the hardware device and the recovery from a lost device share
// this. With `paced`, an animating window draws its next paced frame on the new
// device instead of an extra frame now: its last frame stays on screen meanwhile.
@(private)
redraw_on_new_device :: proc(h: ^Host, paced := false) {
	text.atlas_mark_all_dirty(&h.text_system)
	draw.retained_mark_all_dirty(h.store)
	for &slot in h.windows {
		if !slot.alive {continue}
		slot.presented = 0
		if !(paced && slot.next.asap) {slot.pending += {.Device}}
	}
}

// Destroys the software device once no window shows a frame of it.
@(private)
retire_software_device :: proc(h: ^Host) {
	if h.retired == nil {return}
	for slot in h.windows {
		if slot.alive && slot.retired_surface != 0 {return}
	}
	gpu.device_destroy(h.retired)
	h.retired = nil
	observe_moved(h)
}

// Closes every window and frees everything init made. Safe after a failed init.
destroy :: proc(h: ^Host) {
	for &slot in h.windows {
		if slot.alive {close_window(h, &slot)}
	}
	for creation in ([]^gpu.Device_Creation{h.creation, h.upgrade}) {
		if creation == nil {continue}
		if device, _ := gpu.device_create_finish(creation); device != nil {gpu.device_destroy(device)}
	}
	if h.retired != nil {gpu.device_destroy(h.retired)}
	if h.device != nil {gpu.device_destroy(h.device)}
	if h.text_system.fonts != nil {text.system_destroy(&h.text_system)}
	if h.fonts == &h.owned.fonts {text.font_set_destroy(&h.owned.fonts)}
	if h.keymap == &h.owned.keymap {ui.keymap_destroy(&h.owned.keymap)}
	if h.store == &h.owned.store {draw.retained_store_destroy(&h.owned.store)}
	if h.platform_layer.backend != nil {platform.destroy(&h.platform_layer)}
	delete(h.inbox)
	virtual.arena_destroy(&h.event_arena)
	observe_destroy(h)
	h^ = {}
}

// Creates a window, renders its first frame, then shows it. The first window
// waits for the device init started, so a device that could not be created is
// that call's error. `build` is called with `user` typed: the one cast from ^T
// to rawptr happens in here, and the parametric signature guarantees the two
// match.
open_window :: proc(h: ^Host, desc: ui.Window_Desc, user: ^$T, build: proc(cx: ^ui.Context, user: ^T)) -> (Window, Error) {
	return open_window_raw(h, desc, rawptr(user), transmute(ui.Build_Proc)build)
}

@(private)
open_window_raw :: proc(h: ^Host, desc: ui.Window_Desc, user: rawptr, build: ui.Build_Proc) -> (id: Window, err: Error) {
	index := -1
	for slot, i in h.windows {
		if !slot.alive {
			index = i
			break
		}
	}
	if index < 0 {return 0, platform.Error.Too_Many_Windows}
	slot := &h.windows[index]
	generation := slot.generation % 0xFF_FFFF + 1
	slot^ = {
		generation = generation,
		build      = build,
		user       = user,
		pending    = {.First},
	}
	intrinsics.atomic_and(&h.rung, ~(u64(1) << uint(index)))

	startup_lap(h, .Application)
	slot.os = platform.window_open(&h.platform_layer, desc) or_return
	startup_lap(h, .Window_Open)
	if device_err := device_ready(h); device_err != nil {
		platform.window_close(&h.platform_layer, slot.os)
		return 0, device_err
	}
	startup_lap(h, .Device_Wait)
	info := platform.window_info(&h.platform_layer, slot.os)
	surface, surface_err := gpu.surface_create(h.device, platform.surface_target(&h.platform_layer, slot.os), target_size(info))
	if surface_err != .None {
		platform.window_close(&h.platform_layer, slot.os)
		return 0, surface_err
	}
	slot.surface = surface
	startup_lap(h, .Surface)
	observe_presentation(h, index)
	context_err := ui.context_init(
		&slot.cx,
		{
			text_system = &h.text_system,
			theme = h.theme,
			keymap = h.keymap,
			store = h.store,
			os = ui.DEFAULT_OS,
			settings = platform.os_settings(&h.platform_layer),
			limits = h.limits,
			checks = ODIN_DEBUG,
		},
	)
	if context_err != .None {
		gpu.surface_destroy(h.device, slot.surface)
		platform.window_close(&h.platform_layer, slot.os)
		return 0, context_err
	}
	slot.alive = true
	run_due(h, slot, platform.now_ns())
	return Window(generation << 8 | u32(index)), nil
}

// The swap chain's size for a client area: whole physical pixels.
@(private)
target_size :: proc(info: platform.Window_Info) -> [2]i32 {
	size := draw.to_target(info.size, info.scale)
	return {i32(math.round(size.x)), i32(math.round(size.y))}
}

@(private)
close_window :: proc(h: ^Host, slot: ^Window_Slot) {
	ui.context_destroy(&slot.cx)
	// A recovery that failed left no device and no surface.
	if h.device != nil && slot.surface != 0 {gpu.surface_destroy(h.device, slot.surface)}
	if h.retired != nil && slot.retired_surface != 0 {gpu.surface_destroy(h.retired, slot.retired_surface)}
	platform.window_close(&h.platform_layer, slot.os)
	delete(slot.events)
	slot^ = {generation = slot.generation}
	retire_software_device(h)
}

// Runs until the last window closes (nil), or until the GPU device stays lost
// after RECOVER_ATTEMPTS tries in a row (gpu.Error.Device_Lost).
//
// An idle application sits in pump with no timeout and renders nothing.
run :: proc(h: ^Host) -> Error {
	for !h.quit && any_window_alive(h) {
		schedules: [MAX_WINDOWS]Schedule
		for &slot, i in h.windows {schedules[i] = schedule_of(h, &slot)}
		now := platform.now_ns()
		observe_start(h, now)
		wait := wait_for(schedules[:], now, script_deadline(h))
		waitables: [MAX_WINDOWS]rawptr
		count := 0
		for i in wait.paced {
			if signal := h.windows[i].refresh_signal; signal != nil {
				waitables[count] = signal
				count += 1
			}
		}
		platform.pump(&h.platform_layer, wait.timeout_ms, waitables[:count], &h.inbox, event_allocator(h))
		tick(h)
	}
	return h.failure
}

RECOVER_ATTEMPTS :: 3

@(private)
any_window_alive :: proc(h: ^Host) -> bool {
	for slot in h.windows {
		if slot.alive {return true}
	}
	return false
}

@(private)
schedule_of :: proc(h: ^Host, slot: ^Window_Slot) -> Schedule {
	if !slot.alive {return {}}
	return {
		drawable = !platform.window_info(&h.platform_layer, slot.os).occluded,
		pending = slot.pending,
		queued = len(slot.events),
		next = slot.next,
		finished_ns = slot.finished_ns,
		refreshed = slot.refresh_asked && platform.window_refreshed(&h.platform_layer, slot.os),
	}
}

// The open window whose frames `cx` builds. A window that a frame opened with
// ui.open_window has no other name: its build reaches its own waker with
// `waker(h, window_of(h, cx))`.
window_of :: proc(h: ^Host, cx: ^ui.Context) -> Window {
	for &slot, i in h.windows {
		if slot.alive && &slot.cx == cx {return Window(slot.generation << 8 | u32(i))}
	}
	panic("the context builds no open window of this host")
}

// A doorbell for `w` that any thread may ring.
waker :: proc(h: ^Host, w: Window) -> ui.Waker {
	return {data = &h.wake_cells[slot_index(h, window_slot(h, w))], ring = ring}
}

@(private)
ring :: proc "contextless" (data: rawptr) {
	cell := (^Wake_Cell)(data)
	intrinsics.atomic_or(&cell.host.rung, u64(1) << cell.index)
	platform.wake(&cell.host.platform_layer)
}

@(private)
window_slot :: proc(h: ^Host, w: Window) -> ^Window_Slot {
	index := int(w & 0xFF)
	ensure(w != 0 && index < MAX_WINDOWS && h.windows[index].alive && h.windows[index].generation == u32(w) >> 8, "stale or invalid host.Window")
	return &h.windows[index]
}

@(private)
slot_index :: proc(h: ^Host, slot: ^Window_Slot) -> int {
	return mem.ptr_sub(slot, &h.windows[0])
}

@(private)
modal_tick :: proc(user: rawptr) {
	tick((^Host)(user))
}

// One step of the loop, also called from platform's on_modal_tick while the OS
// holds the thread in a resize or move loop or in a file dialog. A quit ends
// such a dialog, so the pump that shows it returns and `run` can stop.
@(private)
tick :: proc(h: ^Host) {
	if h.in_tick {
		// Something inside a frame pumped OS messages (a native dialog opened
		// from a build procedure). Frames never nest: the windows stay due, and
		// the outer tick's loop in `run` picks them up.
		for &slot in h.windows {
			if slot.alive {slot.pending += {.Window}}
		}
		return
	}
	h.in_tick = true
	defer h.in_tick = false

	if h.upgrade != nil && gpu.device_create_ready(h.upgrade) {move_to_hardware(h)}
	deliver_inbox(h)
	rung := intrinsics.atomic_exchange(&h.rung, 0)
	for &slot, i in h.windows {
		if slot.alive && rung & (u64(1) << uint(i)) != 0 {slot.pending += {.Wake}}
	}
	now := platform.now_ns()
	for &slot in h.windows {
		if slot.alive && !h.quit {run_due(h, &slot, now)}
	}
	script_step(h, platform.now_ns())
	if h.quit {platform.dialog_close(&h.platform_layer)}
	if !any_event_queued(h) {free_all(event_allocator(h))}
	free_all(context.temp_allocator)
}

// Moves each event the pump delivered into its window's queue. A close request
// closes the window: closing is the host's decision. With a capture directory,
// F12 writes the window's presented frame there instead of reaching the UI.
@(private)
deliver_inbox :: proc(h: ^Host) {
	now := platform.now_ns()
	for item in h.inbox {
		slot := slot_of_os_window(h, item.window)
		if slot == nil {continue}
		if key, is_key := item.event.(ui.Key_Event); is_key && key.key == .F12 && h.capture_dir != "" {
			if key.down && !key.repeat {
				capture_window(h, slot, fmt.tprintf("%s/%d-%05d.png", h.capture_dir, slot_index(h, slot) + 1, slot.cx.frame))
			}
			continue
		}
		record_event(h, item.event, now)
		e, is_window_event := item.event.(ui.Window_Event)
		answer, is_answer := item.event.(ui.Dialog_Event)
		// While a script plays, it is the only input: a person's pointer
		// crossing the window must not change what the script sees.
		if !is_window_event && !is_answer && script_playing(h) {continue}
		if is_answer && answer.id == slot.dialog {slot.dialog = 0}
		if is_window_event {
			switch e.kind {
			case .Close_Requested:
				close_window(h, slot)
				continue
			case .Resized, .Scale_Changed, .Exposed:
				slot.pending += {.Window}
			case .Focus_Gained, .Focus_Lost:
			}
		}
		append(&slot.events, item.event)
	}
	clear(&h.inbox)
	if !any_window_alive(h) {h.quit = true}
}

@(private)
slot_of_os_window :: proc(h: ^Host, w: platform.Window) -> ^Window_Slot {
	for &slot in h.windows {
		if slot.alive && slot.os == w {return &slot}
	}
	return nil
}

// Event strings live here until every queued event is consumed.
@(private)
event_allocator :: proc(h: ^Host) -> mem.Allocator {
	return virtual.arena_allocator(&h.event_arena)
}

@(private)
any_event_queued :: proc(h: ^Host) -> bool {
	if len(h.inbox) > 0 {return true}
	for slot in h.windows {
		if len(slot.events) > 0 {return true}
	}
	return false
}

// The longest burst one tick runs for a window. A frame of a burst takes at
// least one event, except the one frame that runs a chord's timeout action and
// leaves the batch to the next. So a burst ends sooner unless events keep
// arriving (clipboard answers). What is left stays queued, and the next tick
// runs it.
MAX_BURST_FRAMES :: 1024

// Runs the window's frame if it is due, then the rest of its burst.
@(private)
run_due :: proc(h: ^Host, slot: ^Window_Slot, now_ns: i64) {
	reasons := frame_reasons(schedule_of(h, slot), now_ns)
	if reasons == {} {return}
	run_frame(h, slot, reasons)
	for burst := 1; slot.alive && !h.quit && len(slot.events) > 0 && burst < MAX_BURST_FRAMES; burst += 1 {
		run_frame(h, slot, {.Input})
	}
}

@(private)
run_frame :: proc(h: ^Host, slot: ^Window_Slot, reasons: Frame_Reasons) {
	info := platform.window_info(&h.platform_layer, slot.os)
	start_ns := platform.now_ns()
	// Cleared before the build: a tick re-entered during it adds the reason
	// for the frame that must follow. A refresh asked before this frame is not
	// one for the next.
	slot.pending = {}
	slot.refresh_asked = false
	r := ui.frame(
		&slot.cx,
		{
			time_ns = start_ns,
			events = slot.events[:],
			size = info.size,
			scale = info.scale,
			active = info.active,
			maximized = info.maximized,
			presented_hash = slot.presented,
		},
		slot.build,
		slot.user,
	)
	remove_range(&slot.events, 0, r.taken)
	slot.next = r.next

	// The atlas is shared by every window, so its uploads are applied even when
	// this window draws nothing.
	resized := gpu.surface_resize(h.device, slot.surface, r.draw.size_px)
	lost := resized == .Device_Lost || gpu.upload(h.device, r.draw) == .Device_Lost || gpu.retained_sync(h.device, h.store) == .Device_Lost
	built_ns := platform.now_ns()
	presented := false
	if !lost && resized == .Ok && should_present(r.present, len(slot.events)) {
		switch gpu.render(h.device, slot.surface, r.draw) {
		case .Ok:
			slot.presented = r.hash
			h.recoveries = 0
			presented = true
			if slot.retired_surface != 0 {
				gpu.surface_destroy(h.retired, slot.retired_surface)
				slot.retired_surface = 0
				retire_software_device(h)
			}
		case .Occluded:
		case .Device_Lost:
			lost = true
		}
	}
	done_ns := platform.now_ns()
	slot.finished_ns = done_ns
	if slot.next.asap {
		slot.refresh_signal = platform.window_refresh(&h.platform_layer, slot.os)
		slot.refresh_asked = true
	}
	// The lost frame consumed its input, so once the device is back the rest of
	// it goes ahead: its published state, its trace, and its window actions.
	if lost {
		lost_device(h)
		if h.failure != nil {return}
	}

	platform.window_publish(&h.platform_layer, slot.os, r.out)
	if presented && !slot.shown {
		// A scripted run leaves the focus with the window the user is working in.
		platform.window_show(&h.platform_layer, slot.os, activate = !scripted(h))
		slot.shown = true
	}
	observe_frame(h, slot, reasons, r, start_ns, built_ns, done_ns, presented)
	apply_actions(h, slot, r.actions)
}

// The frame's one-shot requests, in order, after the frame. A clipboard read
// queues its answer, so the window stays due and the answer runs next. A
// scripted run keeps its clipboard in the host and never touches the system's.
//
// A host has at most one dialog request open, whoever answers it: a request
// while any window's request waits is answered Busy at once, as is one the
// OS cannot show (Failed). Otherwise it waits for the platform's answer, or in
// a scripted or hidden run for the script's `dialog` command: such a run never
// shows a dialog.
@(private)
apply_actions :: proc(h: ^Host, slot: ^Window_Slot, actions: []ui.Window_Action) {
	for action in actions {
		switch a in action {
		case ui.Clipboard_Write:
			if scripted(h) {
				delete(h.observe.clipboard)
				h.observe.clipboard = strings.clone(a.text)
			} else {
				platform.clipboard_write(&h.platform_layer, a.text)
			}
		case ui.Clipboard_Read:
			text: string
			if scripted(h) {
				text = strings.clone(h.observe.clipboard, event_allocator(h))
			} else {
				text, _ = platform.clipboard_read(&h.platform_layer, event_allocator(h))
			}
			append(&slot.events, ui.Clipboard_Event{target = a.target, text = text})
		case ui.Dialog_Open:
			answer: Maybe(ui.Dialog_Outcome)
			if dialog_waiting(h) {
				answer = .Busy
			} else if !scripted(h) && !h.observe.hidden {
				answer = platform.dialog_open(&h.platform_layer, slot.os, a)
			}
			if outcome, now := answer.?; now {
				append(&slot.events, ui.Dialog_Event{id = a.id, outcome = outcome})
			} else {
				slot.dialog = a.id
			}
		case ui.Minimize_Window, ui.Toggle_Maximize, ui.Close_Window:
			platform.window_act(&h.platform_layer, slot.os, action)
		case ui.Open_Window:
			if _, err := open_window_raw(h, a.desc, a.user, a.build); err != nil {
				fmt.eprintfln("odgx: window %d: cannot open window %q: %v", slot_index(h, slot) + 1, a.desc.title, err)
			}
		}
	}
}

@(private)
dialog_waiting :: proc(h: ^Host) -> bool {
	for slot in h.windows {
		if slot.alive && slot.dialog != 0 {return true}
	}
	return false
}

@(private)
lost_device :: proc(h: ^Host) {
	if err := recover(h); err != nil {
		h.failure = err
		h.quit = true
	}
}

// How long each recovery attempt waits first, in milliseconds.
@(private, rodata)
RECOVER_DELAYS_MS := [RECOVER_ATTEMPTS]i64{50, 250, 1000}

// Device loss. Recreate the device and every surface, mark the atlas and every
// retained layer dirty, and redraw every window. The CPU copies are the source
// of truth, so a recovery that is interrupted by another loss simply starts over.
//
// Bounded: each attempt waits a little longer than the last (50, 250, 1000 ms),
// and a successful present resets the count. After RECOVER_ATTEMPTS failures in
// a row the host stops and `run` returns the error, so a machine whose driver
// keeps resetting does not spin.
@(private)
recover :: proc(h: ^Host) -> Error {
	for h.recoveries < RECOVER_ATTEMPTS {
		time.sleep(time.Duration(RECOVER_DELAYS_MS[h.recoveries]) * time.Millisecond)
		h.recoveries += 1
		if recreate_device(h) != nil {continue}
		redraw_on_new_device(h)
		return nil
	}
	return gpu.Error.Device_Lost
}

// Destroying a device destroys every surface on it. On an error the windows
// that have no surface yet keep surface 0, which the next attempt replaces. A
// hardware device still being created is the new device, so a loss before the
// move ends the software phase.
@(private)
recreate_device :: proc(h: ^Host) -> Error {
	for device in ([]^gpu.Device{h.device, h.retired}) {
		if device != nil {gpu.device_destroy(device)}
	}
	h.device, h.retired = nil, nil
	for &slot in h.windows {slot.surface, slot.retired_surface = 0, 0}
	if h.upgrade != nil {
		creation := h.upgrade
		h.upgrade = nil
		h.device = gpu.device_create_finish(creation) or_return
	} else {
		h.device = gpu.device_create(device_desc(h, h.adapter)) or_return
	}
	for &slot in h.windows {
		if !slot.alive {continue}
		info := platform.window_info(&h.platform_layer, slot.os)
		slot.surface = gpu.surface_create(h.device, platform.surface_target(&h.platform_layer, slot.os), target_size(info)) or_return
	}
	return nil
}
