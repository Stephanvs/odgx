// A hidden window of a real host, clicked on its caption buttons the way
// Windows delivers such a click: a non-client press, then a client release. A
// script cannot reach these buttons on Windows, where ui leaves them to the OS.
package host_test

import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"
import example_style "odgx:examples"
import "odgx:host"
import "odgx:ui"

CAPTION_TITLE :: "odgx host caption"
CAPTION_SIZE :: ui.Logical{640, 400}

Caption_App :: struct {
	frames:         int, // atomic: the clicker reads it
	maximized:      bool, // atomic: what the last frame was told
	maximized_size: ui.Logical, // the first frame told it was maximized
	restored_size:  ui.Logical, // the first frame after that told it was not
}

// The caption buttons sit at the right of the title bar, 46 px wide each.
build_caption :: proc(cx: ^ui.Context, app: ^Caption_App) {
	if ui.title_bar(cx, {w = ui.grow(), h = ui.px(34)}) {
		ui.label(cx, "caption")
		ui.spacer(cx)
		names := [ui.Caption_Control]string{.Minimize = "Minimize", .Maximize = "Maximize", .Close = "Close"}
		for control in ui.Caption_Control {
			s: ui.Signal
			ui.caption_region(cx, control, names[control], &s, {w = ui.px(46), h = ui.grow()})
		}
	}
	if ui.settling(cx) {return}
	if cx.input.maximized && app.maximized_size == {} {app.maximized_size = cx.input.size}
	if !cx.input.maximized && app.maximized_size != {} && app.restored_size == {} {app.restored_size = cx.input.size}
	sync.atomic_store(&app.maximized, cx.input.maximized)
	sync.atomic_add(&app.frames, 1)
}

Caption_State :: enum u8 {
	Started, // the window ran its first two frames
	Maximized, // a frame saw it maximized
	Restored, // a frame saw it restored
	Minimized, // it is minimized
}

Clicker :: struct {
	app:                ^Caption_App,
	hwnd:               win32.HWND,
	reached:            bit_set[Caption_State],
	shown:              bool, // the window was visible at some state
	foreground_changed: bool, // the foreground window at some state was not the one before the clicks
	work_size:          [2]i32, // of the window's display, in physical pixels
	scale:              f32,
}

caption_state :: proc(c: ^Clicker, state: Caption_State) -> bool {
	switch state {
	case .Started:
		return sync.atomic_load(&c.app.frames) >= 2
	case .Maximized:
		return sync.atomic_load(&c.app.maximized)
	case .Restored:
		return !sync.atomic_load(&c.app.maximized)
	case .Minimized:
		return bool(win32.IsIconic(c.hwnd))
	}
	return false
}

// Presses and releases the caption button whose centre is `from_right`
// logical pixels from the right edge, halfway down the 34 px title bar.
click_caption_button :: proc(c: ^Clicker, hit: win32.WPARAM, from_right: f32) {
	client: win32.RECT
	win32.GetClientRect(c.hwnd, &client)
	point := win32.POINT{client.right - i32(from_right * c.scale), i32(17 * c.scale)}
	screen := point
	win32.ClientToScreen(c.hwnd, &screen)
	pack :: proc(p: win32.POINT) -> win32.LPARAM {return win32.LPARAM(uintptr(u32(u16(i16(p.x))) | u32(u16(i16(p.y))) << 16))}
	win32.PostMessageW(c.hwnd, win32.WM_NCLBUTTONDOWN, hit, pack(screen))
	win32.PostMessageW(c.hwnd, win32.WM_LBUTTONUP, 0, pack(point))
}

// Maximize, maximize again to restore, then minimize, each once the frame
// before has seen the state the click before made. Then closes the window.
run_clicker :: proc(c: ^Clicker) {
	start := time.tick_now()
	foreground: win32.HWND
	clicks := [Caption_State]struct {
		hit:        win32.WPARAM,
		from_right: f32,
	} {
		.Started   = {win32.HTMAXBUTTON, 69},
		.Maximized = {win32.HTMAXBUTTON, 69},
		.Restored  = {win32.HTMINBUTTON, 115},
		.Minimized = {},
	}
	states: for state in Caption_State {
		for !caption_state(c, state) {
			if time.tick_since(start) > PROBE_TIMEOUT {break states}
			time.sleep(time.Millisecond)
		}
		c.reached += {state}
		if state == .Started {
			foreground = win32.GetForegroundWindow()
			info := win32.MONITORINFO {
				cbSize = size_of(win32.MONITORINFO),
			}
			win32.GetMonitorInfoW(win32.MonitorFromWindow(c.hwnd, .MONITOR_DEFAULTTONEAREST), &info)
			c.work_size = {info.rcWork.right - info.rcWork.left, info.rcWork.bottom - info.rcWork.top}
			c.scale = f32(win32.GetDpiForWindow(c.hwnd)) / 96
		}
		c.shown ||= bool(win32.IsWindowVisible(c.hwnd))
		c.foreground_changed ||= win32.GetForegroundWindow() != foreground
		if click := clicks[state]; click.hit != 0 {click_caption_button(c, click.hit, click.from_right)}
	}
	post_close(win32.L(CAPTION_TITLE))
}

// The maximized frame has the work area of the window's display, as a window
// that Windows maximized would, and the restore brings back the size it opened
// at. The window never shows and never takes the foreground.
@(test)
a_hidden_window_clicked_on_its_caption_buttons_maximizes_restores_and_minimizes_unseen :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "caption", "wait 10000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	theme := example_style.one_dark()
	init_err := host.init(&h, {app_name = "host test", theme = &theme})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Caption_App
	_, open_err := host.open_window(&h, {title = CAPTION_TITLE, size = CAPTION_SIZE}, &app, build_caption)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	c := Clicker {
		app  = &app,
		hwnd = own_window(win32.L(CAPTION_TITLE)),
	}
	clicker := thread.create_and_start_with_poly_data(&c, run_clicker)
	run_err := host.run(&h)
	thread.join(clicker)
	thread.destroy(clicker)

	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, c.reached, bit_set[Caption_State]{.Started, .Maximized, .Restored, .Minimized})
	testing.expect_value(t, app.maximized_size, ui.Logical{f32(c.work_size.x) / c.scale, f32(c.work_size.y) / c.scale})
	testing.expect_value(t, app.restored_size, CAPTION_SIZE)
	testing.expect(t, !c.shown, "the window stayed hidden")
	testing.expect(t, !c.foreground_changed, "the foreground window stayed the one before the clicks")
}
