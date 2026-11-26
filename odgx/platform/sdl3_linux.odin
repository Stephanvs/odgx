#+private
package platform

// SDL3 on Wayland or X11, whichever SDL picks: windows, the pump, wake, the
// refresh signal, the clipboard, the title-bar hit test, and the one OpenGL
// context every window draws through.
//
// The context. SDL makes a context only on a window, and the GPU device is
// created before the first window opens, so the platform keeps a hidden 1 by 1
// window of its own for the context to be current on when the device works
// with no window. Every window is created with the same GL attributes, so the
// one context draws into any of them, and the GPU's objects live in it once.
// The context is current only inside a call that needs it: the GPU backend
// makes it current and releases it through the target's procedures, and this
// file releases it after each use of its own. Both go through SDL, so SDL's
// record of the current context is the truth (gl_linux.odin states the rule).
//
// The refresh signal. SDL3 reports no vertical blank, so a request is answered
// at the next tick of a clock that runs at the display mode's refresh rate,
// counted from platform init. A window that presents with vsync has already
// waited for the display in its swap, so the tick that follows it is the next
// refresh within the clock's drift. This is a clock and not evidence of a
// refresh: a display that sends none still ticks. Only a pump that is given
// the signal waits on it, and a pump spends every signal it was given that is
// due when it ends. The auto-reset events of the Windows layer differ: a wait
// ends for one of them and leaves the others set for the next pump. A
// request made while a pump waits, from a callback SDL runs inside the wait,
// wakes that pump, which then works out when its wait ends again.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sys/linux"
import "core:os"
import "core:strconv"
import sdl "vendor:sdl3"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"

DEFAULT_WINDOW_SIZE :: ui.Logical{1280, 800}
DEFAULT_MIN_SIZE :: ui.Logical{360, 240}

// Events one pump takes from SDL at most. The rest wait for the next pump,
// which then does not block.
MAX_EVENTS_PER_PUMP :: 4096

// The refresh rate the clock runs at when the display reports none.
DEFAULT_REFRESH_HZ :: 60

// How far into a custom-chrome window its edges resize it, in logical pixels.
RESIZE_BORDER :: 6

Sdl :: struct {
	wake_type:      u32, // the event type wake pushes
	clock_start_ns: i64, // the refresh clock's first tick
	windows:        [MAX_WINDOWS]Sdl_Window,
	// Window events that arose outside pump (a hidden window's emulated
	// maximize, a close asked for through window_act), for the next pump. A set
	// per window, so a repeat merges into the first.
	pending:        [MAX_WINDOWS]bit_set[ui.Window_Event_Kind],
	cursors:        [ui.Cursor]^sdl.Cursor,
	cursor:         ui.Cursor, // the one last set
	mods:           ui.Mods, // as the key events drained so far left them, or as SDL reported them when a window last gained the keyboard
	allocator:      runtime.Allocator,
}

// What the OS side keeps per window, beside its Window_State.
Sdl_Window :: struct {
	state:         ^Window_State, // for the hit test, which SDL calls with this record
	id:            sdl.WindowID,
	chrome:        ui.Chrome,
	density:       f32, // pixels per window coordinate
	minimized:     bool,
	restore_size:  ui.Logical, // a hidden window's size before its emulated maximize
	caption_press: ui.Hit_Zone, // the caption button a left press began on; Client while there is none
	pointer:       ui.Logical, // where the pointer events drained so far last put the pointer in this window
	text_input:    bool, // SDL_StartTextInput is on
	text_input_area: sdl.Rect, // the caret area last given to SDL_SetTextInputArea; zero while text input is off
	composing:     bool, // an input method shows a composition that is neither committed nor cancelled
	refresh:       Refresh_Request,
}

Refresh_Request :: struct {
	due_ns: i64, // the clock tick that answers it; 0 before the first request
	signal: bool, // set by window_refresh, spent by the first pump given it that ends at or after due_ns
}

// The one GL context and the hidden window it is current on between frames.
// Global, because the GL target's procedures are called with a window only.
gl_shared: struct {
	ctx:    sdl.GLContext,
	helper: ^sdl.Window,
}

