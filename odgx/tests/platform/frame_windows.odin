package platform_test

import win32 "core:sys/windows"
import "core:testing"
import "trellis:platform"
import "trellis:ui"

// A title bar 32 px tall across the 256 px window, buttons on the right,
// topmost first the way ui publishes them.
TITLE_BAR :: ui.Window_Out {
	regions = {
		0 = {rect = {{210, 0}, {256, 32}}, zone = .Close},
		1 = {rect = {{164, 0}, {210, 32}}, zone = .Maximize},
		2 = {rect = {{118, 0}, {164, 32}}, zone = .Minimize},
		3 = {rect = {{0, 0}, {256, 32}}, zone = .Caption},
	},
	region_count = 4,
}

// The hit-test code Windows gets for a logical point of the client area.
hit_test :: proc(f: ^Fixture, x, y: f32) -> win32.LRESULT {
	return win32.SendMessageW(f.hwnd, win32.WM_NCHITTEST, 0, screen_lparam(f, i32(x * TEST_SCALE), i32(y * TEST_SCALE)))
}

@(test)
the_custom_frame_answers_hit_tests_from_the_published_regions :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom) {return}
	defer fixture_close(&f)
	out := TITLE_BAR
	platform.window_publish(&f.p, f.w, &out)

	testing.expect_value(t, hit_test(&f, 20, 16), win32.HTCAPTION)
	testing.expect_value(t, hit_test(&f, 130, 16), win32.HTMINBUTTON)
	testing.expect_value(t, hit_test(&f, 180, 16), win32.HTMAXBUTTON)
	testing.expect_value(t, hit_test(&f, 230, 16), win32.HTCLOSE)
	testing.expect_value(t, hit_test(&f, 100, 48), win32.HTCLIENT)
	// The top edge still resizes the window, over the caption as over its buttons.
	testing.expect_value(t, hit_test(&f, 100, 0), win32.HTTOP)
	testing.expect_value(t, hit_test(&f, 230, 0), win32.HTTOP)
}

@(test)
the_custom_frame_gives_the_whole_top_of_the_window_to_the_client_area :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom) {return}
	defer fixture_close(&f)

	window: win32.RECT
	win32.GetWindowRect(f.hwnd, &window)
	origin: win32.POINT
	win32.ClientToScreen(f.hwnd, &origin)
	testing.expect_value(t, origin.y, window.top)
	testing.expect_value(t, platform.window_info(&f.p, f.w).size, TEST_SIZE)
}

@(test)
the_system_frame_keeps_its_own_caption :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .System) {return}
	defer fixture_close(&f)
	out := TITLE_BAR
	platform.window_publish(&f.p, f.w, &out)

	testing.expect_value(t, hit_test(&f, 230, 16), win32.HTCLIENT)
	window: win32.RECT
	win32.GetWindowRect(f.hwnd, &window)
	origin: win32.POINT
	win32.ClientToScreen(f.hwnd, &origin)
	testing.expect(t, origin.y > window.top, "the system caption sits above the client area")
}

@(test)
the_pointer_over_a_caption_button_reaches_the_ui :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom) {return}
	defer fixture_close(&f)
	out := TITLE_BAR
	platform.window_publish(&f.p, f.w, &out)

	// Hovering the maximize button, then a press on close and its release.
	post(&f, win32.WM_NCMOUSEMOVE, win32.HTMAXBUTTON, screen_lparam(&f, 225, 20))
	post(&f, win32.WM_NCLBUTTONDOWN, win32.HTCLOSE, screen_lparam(&f, 290, 20))
	expect_events(t, pump_events(&f), {
		ui.Pointer_Event{kind = .Move, pos = {180, 16}},
		ui.Pointer_Event{kind = .Down, pos = {232, 16}, button = .Left},
		// The pointer is not over the window, so Windows reports a leave.
		ui.Pointer_Event{kind = .Leave, pos = {232, 16}},
	})
	// The press holds the pointer, so the release arrives as a client message.
	testing.expect_value(t, win32.GetCapture(), f.hwnd)
	post(&f, win32.WM_LBUTTONUP, 0, point_lparam(290, 20))
	expect_events(t, pump_events(&f), {
		ui.Pointer_Event{kind = .Up, pos = {232, 16}, button = .Left},
		ui.Window_Event{kind = .Close_Requested},
	})
}

@(test)
a_press_that_leaves_its_caption_button_does_nothing :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom) {return}
	defer fixture_close(&f)
	out := TITLE_BAR
	platform.window_publish(&f.p, f.w, &out)

	post(&f, win32.WM_NCLBUTTONDOWN, win32.HTCLOSE, screen_lparam(&f, 290, 20))
	post(&f, win32.WM_LBUTTONUP, 0, point_lparam(100, 20))
	expect_events(t, pump_events(&f), {
		ui.Pointer_Event{kind = .Down, pos = {232, 16}, button = .Left},
		ui.Pointer_Event{kind = .Up, pos = {80, 16}, button = .Left},
	})
}

@(test)
a_close_action_asks_the_host :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	platform.window_act(&f.p, f.w, ui.Close_Window{})
	expect_events(t, pump_events(&f), {ui.Window_Event{kind = .Close_Requested}})
}

@(test)
the_window_keeps_its_minimum_size :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom) {return}
	defer fixture_close(&f)

	limits: win32.MINMAXINFO
	win32.SendMessageW(f.hwnd, win32.WM_GETMINMAXINFO, 0, win32.LPARAM(uintptr(&limits)))
	window, client: win32.RECT
	win32.GetWindowRect(f.hwnd, &window)
	win32.GetClientRect(f.hwnd, &client)
	// The fixture asks for 16 x 16, which is 20 x 20 physical at 1.25, plus the frame.
	frame := [2]i32{(window.right - window.left) - client.right, (window.bottom - window.top) - client.bottom}
	testing.expect_value(t, limits.ptMinTrackSize, win32.POINT{20 + frame.x, 20 + frame.y})
}

@(test)
a_window_stays_hidden_and_cloaked_until_it_is_shown_but_still_renders :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom) {return}
	defer fixture_close(&f)

	cloaked: u32
	win32.DwmGetWindowAttribute(f.hwnd, u32(win32.DWMWINDOWATTRIBUTE.DWMWA_CLOAKED), &cloaked, size_of(cloaked))
	testing.expect_value(t, cloaked, 1) // DWM_CLOAKED_APP: by the platform, not the shell
	testing.expect_value(t, bool(win32.IsWindowVisible(f.hwnd)), false)
	info := platform.window_info(&f.p, f.w)
	testing.expect_value(t, info.visible, false)
	// The host draws the first frame before it shows the window.
	testing.expect_value(t, info.occluded, false)
}

@(test)
the_frame_is_dark :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	dark: win32.BOOL
	hr := win32.DwmGetWindowAttribute(f.hwnd, u32(win32.DWMWINDOWATTRIBUTE.DWMWA_USE_IMMERSIVE_DARK_MODE), &dark, size_of(dark))
	testing.expect_value(t, hr, 0)
	testing.expect_value(t, dark, true)
}
