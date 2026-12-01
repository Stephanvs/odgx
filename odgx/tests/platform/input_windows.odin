package platform_test

import "core:log"
import win32 "core:sys/windows"
import "core:testing"
import "odgx:platform"
import "odgx:ui"

SCAN_C :: 0x2E
SCAN_CONTROL :: 0x1D
SCAN_LEFT :: 0x4B
SCAN_NUMPAD_7 :: 0x47
SCAN_SPACE :: 0x39

@(test)
a_key_press_and_release_carry_the_modifiers_held :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	previous := hold_keys(win32.VK_CONTROL, win32.VK_LCONTROL, win32.VK_SHIFT, win32.VK_LSHIFT)
	defer restore_keys(previous)

	post(&f, win32.WM_KEYDOWN, 'C', key_lparam(SCAN_C))
	post(&f, win32.WM_KEYUP, 'C', key_lparam(SCAN_C, up = true))
	expect_events(t, pump_events(&f), {
		ui.Key_Event{key = .C, mods = {.Ctrl, .Shift}, down = true},
		ui.Key_Event{key = .C, mods = {.Ctrl, .Shift}},
	})
}

// A modifier has no ui.Key, but the UI keeps the modifiers of the last event,
// so its release must still arrive.
@(test)
a_modifier_release_carries_the_modifiers_still_held :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	previous := hold_keys(win32.VK_CONTROL, win32.VK_LCONTROL, win32.VK_SHIFT, win32.VK_LSHIFT)
	defer restore_keys(previous)
	post(&f, win32.WM_KEYDOWN, 'C', key_lparam(SCAN_C))
	expect_events(t, pump_events(&f), {ui.Key_Event{key = .C, mods = {.Ctrl, .Shift}, down = true}})

	hold_keys(win32.VK_SHIFT, win32.VK_LSHIFT)
	post(&f, win32.WM_KEYUP, win32.VK_CONTROL, key_lparam(SCAN_CONTROL, up = true))
	expect_events(t, pump_events(&f), {ui.Key_Event{mods = {.Shift}}})
}

// The release of a key held while the window loses focus goes to the window
// that gains it.
@(test)
a_window_that_loses_focus_holds_no_modifier :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	previous := hold_keys(win32.VK_CONTROL, win32.VK_LCONTROL)
	defer restore_keys(previous)
	post(&f, win32.WM_KILLFOCUS)
	expect_events(t, pump_events(&f), {ui.Key_Event{}, ui.Window_Event{kind = .Focus_Lost}})
}

@(test)
a_held_key_repeats :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_KEYDOWN, win32.VK_LEFT, key_lparam(SCAN_LEFT, extended = true))
	post(&f, win32.WM_KEYDOWN, win32.VK_LEFT, key_lparam(SCAN_LEFT, extended = true, was_down = true))
	post(&f, win32.WM_KEYDOWN, win32.VK_LEFT, key_lparam(SCAN_LEFT, extended = true, was_down = true))
	post(&f, win32.WM_KEYUP, win32.VK_LEFT, key_lparam(SCAN_LEFT, extended = true, up = true))
	expect_events(t, pump_events(&f), {
		ui.Key_Event{key = .Left, down = true},
		ui.Key_Event{key = .Left, down = true, repeat = true},
		ui.Key_Event{key = .Left, down = true, repeat = true},
		ui.Key_Event{key = .Left},
	})
}

// Windows merges repeats that the program has not read yet into one message
// with a repeat count. The first of a fresh press is not a repeat.
@(test)
merged_repeats_arrive_one_event_each :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_CHAR, 0xE9, key_lparam(0, repeats = 2))
	post(&f, win32.WM_KEYDOWN, win32.VK_LEFT, key_lparam(SCAN_LEFT, extended = true, was_down = true, repeats = 3))
	post(&f, win32.WM_KEYDOWN, win32.VK_SPACE, key_lparam(SCAN_SPACE, repeats = 3))
	expect_events(t, pump_events(&f), {
		ui.Text_Event{text = "é"},
		ui.Text_Event{text = "é"},
		ui.Key_Event{key = .Left, down = true, repeat = true},
		ui.Key_Event{key = .Left, down = true, repeat = true},
		ui.Key_Event{key = .Left, down = true, repeat = true},
		ui.Key_Event{key = .Space, down = true, text = " "},
		ui.Key_Event{key = .Space, down = true, repeat = true, text = " "},
		ui.Key_Event{key = .Space, down = true, repeat = true, text = " "},
	})

	// Outside a pump the copies wait for the next one.
	win32.SendMessageW(f.hwnd, win32.WM_CHAR, 'x', key_lparam(0, repeats = 2))
	expect_events(t, pump_events(&f), {ui.Text_Event{text = "x"}, ui.Text_Event{text = "x"}})
}

