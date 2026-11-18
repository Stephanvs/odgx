// Wakers on a real host: a ring reaches the window it was made for, and a
// ring for a window that has closed does nothing.
package host_test

import "core:log"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "trellis:host"
import "trellis:ui"

SURVIVOR_TITLE :: "trellis host survivor"
CLOSING_TITLE :: "trellis host closing"

// Asks the OS to close a hidden window, as its close button would.
post_close :: proc(title: win32.wstring) -> bool {
	hwnd := own_window(title)
	return hwnd != nil && bool(win32.PostMessageW(hwnd, win32.WM_CLOSE, 0, 0))
}

Closed_Waker_App :: struct {
	frames:  int,
	closed:  ui.Waker, // the waker of the window that closes
	rang:    bool,
	rang_in: int, // the survivor's frame that rang, from 1
	// With a host, the survivor rings in its first frame on the hardware device,
	// not in its first frame after the close.
	h:       ^host.Host,
}

build_survivor :: proc(cx: ^ui.Context, app: ^Closed_Waker_App) {
	if !ui.settling(cx) {
		app.frames += 1
		moved := app.h == nil || app.h.device.adapter == .Hardware
		if found, _ := window_titled(win32.L(CLOSING_TITLE)); !found && moved && app.closed.ring != nil && !app.rang {
			app.rang = true
			app.rang_in = app.frames
			ui.wake(app.closed)
		}
	}
	ui.label(cx, "survivor")
}

build_closing :: proc(cx: ^ui.Context, app: ^Closed_Waker_App) {
	ui.label(cx, "closing")
}

// The survivor's first frame after the close rings the closed window's waker.
// The ring runs no frame: the survivor runs its first frame, one for the window
// events the OS sends a new window, one for the scripted move, and no more.
@(test)
ringing_the_waker_of_a_closed_window_runs_no_frame :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "closed-waker", "wait 100\nmove 5 5\nwait 150\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	// The frames counted here are this test's own; the move to the hardware device would add one.
	init_err := host.init(&h, {app_name = "host test", wait_for_hardware = true})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Closed_Waker_App
	_, survivor_err := host.open_window(&h, {title = SURVIVOR_TITLE, size = {240, 120}}, &app, build_survivor)
	if !testing.expectf(t, survivor_err == nil, "host.open_window: %v", survivor_err) {return}
	closing, closing_err := host.open_window(&h, {title = CLOSING_TITLE, size = {240, 120}}, &app, build_closing)
	if !testing.expectf(t, closing_err == nil, "host.open_window: %v", closing_err) {return}
	app.closed = host.waker(&h, closing)
	if !testing.expect(t, post_close(win32.L(CLOSING_TITLE)), "WM_CLOSE posted to the closing window") {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect(t, app.rang, "the survivor rang the closed window's waker")
	testing.expect_value(t, app.frames, 3)
}

// The same on the default path. The survivor rings in its frame of the move to
// the hardware device, and it is idle after the move, so the frame that rang
// is its last.
@(test)
ringing_the_waker_of_a_closed_window_runs_no_frame_on_the_default_path :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !hardware_present() {
		log.info("skipped: no hardware device on this machine, so nothing moves")
		return
	}
	if !script_env(t, "closed-waker-moved", "wait 1000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Closed_Waker_App {
		h = &h,
	}
	_, survivor_err := host.open_window(&h, {title = SURVIVOR_TITLE, size = {240, 120}}, &app, build_survivor)
	if !testing.expectf(t, survivor_err == nil, "host.open_window: %v", survivor_err) {return}
	closing, closing_err := host.open_window(&h, {title = CLOSING_TITLE, size = {240, 120}}, &app, build_closing)
	if !testing.expectf(t, closing_err == nil, "host.open_window: %v", closing_err) {return}
	app.closed = host.waker(&h, closing)
	if !testing.expect(t, post_close(win32.L(CLOSING_TITLE)), "WM_CLOSE posted to the closing window") {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect(t, app.rang, "the survivor rang the closed window's waker in its frame of the move")
	testing.expectf(t, app.frames == app.rang_in, "the survivor ran %d frames after the one that rang", app.frames - app.rang_in)
}
