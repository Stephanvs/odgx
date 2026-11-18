// A real host on the real platform and GPU, driven by a script: windows open
// without taking focus and close when the script quits.
package host_test

import "core:os"
import "core:testing"
import "trellis:host"
import "trellis:ui"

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
	path :: "build/host-test/open-window.script"
	_ = os.make_directory_all("build/host-test")
	if !testing.expect_value(t, os.write_entire_file(path, transmute([]u8)string("wait 200\nquit\n")), nil) {return}
	_ = os.set_env("TRELLIS_SCRIPT", path)
	defer os.unset_env("TRELLIS_SCRIPT")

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