// Keys whose text is the same on every layout, so the test holds wherever it runs.
@(test)
a_key_press_that_types_is_one_event_with_its_text :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_KEYDOWN, win32.VK_NUMPAD7, key_lparam(SCAN_NUMPAD_7))
	post(&f, win32.WM_KEYDOWN, win32.VK_SPACE, key_lparam(SCAN_SPACE))
	post(&f, win32.WM_KEYUP, win32.VK_SPACE, key_lparam(SCAN_SPACE, up = true))
	expect_events(t, pump_events(&f), {
		ui.Key_Event{key = .Num_7, down = true, text = "7"},
		ui.Key_Event{key = .Space, down = true, text = " "},
		ui.Key_Event{key = .Space},
	})
}

@(test)
a_command_press_types_nothing :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	previous := hold_keys(win32.VK_CONTROL, win32.VK_LCONTROL)
	defer restore_keys(previous)

	// TranslateMessage turns Ctrl+C into the control character 0x03.
	post(&f, win32.WM_KEYDOWN, 'C', key_lparam(SCAN_C))
	expect_events(t, pump_events(&f), {ui.Key_Event{key = .C, mods = {.Ctrl}, down = true}})
}

@(test)
characters_no_key_press_typed_arrive_as_text :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_CHAR, 0xE9)
	post(&f, win32.WM_CHAR, 0xD83D)
	post(&f, win32.WM_CHAR, 0xDE00)
	post(&f, win32.WM_CHAR, 0x01)
	post(&f, win32.WM_UNICHAR, 0x1F600)
	expect_events(t, pump_events(&f), {ui.Text_Event{text = "é"}, ui.Text_Event{text = "😀"}, ui.Text_Event{text = "😀"}})
}

// A character queued behind a press that types nothing came from elsewhere.
@(test)
a_character_no_press_typed_is_not_attached_to_the_press_before_it :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_KEYDOWN, win32.VK_LEFT, key_lparam(SCAN_LEFT, extended = true))
	post(&f, win32.WM_CHAR, 0xE9)
	post(&f, win32.WM_KEYDOWN, win32.VK_NUMPAD7, key_lparam(SCAN_NUMPAD_7))
	post(&f, win32.WM_KEYUP, win32.VK_NUMPAD7, key_lparam(SCAN_NUMPAD_7, up = true))
	expect_events(t, pump_events(&f), {
		ui.Key_Event{key = .Left, down = true},
		ui.Text_Event{text = "é"},
		ui.Key_Event{key = .Num_7, down = true, text = "7"},
		ui.Key_Event{key = .Num_7},
	})
}

@(test)
pointer_moves_and_presses_arrive_in_logical_pixels :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_MOUSEMOVE, 0, point_lparam(25, 50))
	post(&f, win32.WM_LBUTTONDOWN, win32.MK_LBUTTON | win32.MK_SHIFT, point_lparam(25, 50))
	post(&f, win32.WM_MOUSEMOVE, win32.MK_LBUTTON, point_lparam(-10, 75))
	post(&f, win32.WM_LBUTTONUP, 0, point_lparam(-10, 75))
	post(&f, win32.WM_XBUTTONDOWN, win32.XBUTTON1 << 16, point_lparam(5, 10))
	post(&f, win32.WM_XBUTTONUP, win32.XBUTTON1 << 16, point_lparam(5, 10))
	// The window is never under the real pointer, so the first move also
	// arranges the leave that arrives last.
	expect_events(t, pump_events(&f), {
		ui.Pointer_Event{kind = .Move, pos = {20, 40}},
		ui.Pointer_Event{kind = .Down, pos = {20, 40}, button = .Left, mods = {.Shift}},
		ui.Pointer_Event{kind = .Move, pos = {-8, 60}},
		ui.Pointer_Event{kind = .Up, pos = {-8, 60}, button = .Left},
		ui.Pointer_Event{kind = .Down, pos = {4, 8}, button = .Back},
		ui.Pointer_Event{kind = .Up, pos = {4, 8}, button = .Back},
		ui.Pointer_Event{kind = .Leave, pos = {4, 8}},
	})
}

