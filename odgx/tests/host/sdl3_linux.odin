package host_test

// The host on the SDL3 platform and the OpenGL backend, with hidden windows
// under the display server tools/linux/headless.sh starts.

import "core:fmt"
import "core:image/png"
import "core:log"
import "core:os"
import "core:sync"
import "core:testing"
import "core:time"
import "odgx:gpu"
import "odgx:host"
import "odgx:ui"

@(private = "file")
one_host_at_a_time: sync.Mutex

@(private = "file")
TEST_DIR :: "build/host-test"

@(private = "file")
script_env :: proc(t: ^testing.T, name, script: string) -> bool {
	dir_err := os.make_directory_all(TEST_DIR)
	if !testing.expectf(t, dir_err == nil || dir_err == os.General_Error.Exist, "cannot create %s: %v", TEST_DIR, dir_err) {return false}
	path := fmt.tprintf("%s/%s.script", TEST_DIR, name)
	if !testing.expect_value(t, os.write_entire_file(path, transmute([]u8)script), nil) {return false}
	_ = os.set_env("ODGX_SCRIPT", path)
	_ = os.set_env("ODGX_HIDDEN", "1")
	_ = os.set_env("ODGX_CAPTURE", TEST_DIR)
	return true
}

@(private = "file")
script_env_clear :: proc() {
	os.unset_env("ODGX_SCRIPT")
	os.unset_env("ODGX_HIDDEN")
	os.unset_env("ODGX_CAPTURE")
}

// Each window asks for frames until it has run `goal` of them, and notes when
// it ran its second and its last.
@(private = "file")
Animation :: struct {
	goal:     int,
	frames:   int,
	second:   time.Tick,
	last:     time.Tick,
}

@(private = "file")
Two_Windows :: struct {
	windows: [2]Animation,
	opened:  bool,
}

@(private = "file")
animate :: proc(cx: ^ui.Context, a: ^Animation) {
	ui.label(cx, "animating")
	if ui.settling(cx) {return}
	a.frames += 1
	if a.frames == 2 {a.second = time.tick_now()}
	if a.frames == a.goal {a.last = time.tick_now()}
	if a.frames < a.goal {ui.request_frame(cx)}
}

@(private = "file")
build_first :: proc(cx: ^ui.Context, app: ^Two_Windows) {
	animate(cx, &app.windows[0])
	if !app.opened {
		app.opened = true
		ui.open_window(cx, {title = "odgx host second", size = {200, 100}}, app, build_second)
	}
}

@(private = "file")
build_second :: proc(cx: ^ui.Context, app: ^Two_Windows) {
	animate(cx, &app.windows[1])
}

// Both windows animate at once, each to its own end: the second stops after
// its 12 frames while the first goes on to 40. Each is paced by its own
// refresh signal, so its frames take at least most of a display period each
// and do not spin.
@(test)
two_windows_animate_each_to_its_own_end :: proc(t: ^testing.T) {
	sync.mutex_lock(&one_host_at_a_time)
	defer sync.mutex_unlock(&one_host_at_a_time)
	if !script_env(t, "two-windows", "wait 3000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Two_Windows{windows = {{goal = 40}, {goal = 12}}}
	_, open_err := host.open_window(&h, {title = "odgx host first", size = {240, 120}}, &app, build_first)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)

	// The window events of a new window run a frame or two of their own.
	for a, i in app.windows {
		testing.expectf(t, a.frames >= a.goal && a.frames <= a.goal + 2, "window %d ran %d frames, its animation %d", i + 1, a.frames, a.goal)
	}
	first, second := app.windows[0], app.windows[1]
	first_ms := time.duration_milliseconds(time.tick_diff(first.second, first.last))
	second_ms := time.duration_milliseconds(time.tick_diff(second.second, second.last))
	log.infof("38 paced frames of the first window took %.1f ms, 10 of the second %.1f ms", first_ms, second_ms)
	// 240 Hz is the fastest display this allows.
	testing.expectf(t, first_ms >= 38 * 1000.0 / 240, "the first window's frames came faster than any display: %.1f ms", first_ms)
	testing.expect(t, time.tick_diff(second.last, first.last) > 0, "the first window animated on after the second had stopped")
	testing.expect(t, time.tick_diff(first.second, second.last) > 0, "the second window animated while the first did")
}

@(private = "file")
Loss_App :: struct {
	frames: int,
	lost:   bool,
}

// The pointer's move runs the third frame, whose GPU calls find the device lost.
@(private = "file")
build_loss :: proc(cx: ^ui.Context, app: ^Loss_App) {
	ui.label(cx, "Recovered")
	if ui.settling(cx) {return}
	app.frames += 1
	if app.frames == 3 {
		app.lost = true
		when gpu.SIMULATE_DEVICE_LOSS {gpu.simulate_device_loss(1)}
	}
}

// A lost device is recreated in the platform's context, and the window's next
// frame matches the one it showed before the loss.
@(test)
a_lost_device_recovers_and_draws_the_same_frame :: proc(t: ^testing.T) {
	if !gpu.SIMULATE_DEVICE_LOSS {
		log.info("skipped: needs -define:ODGX_SIMULATE_DEVICE_LOSS=true")
		return
	}
	sync.mutex_lock(&one_host_at_a_time)
	defer sync.mutex_unlock(&one_host_at_a_time)
	if !script_env(t, "loss", "wait 200\ncapture loss-before.png\nmove 5 5\nwait 500\ncapture loss-after.png\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Loss_App
	_, open_err := host.open_window(&h, {title = "odgx host loss", size = {240, 120}}, &app, build_loss)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect(t, app.lost, "the third frame lost the device")
	testing.expect(t, h.device != nil, "the host has a device again")

	before, before_err := png.load_from_file(TEST_DIR + "/loss-before.png")
	after, after_err := png.load_from_file(TEST_DIR + "/loss-after.png")
	defer png.destroy(before)
	defer png.destroy(after)
	if !testing.expect_value(t, before_err, nil) || !testing.expect_value(t, after_err, nil) {return}
	testing.expect_value(t, [2]int{after.width, after.height}, [2]int{before.width, before.height})
	testing.expect(t, string(after.pixels[:]) == string(before.pixels[:]), "the frame after the recovery matches the one before")
}