_init_impl :: proc(p: ^Platform) -> Error {
	sdl.SetHint(sdl.HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0")
	// Composition is drawn by the field from the published state.
	sdl.SetHint(sdl.HINT_IME_IMPLEMENTED_UI, "composition")
	if !sdl.Init({.VIDEO}) {
		fmt.eprintfln("odgx: platform: SDL_Init failed: %s", sdl.GetError())
		return .No_Display
	}
	b := new(Sdl)
	if b == nil {
		sdl.Quit()
		return .Init_Failed
	}
	b.allocator = context.allocator
	b.wake_type = sdl.RegisterEvents(1)
	b.clock_start_ns = _now_ns_impl()
	cursor_ids := [ui.Cursor]sdl.SystemCursor {
		.Arrow       = .DEFAULT,
		.Pointer     = .POINTER,
		.Text        = .TEXT,
		.Resize_EW   = .EW_RESIZE,
		.Resize_NS   = .NS_RESIZE,
		.Grab        = .MOVE,
		.Grabbing    = .MOVE,
		.Not_Allowed = .NOT_ALLOWED,
	}
	for id, cursor in cursor_ids {b.cursors[cursor] = sdl.CreateSystemCursor(id)}

	sdl.GL_SetAttribute(.CONTEXT_MAJOR_VERSION, 3)
	sdl.GL_SetAttribute(.CONTEXT_MINOR_VERSION, 3)
	sdl.GL_SetAttribute(.CONTEXT_PROFILE_MASK, i32(sdl.GL_CONTEXT_PROFILE_CORE))
	sdl.GL_SetAttribute(.DOUBLEBUFFER, 1)
	sdl.GL_SetAttribute(.DEPTH_SIZE, 0)
	sdl.GL_SetAttribute(.RED_SIZE, 8)
	sdl.GL_SetAttribute(.GREEN_SIZE, 8)
	sdl.GL_SetAttribute(.BLUE_SIZE, 8)
	gl_shared.helper = sdl.CreateWindow("odgx", 1, 1, {.OPENGL, .HIDDEN})
	if gl_shared.helper != nil {gl_shared.ctx = sdl.GL_CreateContext(gl_shared.helper)}
	if gl_shared.ctx != nil {sdl.GL_MakeCurrent(nil, nil)}
	if gl_shared.ctx == nil {
		fmt.eprintfln("odgx: platform: no OpenGL 3.3 core context: %s", sdl.GetError())
		if gl_shared.helper != nil {sdl.DestroyWindow(gl_shared.helper)}
		gl_shared = {}
		free(b)
		sdl.Quit()
		return .Init_Failed
	}
	p.backend = b
	return .None
}

_destroy_impl :: proc(p: ^Platform) {
	b := (^Sdl)(p.backend)
	sdl.GL_MakeCurrent(nil, nil)
	sdl.GL_DestroyContext(gl_shared.ctx)
	sdl.DestroyWindow(gl_shared.helper)
	gl_shared = {}
	for cursor in b.cursors {if cursor != nil {sdl.DestroyCursor(cursor)}}
	free(b)
	sdl.Quit()
}

_wake_impl :: proc "contextless" (p: ^Platform) {
	push_wake((^Sdl)(p.backend), WAKE)
}

// The codes of the event wake pushes. A wake ends the pump that takes it; a
// refresh request only makes a waiting pump work out its deadline again.
WAKE :: 0
WAKE_REFRESH_ASKED :: 1

push_wake :: proc "contextless" (b: ^Sdl, code: i32) {
	event: sdl.Event
	event.type = sdl.EventType(b.wake_type)
	event.user.code = code
	_ = sdl.PushEvent(&event)
}

_window_open_impl :: proc(p: ^Platform, index: int, desc: ui.Window_Desc) -> Error {
	b := (^Sdl)(p.backend)
	state := &p.windows[index]
	win := &b.windows[index]
	win^ = {state = state, chrome = desc.chrome}

	// Window coordinates are pixels on X11 and points on Wayland. The content
	// scale of the primary display turns the logical size into them until the
	// window knows its own display.
	content_scale := sdl.GetDisplayContentScale(sdl.GetPrimaryDisplay())
	if content_scale <= 0 {content_scale = 1}
	size := desc.size if desc.size != {} else DEFAULT_WINDOW_SIZE
	flags := sdl.WindowFlags{.OPENGL, .HIDDEN, .HIGH_PIXEL_DENSITY, .RESIZABLE}
	if desc.chrome == .Custom {flags += {.BORDERLESS}}
	title := strings.clone_to_cstring(desc.title, context.temp_allocator)
	window := sdl.CreateWindow(title, i32(size.x * content_scale + 0.5), i32(size.y * content_scale + 0.5), flags)
	if window == nil {
		fmt.eprintfln("odgx: platform: SDL_CreateWindow failed: %s", sdl.GetError())
		return .Window_Failed
	}
	state.native = window
	win.id = sdl.GetWindowID(window)
	min_size := desc.min_size if desc.min_size != {} else DEFAULT_MIN_SIZE
	sdl.SetWindowMinimumSize(window, i32(min_size.x * content_scale + 0.5), i32(min_size.y * content_scale + 0.5))
	if desc.chrome == .Custom {sdl.SetWindowHitTest(window, hit_test, win)}

	// Swap intervals belong to the drawable on GLX, so each window sets its own.
	// A hidden window's swaps never reach a display, and on Wayland a swap that
	// waits for the compositor's frame callback would wait forever.
	if sdl.GL_MakeCurrent(window, gl_shared.ctx) {
		if p.desc.hidden {
			sdl.GL_SetSwapInterval(0)
		} else if !sdl.GL_SetSwapInterval(-1) {
			sdl.GL_SetSwapInterval(1)
		}
	}
	sdl.GL_MakeCurrent(nil, nil)

	read_size(win)
	if desc.maximized {set_show_state(p, state, .Maximize)}
	return .None
}

// Reads the window's scale and its size in logical pixels.
read_size :: proc(win: ^Sdl_Window) {
	window := (^sdl.Window)(win.state.native)
	w, h, pixel_w, pixel_h: i32
	sdl.GetWindowSize(window, &w, &h)
	sdl.GetWindowSizeInPixels(window, &pixel_w, &pixel_h)
	scale := sdl.GetWindowDisplayScale(window)
	if scale <= 0 {scale = 1}
	win.density = f32(pixel_w) / f32(w) if w > 0 else 1
	win.state.info.scale = scale
	win.state.info.size = draw.to_logical({f32(pixel_w), f32(pixel_h)}, scale)
}

// A point in window coordinates, as SDL reports the pointer, in logical pixels.
to_logical :: proc(win: ^Sdl_Window, x, y: f32) -> ui.Logical {
	return draw.to_logical({x, y} * win.density, win.state.info.scale)
}

_window_show_impl :: proc(p: ^Platform, state: ^Window_State, activate: bool) {
	set_show_state(p, state, .Show if activate else .Show_Inactive)
}

Show_Request :: enum u8 {
	Show,
	Show_Inactive,
	Minimize,
	Maximize,
	Restore,
}

// The one place that changes whether a window shows, and its minimized and
// maximized state, and the only reader of Desc.hidden. A hidden window is never
// mapped, so its maximize is a resize to its display's usable area, and its
// minimize only reports it occluded, as on Windows.
set_show_state :: proc(p: ^Platform, state: ^Window_State, request: Show_Request) {
	b := (^Sdl)(p.backend)
	index := window_index(p, state)
	win := &b.windows[index]
	window := (^sdl.Window)(state.native)
	if !p.desc.hidden {
		switch request {
		case .Show, .Show_Inactive:
			sdl.SetHint(sdl.HINT_WINDOW_ACTIVATE_WHEN_SHOWN, "1" if request == .Show else "0")
			sdl.ShowWindow(window)
			state.info.visible = true
		case .Minimize:
			sdl.MinimizeWindow(window)
		case .Maximize:
			sdl.MaximizeWindow(window)
		case .Restore:
			sdl.RestoreWindow(window)
		}
		return
	}
	switch request {
	case .Show, .Show_Inactive:
	case .Minimize:
		win.minimized = true
		state.info.occluded = true
	case .Maximize, .Restore:
		if win.minimized {
			fmt.eprintfln("odgx: platform: a hidden window cannot leave the minimized state without being shown, so the %v is dropped", request)
			return
		}
		if (request == .Maximize) == state.info.maximized {return}
		target: ui.Logical
		if request == .Maximize {
			win.restore_size = state.info.size
			usable: sdl.Rect
			sdl.GetDisplayUsableBounds(sdl.GetDisplayForWindow(window), &usable)
			target = draw.to_logical({f32(usable.w), f32(usable.h)} * win.density, state.info.scale)
		} else {
			target = win.restore_size
		}
		coords := draw.to_target(target, state.info.scale) / win.density
		sdl.SetWindowSize(window, i32(coords.x + 0.5), i32(coords.y + 0.5))
		state.info.maximized = request == .Maximize
		state.info.size = target
		b.pending[index] += {.Resized}
	}
}

_window_act_impl :: proc(p: ^Platform, w: Window, action: ui.Window_Action) {
	state := &p.windows[w - 1]
	#partial switch _ in action {
	case ui.Minimize_Window:
		set_show_state(p, state, .Minimize)
	case ui.Toggle_Maximize:
		set_show_state(p, state, .Restore if state.info.maximized else .Maximize)
	case ui.Close_Window:
		// The same request as the window manager's close: the host decides.
		(^Sdl)(p.backend).pending[w - 1] += {.Close_Requested}
	}
}

