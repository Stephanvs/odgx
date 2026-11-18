// Package host is the imperative shell. It owns the loop, the OS windows, the
// GPU device, and the shared services, and it runs ui.frame for a window only
// when that window needs one. Applications call init, open_window, run, and
// waker; the rest of this package is wiring.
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
package host

import "core:mem/virtual"
import "trellis:draw"
import "trellis:gpu"
import "trellis:platform"
import "trellis:text"
import "trellis:ui"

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
	device:         ^gpu.Device,
	text_system:    text.System,
	fonts:          ^text.Font_Set,
	theme:          ^ui.Theme,
	keymap:         ^ui.Keymap,
	store:          ^draw.Retained_Store,
	owned:          Owned,
	windows:        [MAX_WINDOWS]Window_Slot,
	rung:           u64, // atomic: bit i set by a waker for window slot i
	inbox:          [dynamic]platform.Event_Out,
	event_arena:    virtual.Arena, // event strings; reset when every queued event is consumed
	in_tick:        bool,
	quit:           bool,
	failure:        Error, // why `run` stopped early; nil on a normal exit
	recoveries:     int, // device-loss recoveries in a row without a successful present
	capture_dir:    string,
	trace:          bool, // TRELLIS_TRACE: one line per frame with its reason and timings
}

Window :: distinct u32 // (generation << 8) | slot index; 0 = invalid

// Wakers point here. The address is stable for the host's lifetime, and the
// generation makes a ring for a closed window harmless.
Wake_Cell :: struct {
	host:       ^Host,
	index:      u32,
	generation: u32,
}

Window_Slot :: struct {
	alive:       bool,
	generation:  u32,
	os:          platform.Window,
	surface:     gpu.Surface,
	cx:          ui.Context,
	build:       ui.Build_Proc,
	user:        rawptr,
	events:      [dynamic]ui.Event, // queued, oldest first
	next:        ui.Next_Frame,
	presented:   u64, // hash of the last frame actually presented in this window
	needs_frame: bool, // input, resize, expose, wake, or a forced redraw
	shown:       bool, // shown after its first presented frame
	cell:        Wake_Cell,
}

Desc :: struct {
	app_name:    string,
	fonts:       ^text.Font_Set, // nil = text.font_set_load_default
	icon_font:   []u8, // the application's icon font, added to the Icons stack of the host's own font set; empty = none; ignored when `fonts` is given
	theme:       ^ui.Theme, // nil = ui.theme_one_dark()
	keymap:      ^ui.Keymap, // nil = the framework defaults only
	store:       ^draw.Retained_Store, // nil = an internal store
	adapter:     gpu.Adapter,
	limits:      ui.Limits,
	capture_dir: string, // where F12 (or TRELLIS_CAPTURE) writes presented frames as PNG
}

Error :: union #shared_nil {
	platform.Error,
	gpu.Error,
	text.Error,
	ui.Error,
}

// Starts the platform, the GPU device (hardware, else software), and the text
// system. Nothing is shown yet.
init :: proc(h: ^Host, desc: Desc) -> Error {
	unimplemented()
}

destroy :: proc(h: ^Host) {
	unimplemented()
}

// Creates a window, renders its first frame, then shows it. `build` is called
// with `user` typed: the one cast from ^T to rawptr happens in here, and the
// parametric signature guarantees the two match.
open_window :: proc(h: ^Host, desc: ui.Window_Desc, user: ^$T, build: proc(cx: ^ui.Context, user: ^T)) -> (Window, Error) {
	// return open_window_raw(h, desc, rawptr(user), transmute(ui.Build_Proc)build)
	unimplemented()
}

// Runs until the last window closes (nil), or until the GPU device stays lost
// after RECOVER_ATTEMPTS tries in a row (gpu.Error.Device_Lost).
//
//   for !h.quit {
//       timeout := wait_timeout(h)       0 if any window is due now; else the earliest
//                                        Next_Frame.deadline_ns; else -1 (sleep until input)
//       waitables := frame-latency waitables of windows with next.asap (vsync pacing)
//       platform.pump(&h.platform_layer, timeout, waitables, &h.inbox, event allocator)
//       tick(h)
//   }
//
// An idle application sits in pump with no timeout and renders nothing.
run :: proc(h: ^Host) -> Error {
	unimplemented()
}

RECOVER_ATTEMPTS :: 3

// A doorbell for `w` that any thread may ring.
waker :: proc(h: ^Host, w: Window) -> ui.Waker {
	unimplemented()
}

// One step of the loop, also called from platform's on_modal_tick while the OS
// holds the thread in a resize or move loop.
//
//   if h.in_tick { mark every live window needs_frame; return }
//       Frames never nest. A tick can arrive while one is running if something
//       inside a frame pumps OS messages (a native dialog opened from a build
//       procedure). That tick does no work: the windows stay due, and the outer
//       tick's loop in `run` picks them up.
//   move h.inbox events into each window's queue; Resized, Scale_Changed, and
//   Exposed set needs_frame; drain h.rung (atomic exchange to 0) into needs_frame
//   for each live window: due = needs_frame || len(events) > 0 || next.asap
//                               || (next.deadline_ns != 0 && now >= next.deadline_ns)
//       if due && !occluded: run_frame(h, slot)
//   free_all(context.temp_allocator)    application temp memory lives one frame
@(private)
tick :: proc(h: ^Host) {
	unimplemented()
}

//   info := platform.window_info; gpu.surface_resize(draw.to_target(info.size, info.scale), rounded)
//   r := ui.frame(&slot.cx, {now, slot.events[:], info.size, info.scale, ..., slot.presented},
//                 slot.build, slot.user)
//   remove slot.events[:r.taken]; if events remain, the window stays due (a burst of
//   discrete events runs back to back; only the last frame of the burst presents)
//   gpu.upload(r.draw); gpu.retained_sync(h.store)
//   if r.present && no events remain:
//       status := gpu.render(slot.surface, r.draw)
//       Ok          -> slot.presented = r.hash; h.recoveries = 0
//       Device_Lost -> recover(h); on success every window is due again;
//                      on failure h.failure = err, h.quit = true
//   platform.window_publish(r.out)
//   r.findings: each is printed to stderr once per call site and goes into the trace
//   (the host sets ui.Context_Desc.checks in debug builds; release builds find nothing)
//   apply r.actions: clipboard writes and reads (a read queues a Clipboard_Event and
//   leaves the window due), window actions, Open_Window
//   first present -> platform.window_show
//   slot.next = r.next; slot.needs_frame = false
@(private)
run_frame :: proc(h: ^Host, slot: ^Window_Slot) {
	unimplemented()
}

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
	unimplemented()
}
