package platform_test

import win32 "core:sys/windows"
import "core:testing"
import "trellis:platform"
import "trellis:ui"

// A click on a caption button of the custom frame, as Windows delivers it: the
// press as a non-client message, the release as a client one. `x` and `y` are
// logical.
click_caption :: proc(f: ^Fixture, zone: win32.WPARAM, x, y: f32) {
	scale := platform.window_info(&f.p, f.w).scale
	point := [2]i32{i32(x * scale), i32(y * scale)}
	post(f, win32.WM_NCLBUTTONDOWN, zone, screen_lparam(f, point.x, point.y))
	post(f, win32.WM_LBUTTONUP, 0, point_lparam(point.x, point.y))
	pump_events(f)
}

client_size :: proc(hwnd: win32.HWND) -> [2]i32 {
	client: win32.RECT
	win32.GetClientRect(hwnd, &client)
	return {client.right, client.bottom}
}

work_area_size :: proc(hwnd: win32.HWND) -> [2]i32 {
	info := win32.MONITORINFO {
		cbSize = size_of(win32.MONITORINFO),
	}
	win32.GetMonitorInfoW(win32.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST), &info)
	return {info.rcWork.right - info.rcWork.left, info.rcWork.bottom - info.rcWork.top}
}

// The window opens at the DPI of its display, so its maximized client area is
// exactly the work area. Every request goes through the caption buttons, the
// path a click takes on Windows, and the host's window_show is asked too.
@(test)
a_hidden_window_maximizes_restores_and_minimizes_without_showing_or_taking_the_foreground :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom, desc = {app_name = "platform_test", hidden = true}, at_test_dpi = false) {return}
	defer fixture_close(&f)
	out := TITLE_BAR
	platform.window_publish(&f.p, f.w, &out)
	foreground := win32.GetForegroundWindow()
	work := work_area_size(f.hwnd)

	platform.window_show(&f.p, f.w, activate = true)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)

	click_caption(&f, win32.HTMAXBUTTON, 180, 16)
	maximized := platform.window_info(&f.p, f.w)
	testing.expect_value(t, maximized.maximized, true)
	testing.expect_value(t, client_size(f.hwnd), work)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)

	click_caption(&f, win32.HTMAXBUTTON, 180, 16)
	restored := platform.window_info(&f.p, f.w)
	testing.expect_value(t, restored.maximized, false)
	testing.expect_value(t, restored.size, TEST_SIZE)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)

	click_caption(&f, win32.HTMINBUTTON, 130, 16)
	minimized := platform.window_info(&f.p, f.w)
	testing.expect_value(t, minimized.occluded, true)
	testing.expect_value(t, minimized.visible, false)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)
	testing.expect_value(t, win32.GetForegroundWindow(), foreground)

	// Leaving the minimized state would show the window, so it is dropped.
	platform.window_act(&f.p, f.w, ui.Toggle_Maximize{})
	testing.expect_value(t, platform.window_info(&f.p, f.w).occluded, true)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)
	testing.expect_value(t, win32.GetForegroundWindow(), foreground)
}

// The system commands that a double-click on the caption, the system menu, or
// another program sends take the same path as the caption buttons.
@(test)
a_hidden_window_takes_the_system_commands_without_showing_or_taking_the_foreground :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, desc = {app_name = "platform_test", hidden = true}, at_test_dpi = false) {return}
	defer fixture_close(&f)
	foreground := win32.GetForegroundWindow()

	post(&f, win32.WM_SYSCOMMAND, win32.SC_MAXIMIZE)
	pump_events(&f)
	maximized := platform.window_info(&f.p, f.w)
	testing.expect_value(t, maximized.maximized, true)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)
	testing.expect_value(t, win32.GetForegroundWindow(), foreground)

	post(&f, win32.WM_SYSCOMMAND, win32.SC_RESTORE)
	pump_events(&f)
	restored := platform.window_info(&f.p, f.w)
	testing.expect_value(t, restored.maximized, false)
	testing.expect_value(t, restored.size, TEST_SIZE)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)
	testing.expect_value(t, win32.GetForegroundWindow(), foreground)

	post(&f, win32.WM_SYSCOMMAND, win32.SC_MINIMIZE)
	pump_events(&f)
	testing.expect_value(t, platform.window_info(&f.p, f.w).occluded, true)
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)
	testing.expect_value(t, win32.GetForegroundWindow(), foreground)
}