// What a click on a caption button of the custom frame does. The hit test
// answers NORMAL over the buttons, so the press reaches the platform, which
// acts on the release over the same button, as on Windows.
caption_button_clicked :: proc(p: ^Platform, w: Window, zone: ui.Hit_Zone) {
	#partial switch zone {
	case .Minimize:
		_window_act_impl(p, w, ui.Minimize_Window{})
	case .Maximize:
		_window_act_impl(p, w, ui.Toggle_Maximize{})
	case .Close:
		_window_act_impl(p, w, ui.Close_Window{})
	}
}

// Answered from the published hit regions, on SDL's thread of events, without
// calling into the UI. The edges of a custom frame resize the window unless it
// is maximized.
hit_test :: proc "c" (window: ^sdl.Window, area: ^sdl.Point, data: rawptr) -> sdl.HitTestResult {
	win := (^Sdl_Window)(data)
	context = runtime.default_context()
	pos := to_logical(win, f32(area.x), f32(area.y))
	size := win.state.info.size
	if !win.state.info.maximized {
		left, right := pos.x < RESIZE_BORDER, pos.x >= size.x - RESIZE_BORDER
		top, bottom := pos.y < RESIZE_BORDER, pos.y >= size.y - RESIZE_BORDER
		switch {
		case top && left:
			return .RESIZE_TOPLEFT
		case top && right:
			return .RESIZE_TOPRIGHT
		case bottom && left:
			return .RESIZE_BOTTOMLEFT
		case bottom && right:
			return .RESIZE_BOTTOMRIGHT
		case top:
			return .RESIZE_TOP
		case bottom:
			return .RESIZE_BOTTOM
		case left:
			return .RESIZE_LEFT
		case right:
			return .RESIZE_RIGHT
		}
	}
	return .DRAGGABLE if zone_at(&win.state.published, pos) == .Caption else .NORMAL
}

