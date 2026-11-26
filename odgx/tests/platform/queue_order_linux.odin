package platform_test

// An event that waits in SDL's queue is delivered as it was when it happened:
// with the modifiers that were down at its place in the queue, and to the
// window its own record names.

import "core:testing"
import sdl "vendor:sdl3"
import "odgx:platform"
import "odgx:ui"

@(private = "file")
push_ctrl :: proc(id: sdl.WindowID, down: bool) {
	e: sdl.Event
	e.key = {type = .KEY_DOWN if down else .KEY_UP, windowID = id, scancode = .LCTRL, down = down, mod = {.LCTRL} if down else {}}
	push(e)
}

// A wheel step, a button press, and its release, in that order.
@(private = "file")
push_pointer :: proc(id: sdl.WindowID) {
	e: sdl.Event
	e.wheel = {type = .MOUSE_WHEEL, windowID = id, y = 1, mouse_x = 10, mouse_y = 10}
	push(e)
	for down in ([2]bool{true, false}) {
		e = {}
		e.button = {type = .MOUSE_BUTTON_DOWN if down else .MOUSE_BUTTON_UP, windowID = id, button = 1, down = down, x = 10, y = 10}
		push(e)
	}
}

// The modifiers of the wheel step, the press, and the release in `out`, and
// how many of them it holds.
@(private = "file")
pointer_mods :: proc(out: []platform.Event_Out) -> (mods: [3]ui.Mods, count: int) {
	for item in out {
		#partial switch event in item.event {
		case ui.Scroll_Event:
			if count < len(mods) {mods[count] = event.mods}
			count += 1
		case ui.Pointer_Event:
			if event.kind != .Down && event.kind != .Up {continue}
			if count < len(mods) {mods[count] = event.mods}
			count += 1
		}
	}
	return
}

// Ctrl down, a wheel step, a press, a release, and Ctrl up, all queued before
// one pump drains them: the three between carry Ctrl, though Ctrl is up by the
// time the pump runs.
@(test)
a_queued_pointer_event_keeps_the_modifier_that_was_down_when_it_happened :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	push_ctrl(id, true)
	push_pointer(id)
	push_ctrl(id, false)
	drain(&f)
	mods, count := pointer_mods(f.out[:])
	testing.expect_value(t, count, 3)
	testing.expect_value(t, mods, [3]ui.Mods{{.Ctrl}, {.Ctrl}, {.Ctrl}})
}

// The reverse: with Ctrl down after one pump, Ctrl up, a wheel step, a press,
// a release, and Ctrl down again are queued. The three between carry nothing,
// though Ctrl is down by the time the pump runs.
@(test)
a_queued_pointer_event_lacks_the_modifier_that_was_up_when_it_happened :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	push_ctrl(id, true)
	drain(&f)
	push_ctrl(id, false)
	push_pointer(id)
	push_ctrl(id, true)
	drain(&f)
	mods, count := pointer_mods(f.out[:])
	testing.expect_value(t, count, 3)
	testing.expect_value(t, mods, [3]ui.Mods{})
}

// A pinch names its window. With no window under the mouse, which a hidden
// window never has, it still reaches that window, once.
@(test)
a_pinch_reaches_the_window_it_names :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	e: sdl.Event
	e.pinch = {type = .PINCH_UPDATE, windowID = sdl.GetWindowID(f.window), scale = 2}
	push(e)
	drain(&f)
	pinches := 0
	for item in f.out {
		if pinch, ok := item.event.(ui.Pinch_Event); ok {
			pinches += 1
			testing.expect_value(t, item.window, f.w)
			testing.expect_value(t, pinch.delta_log2, 1)
		}
	}
	testing.expect_value(t, pinches, 1)
}
