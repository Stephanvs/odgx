// A real host on the real platform and GPU, driven by a script: windows open
// hidden (TRELLIS_HIDDEN) and close when the script quits.
package host_test

import "core:fmt"
import "core:os"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "trellis:host"
import "trellis:ui"

// One host at a time: the platform exists once per process, and the script and
// TRELLIS_HIDDEN are read from the process's environment.
window_tests: sync.Mutex

// Writes `script` to build/host-test/<name>.script, points TRELLIS_SCRIPT at
// it, and sets TRELLIS_HIDDEN, so no window shows on the desktop.
script_env :: proc(t: ^testing.T, name, script: string) -> bool {
	_ = os.make_directory_all("build/host-test")
	path := fmt.tprintf("build/host-test/%s.script", name)
	if !testing.expect_value(t, os.write_entire_file(path, transmute([]u8)script), nil) {return false}
	_ = os.set_env("TRELLIS_SCRIPT", path)
	_ = os.set_env("TRELLIS_HIDDEN", "1")
	return true
}

script_env_clear :: proc() {
	os.unset_env("TRELLIS_SCRIPT")
	os.unset_env("TRELLIS_HIDDEN")
}

// Whether a top-level window titled `title` exists, hidden or not, and whether
// it is visible now.
window_titled :: proc(title: win32.wstring) -> (found, visible: bool) {
	hwnd := win32.FindWindowW(nil, title)
	return hwnd != nil, hwnd != nil && bool(win32.IsWindowVisible(hwnd))
}

Two_Windows :: struct {
	first_frames:  int,
	second_frames: int,
	opened:        bool,
}

build_first :: proc(cx: ^ui.Context, state: ^Two_Windows) {
	if !ui.settling(cx) {state.first_frames += 1}
	if !state.opened {
		state.opened = true
		ui.open_window(cx, {title = "second", size = {200, 100}}, state, build_second)
	}
	ui.label(cx, "first")
}

build_second :: proc(cx: ^ui.Context, state: ^Two_Windows) {
	if !ui.settling(cx) {state.second_frames += 1}
	ui.label(cx, "second")
}

@(test)
a_window_opened_by_a_frame_draws_its_first_frame_and_run_returns_when_the_script_quits :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "open-window", "wait 200\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	state: Two_Windows
	_, open_err := host.open_window(&h, {title = "first", size = {240, 120}}, &state, build_first)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	testing.expect_value(t, state.first_frames, 1)
	testing.expect_value(t, state.second_frames, 1)

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect(t, state.first_frames >= 1 && state.second_frames >= 1, "both windows ran frames")
}

KEYS_TITLE :: "trellis host keys test"

Keys_App :: struct {
	clicks:       int,
	frames:       int,
	seen_window:  bool,
	seen_visible: bool,
}

build_keys :: proc(cx: ^ui.Context, state: ^Keys_App) {
	if ui.button(cx, "Press").clicked {state.clicks += 1}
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
	h:      ^host.Host,
	frames: int,
}

// Frame 2 runs the platform's modal callback, as a native dialog opened from a
// build would: the OS loop calls back into the host while the frame runs.
build_reentry :: proc(cx: ^ui.Context, app: ^Reentry_App) {
	if !ui.settling(cx) {
		app.frames += 1
		if app.frames == 2 {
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
	init_err := host.init(&h, {app_name = "host test"})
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

Field_App :: struct {
	field: ui.Text_Field,
}

build_field :: proc(cx: ^ui.Context, app: ^Field_App) {
	ui.text_field(cx, &app.field, name = "Field", take_focus = true)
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