_window_close_impl :: proc(p: ^Platform, closed: Window) {
	b := (^Sdl)(p.backend)
	window := (^sdl.Window)(p.windows[closed - 1].native)
	if b.windows[closed - 1].text_input {_ = sdl.StopTextInput(window)}
	sdl.DestroyWindow(window)
	b.pending[closed - 1] = {}
	b.windows[closed - 1] = {}
}

_window_info_impl :: proc(state: ^Window_State) -> Window_Info {
	return state.info
}

_window_publish_impl :: proc(p: ^Platform, state: ^Window_State, out: ui.Window_Out) {
	b := (^Sdl)(p.backend)
	window := (^sdl.Window)(state.native)
	if out.cursor != b.cursor && sdl.GetMouseFocus() == window {
		_ = sdl.SetCursor(b.cursors[out.cursor])
		b.cursor = out.cursor
	}
	win := &b.windows[window_index(p, state)]
	if out.ime.active != state.published.ime.active {start_text_input(win, out.ime.active)}
	if !out.ime.active {
		win.text_input_area = {}
		return
	}
	// The area is in window coordinates, so a change of scale alone moves it.
	r := draw.rect_to_target(out.ime.caret, state.info.scale)
	density := win.density
	area := sdl.Rect{i32(r.min.x / density), i32(r.min.y / density), i32((r.max.x - r.min.x) / density + 0.5), i32((r.max.y - r.min.y) / density + 0.5)}
	if area == win.text_input_area {return}
	win.text_input_area = area
	_ = sdl.SetTextInputArea(window, &area, 0)
}

