package platform_test

import win32 "core:sys/windows"
import "core:testing"
import "trellis:platform"
import "trellis:ui"

@(test)
a_scale_change_reports_the_new_scale_and_takes_the_suggested_rectangle :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	out := ui.Window_Out{ime = {active = true, caret = {{40, 8}, {41, 24}}}}
	platform.window_publish(&f.p, f.w, &out)

	// The window lands on a 200% monitor, a little to the right.
	suggested := window_rect_for_client(f.hwnd, {512, 128})
	suggested.left += 7
	suggested.right += 7
	// Sent, as Windows does: a system message that carries a pointer cannot be posted.
	win32.SendMessageW(f.hwnd, win32.WM_DPICHANGED, win32.WPARAM(192 | 192 << 16), win32.LPARAM(uintptr(&suggested)))
	expect_events(t, pump_events(&f), {ui.Window_Event{kind = .Resized}, ui.Window_Event{kind = .Scale_Changed}})

	window: win32.RECT
	win32.GetWindowRect(f.hwnd, &window)
	testing.expect_value(t, window, suggested)
	info := platform.window_info(&f.p, f.w)
	testing.expect_value(t, info.scale, 2)
	testing.expect_value(t, info.size, ui.Logical{256, 64})
	// The caret stayed where it was in logical pixels, and the candidate window followed it.
	testing.expect_value(t, ime_placement(f.hwnd), Ime_Placement{{80, 16}, {80, 16, 82, 48}})
}

// Asked at the window's real DPI, Windows' own frame computes the window from
// the answer, so the answer is right when the client area comes out at the
// logical size the window had.
expect_scaled_size_keeps_the_client :: proc(t: ^testing.T, chrome: ui.Chrome, loc := #caller_location) {
	f: Fixture
	if !fixture_open(&f, t, chrome = chrome) {return}
	defer fixture_close(&f)

	dpi := win32.GetDpiForWindow(f.hwnd)
	size: win32.SIZE
	testing.expect_value(t, win32.SendMessageW(f.hwnd, win32.WM_GETDPISCALEDSIZE, win32.WPARAM(dpi), win32.LPARAM(uintptr(&size))), 1, loc = loc)
	win32.SetWindowPos(f.hwnd, nil, 0, 0, size.cx, size.cy, win32.SWP_NOMOVE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE)
	client: win32.RECT
	win32.GetClientRect(f.hwnd, &client)
	want := [2]i32{i32(TEST_SIZE.x * f32(dpi) / 96 + 0.5), i32(TEST_SIZE.y * f32(dpi) / 96 + 0.5)}
	testing.expect_value(t, [2]i32{client.right, client.bottom}, want, loc = loc)
}

@(test)
the_size_for_a_new_scale_keeps_the_client_area_of_the_system_frame :: proc(t: ^testing.T) {
	expect_scaled_size_keeps_the_client(t, .System)
}

@(test)
the_size_for_a_new_scale_keeps_the_client_area_of_the_custom_frame :: proc(t: ^testing.T) {
	expect_scaled_size_keeps_the_client(t, .Custom)
}
