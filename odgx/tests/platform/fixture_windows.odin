package platform_test

import "core:fmt"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "odgx:gpu"
import "odgx:platform"
import "odgx:ui"

foreign import user32 "system:User32.lib"

@(default_calling_convention = "system")
foreign user32 {
	// Sets the key state of the calling thread only, which is the state
	// GetKeyState and TranslateMessage read on that thread.
	SetKeyboardState :: proc(state: [^]u8) -> win32.BOOL ---
}

// The platform is one per process, and the test runner runs tests on several
// threads, so the tests take turns. A test that makes its platform without
// fixture_open takes its turn here itself.
one_platform_at_a_time: sync.Mutex

// The scale every fixture window runs at: not 1, and not the scale of the
// monitor the window opened on.
TEST_DPI :: 120
TEST_SCALE :: f32(TEST_DPI) / 96

// The client size of a fixture window, in logical and in physical pixels.
// Windows keeps a window with a caption at least SM_CXMIN wide, about 200
// physical pixels at 150%, so this is the narrowest size every scale allows.
TEST_SIZE :: ui.Logical{256, 64}
TEST_SIZE_PX :: [2]i32{320, 80}

Fixture :: struct {
	p:    platform.Platform,
	w:    platform.Window,
	hwnd: win32.HWND,
	out:  [dynamic]platform.Event_Out,
	keys: [256]u8, // the thread's key state before the fixture cleared it
}

// Opens one small window that is never shown and never activated, moves it to
// TEST_DPI the way Windows does on a monitor change unless `at_test_dpi` is
// false, and drains the events that opening produced. False when that failed;
// the failure is reported.
fixture_open :: proc(f: ^Fixture, t: ^testing.T, chrome := ui.Chrome.System, desc := platform.Desc{app_name = "platform_test"}, at_test_dpi := true) -> bool {
	sync.mutex_lock(&one_platform_at_a_time)
	if err := platform.init(&f.p, desc); err != .None {
		sync.mutex_unlock(&one_platform_at_a_time)
		testing.expect_value(t, err, platform.Error.None)
		return false
	}
	w, err := platform.window_open(&f.p, {title = "platform_test", size = TEST_SIZE, min_size = {16, 16}, chrome = chrome})
	if err != .None {
		platform.destroy(&f.p)
		sync.mutex_unlock(&one_platform_at_a_time)
		testing.expect_value(t, err, platform.Error.None)
		return false
	}
	f.keys = hold_keys()
	f.w = w
	f.hwnd = win32.HWND(platform.surface_target(&f.p, w).(gpu.Hwnd_Target).hwnd)
	if at_test_dpi {
		suggested := window_rect_for_client(f.hwnd, TEST_SIZE_PX)
		win32.SendMessageW(f.hwnd, win32.WM_DPICHANGED, win32.WPARAM(TEST_DPI | TEST_DPI << 16), win32.LPARAM(uintptr(&suggested)))
	}
	drain(f)
	return true
}

fixture_close :: proc(f: ^Fixture) {
	restore_keys(f.keys)
	platform.destroy(&f.p)
	delete(f.out)
	sync.mutex_unlock(&one_platform_at_a_time)
}

// The window rectangle, at the window's current position, whose client area
// is `client` physical pixels: what WM_DPICHANGED suggests for that size.
window_rect_for_client :: proc(hwnd: win32.HWND, client: [2]i32) -> win32.RECT {
	window, inner: win32.RECT
	win32.GetWindowRect(hwnd, &window)
	win32.GetClientRect(hwnd, &inner)
	frame := [2]i32{(window.right - window.left) - inner.right, (window.bottom - window.top) - inner.bottom}
	return {window.left, window.top, window.left + client.x + frame.x, window.top + client.y + frame.y}
}

drain :: proc(f: ^Fixture) {
	for _ in 0 ..< 4 {
		clear(&f.out)
		platform.pump(&f.p, 0, nil, &f.out)
	}
	clear(&f.out)
}

// One pump with no wait, and the events it delivered for the fixture window,
// with their time stamps zeroed so they compare with literal values.
pump_events :: proc(f: ^Fixture) -> []ui.Event {
	clear(&f.out)
	platform.pump(&f.p, 0, nil, &f.out, context.temp_allocator)
	events := make([dynamic]ui.Event, context.temp_allocator)
	for out in f.out {
		if out.window != f.w {continue}
		event := out.event
		#partial switch &e in event {
		case ui.Key_Event:
			e.time_ns = 0
		case ui.Pointer_Event:
			e.time_ns = 0
		}
		append(&events, event)
	}
	return events[:]
}

expect_events :: proc(t: ^testing.T, got: []ui.Event, want: []ui.Event, loc := #caller_location) {
	got_text := fmt.tprint(got)
	want_text := fmt.tprint(want)
	testing.expectf(t, got_text == want_text, "\n got: %s\nwant: %s", got_text, want_text, loc = loc)
}

post :: proc(f: ^Fixture, msg: win32.UINT, wparam: win32.WPARAM = 0, lparam: win32.LPARAM = 0) {
	win32.PostMessageW(f.hwnd, msg, wparam, lparam)
}

// A point packed the way mouse messages carry it.
point_lparam :: proc(x, y: i32) -> win32.LPARAM {
	return win32.LPARAM(uintptr(u32(u16(i16(x))) | u32(u16(i16(y))) << 16))
}

// The screen point of a client point in physical pixels, packed.
screen_lparam :: proc(f: ^Fixture, x, y: i32) -> win32.LPARAM {
	point := win32.POINT{x, y}
	win32.ClientToScreen(f.hwnd, &point)
	return point_lparam(point.x, point.y)
}

// The lParam of a key message: the repeat count, the scan code, and the flags.
key_lparam :: proc(scan: u32, extended := false, was_down := false, up := false, repeats: u32 = 1) -> win32.LPARAM {
	bits := repeats | scan << 16
	if extended {bits |= 1 << 24}
	if was_down || up {bits |= 1 << 30}
	if up {bits |= 1 << 31}
	return win32.LPARAM(uintptr(bits))
}

// Holds keys down in this thread's key state until the returned state is restored.
hold_keys :: proc(keys: ..u8) -> (previous: [256]u8) {
	win32.GetKeyboardState(win32.PBYTE(&previous[0]))
	state: [256]u8
	for key in keys {state[key] = 0x80}
	SetKeyboardState(&state[0])
	return previous
}

restore_keys :: proc(previous: [256]u8) {
	previous := previous
	SetKeyboardState(&previous[0])
}

// The wParam of a wheel message: the signed distance and the buttons and keys held.
wheel_wparam :: proc(distance: i16, keys: u32 = 0) -> win32.WPARAM {
	return win32.WPARAM(uintptr(u32(cast(u16)distance) << 16 | keys))
}