_surface_target_impl :: proc(state: ^Window_State) -> gpu.Target {
	return gpu.Gl_Target{window = state.native, get_proc_address = gl_get_proc_address, make_current = gl_make_current, release = gl_release, swap = gl_swap}
}

gl_get_proc_address :: proc "c" (name: cstring) -> rawptr {
	return rawptr(sdl.GL_GetProcAddress(name))
}

// Nil makes the context current on the platform's hidden window.
gl_make_current :: proc "c" (window: rawptr) -> bool {
	target := (^sdl.Window)(window) if window != nil else gl_shared.helper
	return sdl.GL_MakeCurrent(target, gl_shared.ctx)
}

gl_release :: proc "c" () {
	sdl.GL_MakeCurrent(nil, nil)
}

gl_swap :: proc "c" (window: rawptr) -> bool {
	return sdl.GL_SwapWindow((^sdl.Window)(window))
}

_os_settings_impl :: proc(p: ^Platform) -> ui.OS_Settings {
	// SDL3 reports none of these: the defaults of ui.OS_Settings apply.
	return {}
}

_clipboard_read_impl :: proc(p: ^Platform, allocator: runtime.Allocator) -> (text: string, ok: bool) {
	if !sdl.HasClipboardText() {return "", false}
	data := sdl.GetClipboardText()
	if data == nil {return "", false}
	defer sdl.free(data)
	crlf := string(cstring(data))
	lf, allocated := strings.replace_all(crlf, "\r\n", "\n", allocator)
	return lf if allocated else strings.clone(crlf, allocator), true
}

_clipboard_write_impl :: proc(p: ^Platform, s: string) {
	sdl.SetClipboardText(strings.clone_to_cstring(s, context.temp_allocator))
}

_pump_impl :: proc(p: ^Platform, timeout_ms: i64, waitables: []rawptr, out: ^[dynamic]Event_Out, event_allocator: runtime.Allocator) {
	b := (^Sdl)(p.backend)
	start := len(out)
	flush_pending(b, out)
	last_key_event = -1

	deadline_ns: i64 = -1
	if timeout_ms >= 0 {deadline_ns = _now_ns_impl() + min(timeout_ms, i64(max(i32))) * 1_000_000}
	event: sdl.Event
	got := false
	if len(out) > start {
		got = sdl.PollEvent(&event)
	} else {
		// A refresh asked for during the wait, from a callback SDL runs inside
		// it, may move the wait's end: the wait goes on to the end worked out
		// again.
		for _ in 0 ..< MAX_EVENTS_PER_PUMP {
			got = sdl.WaitEventTimeout(&event, wait_ms(deadline_ns, waitables))
			if !got || u32(event.type) != b.wake_type || event.user.code != WAKE_REFRESH_ASKED {break}
		}
	}
	// The limit is looked at before the next event is taken, so the event past
	// it stays in SDL's queue for the next pump.
	for count := 1; got; count += 1 {
		translate(p, b, &event, out, event_allocator)
		if count == MAX_EVENTS_PER_PUMP {break}
		got = sdl.PollEvent(&event)
	}
	// A caption button clicked in this pump acted on its window just now.
	flush_pending(b, out)
	now := _now_ns_impl()
	for waitable in waitables {
		refresh := (^Refresh_Request)(waitable)
		if refresh.signal && now >= refresh.due_ns {refresh.signal = false}
	}
}

