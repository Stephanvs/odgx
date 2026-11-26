// A real host on the real platform and GPU, driven by a script: windows open
// hidden (ODGX_HIDDEN) and close when the script quits.
package host_test

import "core:fmt"
import "core:log"
import "core:os"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "odgx:host"
import "odgx:ui"
import example_style "odgx:examples"

// One host at a time: the platform exists once per process, and the script and
// ODGX_HIDDEN are read from the process's environment.
window_tests: sync.Mutex

// Writes `script` to build/host-test/<name>.script, points ODGX_SCRIPT at
// it, and sets ODGX_HIDDEN, so no window shows on the desktop.
script_env :: proc(t: ^testing.T, name, script: string) -> bool {
	_ = os.make_directory_all("build/host-test")
	path := fmt.tprintf("build/host-test/%s.script", name)
	if !testing.expect_value(t, os.write_entire_file(path, transmute([]u8)script), nil) {return false}
	_ = os.set_env("ODGX_SCRIPT", path)
	_ = os.set_env("ODGX_HIDDEN", "1")
	return true
}

script_env_clear :: proc() {
	os.unset_env("ODGX_SCRIPT")
	os.unset_env("ODGX_HIDDEN")
}

// Whether a top-level window of this process titled `title` exists, hidden or
// not, and whether it is visible now.
window_titled :: proc(title: win32.wstring) -> (found, visible: bool) {
	hwnd := own_window(title)
	return hwnd != nil, hwnd != nil && bool(win32.IsWindowVisible(hwnd))
}

// The top-level window of this process titled `title`; nil when there is
// none. Another checkout's tests may run at the same time with windows of the
// same titles, and FindWindowW alone would find theirs.
own_window :: proc(title: win32.wstring) -> win32.HWND {
	for hwnd := win32.FindWindowExW(nil, nil, nil, title); hwnd != nil; hwnd = win32.FindWindowExW(nil, hwnd, nil, title) {
		process: win32.DWORD
		win32.GetWindowThreadProcessId(hwnd, &process)
		if process == win32.GetCurrentProcessId() {return hwnd}
	}
	return nil
}

KEYS_TITLE :: "odgx host keys test"

Keys_App :: struct {
	clicks:       int,
	frames:       int,
	seen_window:  bool,
	seen_visible: bool,
}

build_keys :: proc(cx: ^ui.Context, state: ^Keys_App) {
	signal: ui.Signal
	if ui.button(cx, "Press", &signal, style = {w = ui.px(60), h = ui.px(22)}) {ui.label(cx, "Press")}
	if signal.clicked {state.clicks += 1}
	if !ui.settling(cx) {
		state.frames += 1
		found, visible := window_titled(win32.L(KEYS_TITLE))
		state.seen_window ||= found
		state.seen_visible ||= visible
	}
}

// The script's `key` command against the framework's default keymap, which the
// host uses when the application gives it none: Tab focuses the button, and
// Enter clicks it.
@(test)
tab_then_enter_in_a_script_clicks_the_button_of_a_hidden_window :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "keys", "wait 50\nkey tab\nkey enter\nwait 100\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	state: Keys_App
	_, open_err := host.open_window(&h, {title = KEYS_TITLE, size = {240, 120}}, &state, build_keys)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, state.clicks, 1)
	testing.expect(t, state.frames >= 3, "the window ran a frame for each key")
	testing.expect(t, state.seen_window, "the build found its own window")
	testing.expect(t, !state.seen_visible, "the window stayed hidden")
}

Reentry_App :: struct {
	h:         ^host.Host,
	frames:    int,
	in_move:   bool, // the callback runs in the first frame on the hardware device, not in frame 2
	called_in: int, // the frame that ran the callback, from 1; 0 = none
}

// Frame 2 runs the platform's modal callback, as a native dialog opened from a
// build would: the OS loop calls back into the host while the frame runs.
build_reentry :: proc(cx: ^ui.Context, app: ^Reentry_App) {
	if !ui.settling(cx) {
		app.frames += 1
		due := app.h.device.adapter == .Hardware if app.in_move else app.frames == 2
		if due && app.called_in == 0 {
			app.called_in = app.frames
			p := &app.h.platform_layer
			p.desc.on_modal_tick(p.desc.user)
		}
	}
	ui.label(cx, "reentry")
}

// The callback cannot run a frame inside a frame, so the window stays due, and
// a third frame runs after the second. Frame 2 is the one for the window
// events the OS sends a new window; nothing else asks for a frame.
@(test)
a_modal_callback_during_a_frame_leaves_the_window_due :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "reentry", "wait 200\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	// The frames counted here are this test's own; the move to the hardware device would add one.
	init_err := host.init(&h, {app_name = "host test", wait_for_hardware = true})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Reentry_App {
		h = &h,
	}
	_, open_err := host.open_window(&h, {title = "reentry", size = {240, 120}}, &app, build_reentry)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, app.frames, 3)
}

// The same on the default path, with the callback in the window's frame of the
// move to the hardware device. The window is idle after the move, so exactly
// one frame follows the one that ran the callback.
@(test)
a_modal_callback_during_the_frame_of_the_move_leaves_the_window_due :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !hardware_present() {
		log.info("skipped: no hardware device on this machine, so nothing moves")
		return
	}
	if !script_env(t, "reentry-moved", "wait 1000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Reentry_App {
		h       = &h,
		in_move = true,
	}
	_, open_err := host.open_window(&h, {title = "reentry", size = {240, 120}}, &app, build_reentry)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	if !testing.expect(t, app.called_in > 0, "a frame drew on the hardware device and ran the callback") {return}
	testing.expectf(t, app.frames == app.called_in + 1, "%d frames followed the one that ran the callback, not 1", app.frames - app.called_in)
}

Field_App :: struct {
	field: ui.Text_Field,
}

build_field :: proc(cx: ^ui.Context, app: ^Field_App) {
	example_style.field(cx, &app.field, name = "Field", take_focus = true)
}

// `quit` in the same step as `type` runs after the typed keys reach the field.
@(test)
a_quit_right_after_typing_keeps_what_was_typed :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "type-quit", "wait 50\ntype abc\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Field_App
	_, open_err := host.open_window(&h, {title = "type-quit", size = {240, 120}}, &app, build_field)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, ui.text_field_string(&app.field), "abc")
}