@(test)
the_window_holds_the_pointer_while_a_button_is_down :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_RBUTTONDOWN, win32.MK_RBUTTON, point_lparam(10, 10))
	pump_events(&f)
	testing.expect_value(t, win32.GetCapture(), f.hwnd)
	post(&f, win32.WM_RBUTTONUP, 0, point_lparam(10, 10))
	pump_events(&f)
	testing.expect_value(t, win32.GetCapture(), nil)

	// A capture taken away mid-press cancels the press where the pointer
	// was. It is no release: a release would click, or drop a drag.
	post(&f, win32.WM_MBUTTONDOWN, win32.MK_MBUTTON, point_lparam(15, 30))
	pump_events(&f)
	win32.ReleaseCapture()
	expect_events(t, pump_events(&f), {ui.Pointer_Event{kind = .Cancel, pos = {12, 24}, button = .Middle}})

	// Windows cancels a mode, as it does when a message box opens or the
	// window is deactivated, and DefWindowProc lets the capture go.
	post(&f, win32.WM_LBUTTONDOWN, win32.MK_LBUTTON, point_lparam(15, 30))
	pump_events(&f)
	testing.expect_value(t, win32.GetCapture(), f.hwnd)
	win32.SendMessageW(f.hwnd, win32.WM_CANCELMODE, 0, 0)
	testing.expect_value(t, win32.GetCapture(), nil)
	expect_events(t, pump_events(&f), {ui.Pointer_Event{kind = .Cancel, pos = {12, 24}, button = .Left}})
}

@(test)
the_wheel_scrolls_both_ways_on_both_axes :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	lines, chars: u32
	win32.SystemParametersInfoW(win32.SPI_GETWHEELSCROLLLINES, 0, &lines, 0)
	win32.SystemParametersInfoW(win32.SPI_GETWHEELSCROLLCHARS, 0, &chars, 0)
	if lines != 3 || chars != 3 {
		log.warnf("skipped: the expected deltas are for 3 lines and 3 characters per notch, the Windows default; this machine has %d and %d", lines, chars)
		return
	}

	at := screen_lparam(&f, 25, 50)
	post(&f, win32.WM_MOUSEWHEEL, wheel_wparam(120), at)
	post(&f, win32.WM_MOUSEWHEEL, wheel_wparam(-240), at)
	post(&f, win32.WM_MOUSEHWHEEL, wheel_wparam(120), at)
	post(&f, win32.WM_MOUSEHWHEEL, wheel_wparam(-120), at)
	// A touchpad pinch: a fraction of a notch with Ctrl.
	post(&f, win32.WM_MOUSEWHEEL, wheel_wparam(30, win32.MK_CONTROL), at)
	expect_events(t, pump_events(&f), {
		ui.Scroll_Event{pos = {20, 40}, delta = {0, -60}},
		ui.Scroll_Event{pos = {20, 40}, delta = {0, 120}},
		ui.Scroll_Event{pos = {20, 40}, delta = {60, 0}},
		ui.Scroll_Event{pos = {20, 40}, delta = {-60, 0}},
		ui.Scroll_Event{pos = {20, 40}, delta = {0, -15}, precise = true, mods = {.Ctrl}},
	})
}

@(test)
focus_resize_and_close_arrive_in_order :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	post(&f, win32.WM_SETFOCUS)
	post(&f, win32.WM_SIZE, win32.SIZE_RESTORED, point_lparam(TEST_SIZE_PX.x, TEST_SIZE_PX.y))
	post(&f, win32.WM_KILLFOCUS)
	post(&f, win32.WM_CLOSE)
	expect_events(t, pump_events(&f), {
		ui.Window_Event{kind = .Focus_Gained},
		ui.Window_Event{kind = .Resized},
		ui.Key_Event{},
		ui.Window_Event{kind = .Focus_Lost},
		ui.Window_Event{kind = .Close_Requested},
	})
	info := platform.window_info(&f.p, f.w)
	testing.expect_value(t, info.size, TEST_SIZE)
	testing.expect_value(t, info.active, false)
}
