// The software-first start on a real host: the first frame comes from the
// software device, and the windows move to the hardware device once it is
// there. Windows open hidden (TRELLIS_HIDDEN) and close when the script quits.
package host_test

import "core:log"
import "core:slice"
import "core:sync"
import "core:testing"
import "trellis:gpu"
import "trellis:host"
import "trellis:ui"

// Whether this machine has a hardware device: without one, a host stays on
// the software device and nothing moves.
hardware_present :: proc() -> bool {
	d, err := gpu.device_create({adapter = .Hardware})
	if err != .None {return false}
	defer gpu.device_destroy(d)
	return d.adapter == .Hardware
}

MAX_COUNTED :: 16

Move_Window :: struct {
	frames:   int, // settling passes not counted
	adapters: [MAX_COUNTED]gpu.Adapter, // the device each of the first frames drew with
	last:     gpu.Adapter, // the device the last frame drew with
}

Move_App :: struct {
	h:          ^host.Host,
	windows:    [3]Move_Window,
	open_later: bool, // the first window opens the third once every window has moved
	opened:     bool,
}

count_move_frame :: proc(cx: ^ui.Context, app: ^Move_App, window: int) {
	ui.label(cx, "move")
	if ui.settling(cx) {return}
	w := &app.windows[window]
	if w.frames < MAX_COUNTED {w.adapters[w.frames] = app.h.device.adapter}
	w.last = app.h.device.adapter
	w.frames += 1
}

build_move_first :: proc(cx: ^ui.Context, app: ^Move_App) {
	count_move_frame(cx, app, 0)
	if ui.settling(cx) || !app.open_later || app.opened {return}
	if app.h.device.adapter != .Hardware || app.h.retired != nil {
		ui.request_frame(cx)
		return
	}
	app.opened = true
	ui.open_window(cx, {title = "trellis host move later", size = {200, 100}}, app, build_move_third)
}

build_move_second :: proc(cx: ^ui.Context, app: ^Move_App) {count_move_frame(cx, app, 1)}
build_move_third :: proc(cx: ^ui.Context, app: ^Move_App) {count_move_frame(cx, app, 2)}

// A window that opened on the software device moved: its first frame came from
// the software device, a later one from the hardware device, and none went
// back. With `idle`, it got no frame after the move: its one frame on the
// hardware device is its last. How many frames it ran on the software device
// depends on whether the move came before or after its first window events.
expect_moved :: proc(t: ^testing.T, w: Move_Window, idle: bool, loc := #caller_location) {
	all := w.adapters
	frames := all[:min(w.frames, MAX_COUNTED)]
	software := 0
	for software < len(frames) && frames[software] == .Software {software += 1}
	testing.expectf(t, software >= 1, "the first frame did not come from the software device: %v", frames, loc = loc)
	testing.expectf(t, w.last == .Hardware, "no frame came from the hardware device: %v", frames, loc = loc)
	testing.expectf(t, !slice.contains(frames[software:], gpu.Adapter.Software), "a frame went back to the software device: %v", frames, loc = loc)
	if idle {testing.expectf(t, w.frames - software == 1, "the idle window ran %d frames after the move: %v", w.frames - software - 1, frames, loc = loc)}
}

// One idle window over 1500 ms. Its first frame draws on the software device.
// The hardware device is there about 200 ms in, and the window runs one frame
// on it for the move, which may also be the frame for its first window events.
// After the move it runs none, and the software device is gone.
@(test)
the_first_frame_comes_from_the_software_device_and_an_idle_window_moves_in_one_frame :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !hardware_present() {
		log.info("skipped: no hardware device on this machine")
		return
	}
	if !script_env(t, "move-idle", "wait 1500\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Move_App {
		h = &h,
	}
	_, open_err := host.open_window(&h, {title = "trellis host move idle", size = {240, 120}}, &app, build_move_first)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	testing.expect_value(t, app.windows[0].adapters[0], gpu.Adapter.Software)

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	expect_moved(t, app.windows[0], idle = true)
	testing.expect_value(t, h.device.adapter, gpu.Adapter.Hardware)
	testing.expect(t, h.retired == nil && h.upgrade == nil, "the software device is gone once the window has moved")
}

// Two windows open before the hardware device is there: both draw on the
// software device first, and both move, the idle one in one frame. Once they
// have, the first opens a third, whose very first frame draws on the hardware
// device.
@(test)
windows_opened_before_the_move_move_with_it_and_a_later_one_starts_on_the_hardware_device :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !hardware_present() {
		log.info("skipped: no hardware device on this machine")
		return
	}
	if !script_env(t, "move-later", "wait 1500\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Move_App {
		h          = &h,
		open_later = true,
	}
	_, first_err := host.open_window(&h, {title = "trellis host move first", size = {240, 120}}, &app, build_move_first)
	if !testing.expectf(t, first_err == nil, "host.open_window: %v", first_err) {return}
	_, second_err := host.open_window(&h, {title = "trellis host move second", size = {240, 120}}, &app, build_move_second)
	if !testing.expectf(t, second_err == nil, "host.open_window: %v", second_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	third := app.windows[2]
	expect_moved(t, app.windows[0], idle = false)
	expect_moved(t, app.windows[1], idle = true)
	testing.expect(t, app.opened, "the first window opened the third once every window had moved")
	testing.expect_value(t, third.frames, 2)
	testing.expect_value(t, [2]gpu.Adapter{third.adapters[0], third.adapters[1]}, [2]gpu.Adapter{.Hardware, .Hardware})
	testing.expect(t, h.retired == nil, "the software device is gone")
}

// adapter = .Software draws on the software device and never moves: an idle
// window runs its first two frames and no more. wait_for_hardware = true draws
// the first frame on the hardware device, as before the software-first start,
// and nothing moves either.
@(test)
a_program_can_stay_on_the_software_device_or_wait_for_the_hardware_one :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	hardware := hardware_present()
	if !script_env(t, "move-choice", "wait 600\nquit\n") {return}
	defer script_env_clear()

	Choice :: struct {
		desc: host.Desc,
		want: gpu.Adapter,
	}
	choices := [2]Choice {
		{{app_name = "host test", adapter = .Software}, .Software},
		{{app_name = "host test", wait_for_hardware = true}, .Hardware if hardware else .Software},
	}
	for choice in choices {
		h: host.Host
		init_err := host.init(&h, choice.desc)
		if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
		defer host.destroy(&h)
		app := Move_App {
			h = &h,
		}
		_, open_err := host.open_window(&h, {title = "trellis host move choice", size = {240, 120}}, &app, build_move_first)
		if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
		testing.expect(t, h.upgrade == nil, "no other device is being created")
		run_err := host.run(&h)
		testing.expectf(t, run_err == nil, "host.run: %v", run_err)
		w := app.windows[0]
		testing.expectf(t, w.frames == 2, "%v: the idle window ran %d frames, not its first two", choice.desc, w.frames)
		testing.expect_value(t, [2]gpu.Adapter{w.adapters[0], w.adapters[1]}, [2]gpu.Adapter{choice.want, choice.want})
	}
}