// Milliseconds from now to the pump's deadline or the tick of the earliest
// signal it was given, whichever is first. -1 waits for an event.
wait_ms :: proc(deadline_ns: i64, waitables: []rawptr) -> i32 {
	until := deadline_ns
	for waitable in waitables {
		refresh := (^Refresh_Request)(waitable)
		if !refresh.signal {continue}
		until = refresh.due_ns if until < 0 else min(until, refresh.due_ns)
	}
	if until < 0 {return -1}
	return i32(clamp((until - _now_ns_impl() + 999_999) / 1_000_000, 0, i64(max(i32))))
}

flush_pending :: proc(b: ^Sdl, out: ^[dynamic]Event_Out) {
	for &kinds, i in b.pending {
		for kind in kinds {append(out, Event_Out{window = Window(i + 1), event = ui.Window_Event{kind = kind}})}
		kinds = {}
	}
}

// The window an SDL event names, or 0 when it names none of the platform's.
window_of :: proc(p: ^Platform, b: ^Sdl, id: sdl.WindowID) -> Window {
	if id == 0 {return 0}
	for win, i in b.windows {
		if p.windows[i].alive && win.id == id {return Window(i + 1)}
	}
	return 0
}

window_index :: proc(p: ^Platform, state: ^Window_State) -> int {
	return int(uintptr(state) - uintptr(&p.windows[0])) / size_of(Window_State)
}

_window_refresh_impl :: proc(p: ^Platform, w: Window) -> rawptr {
	b := (^Sdl)(p.backend)
	win := &b.windows[w - 1]
	period := refresh_period_ns(win)
	now := _now_ns_impl()
	ticks := (now - b.clock_start_ns) / period + 1
	win.refresh = {due_ns = b.clock_start_ns + ticks * period, signal = true}
	push_wake(b, WAKE_REFRESH_ASKED)
	return &win.refresh
}

_window_refreshed_impl :: proc(p: ^Platform, w: Window) -> bool {
	refresh := (^Sdl)(p.backend).windows[w - 1].refresh
	return refresh.due_ns != 0 && _now_ns_impl() >= refresh.due_ns
}

refresh_period_ns :: proc(win: ^Sdl_Window) -> i64 {
	hz: f32 = DEFAULT_REFRESH_HZ
	if mode := sdl.GetCurrentDisplayMode(sdl.GetDisplayForWindow((^sdl.Window)(win.state.native))); mode != nil && mode.refresh_rate > 0 {
		hz = mode.refresh_rate
	}
	return i64(1e9 / f64(hz))
}

_now_ns_impl :: proc "contextless" () -> i64 {
	ts, _ := linux.clock_gettime(.MONOTONIC)
	return i64(ts.time_sec) * 1_000_000_000 + i64(ts.time_nsec)
}

// The kernel counts a process's start in clock ticks since boot, so the
// process's age is measured on the boot clock and subtracted from now_ns.
_process_start_ns_impl :: proc() -> i64 {
	now := _now_ns_impl()
	stat, err := os.read_entire_file("/proc/self/stat", context.temp_allocator)
	if err != nil {return now}
	// The command name may hold spaces, so the fields are counted after its ")".
	text := string(stat)
	close := strings.last_index_byte(text, ')')
	if close < 0 {return now}
	fields := strings.fields(text[close + 1:], context.temp_allocator)
	// starttime is field 22 of the whole line, the 20th after the name.
	if len(fields) < 20 {return now}
	ticks, ok := strconv.parse_i64(fields[19])
	if !ok {return now}
	boot, _ := linux.clock_gettime(.BOOTTIME)
	boot_ns := i64(boot.time_sec) * 1_000_000_000 + i64(boot.time_nsec)
	CLOCK_TICKS_PER_SECOND :: 100 // sysconf(_SC_CLK_TCK) on every Linux architecture Odin targets
	return now - (boot_ns - ticks * (1_000_000_000 / CLOCK_TICKS_PER_SECOND))
}
