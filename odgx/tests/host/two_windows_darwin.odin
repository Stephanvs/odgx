// Two windows on a real host on macOS. AppKit runs only on the main thread,
// and the test runner runs each test on a thread of its own, so the test runs
// this test program again with ODGX_HOST_PROBE set: there an @(init)
// procedure runs the host on the main thread, with hidden windows, and prints
// what each window did.
package host_test

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "odgx:gpu"
import "odgx:host"
import "odgx:ui"

HOST_PROBE_VARIABLE :: "ODGX_HOST_PROBE"

// Each window animates for this many frames, then closes itself.
ANIMATED_FRAMES :: 20

// With -define:ODGX_SIMULATE_DEVICE_LOSS=true the device is lost once at this
// frame of the first window. The host recovers, so both windows still run
// every frame and `run` returns no error.
LOSS_AT_FRAME :: 5

@(test)
two_windows_animate_on_their_own_and_close_on_their_own :: proc(t: ^testing.T) {
	environment, env_err := os.environ(context.temp_allocator)
	testing.expect_value(t, env_err, nil)
	env := make([dynamic]string, context.temp_allocator)
	append(&env, ..environment)
	append(&env, HOST_PROBE_VARIABLE + "=1", "ODGX_HIDDEN=1", "ODGX_TRACE=1")
	self, path_err := os.get_executable_path(context.temp_allocator)
	if !testing.expect_value(t, path_err, nil) {return}
	state, stdout, stderr, err := os.process_exec({command = {self}, env = env[:]}, context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	report := string(stdout)
	testing.expectf(t, state.exited && state.exit_code == 0, "the probe exited with %d; it printed:\n%s%s", state.exit_code, report, string(stderr))

	// One line per window: its frames, when its first and last frame ran, and
	// how many frames of the other window ran between those two.
	windows := 0
	for line in strings.split_lines_iterator(&report) {
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) != 5 || fields[0] != "window" {continue}
		windows += 1
		log.infof("%s (frames, first and last frame in ms, the other window's frames in between)", line)
		frames, _ := strconv.parse_int(fields[1])
		first_ms, _ := strconv.parse_f64(fields[2])
		last_ms, _ := strconv.parse_f64(fields[3])
		interleaved, _ := strconv.parse_int(fields[4])
		testing.expectf(t, frames >= ANIMATED_FRAMES, "%s: fewer than %d frames", line, ANIMATED_FRAMES)
		testing.expectf(t, last_ms - first_ms < 5000, "%s: the animation took 5 s or more", line)
		// The other window animates at the same time, so its frames run between these.
		testing.expectf(t, interleaved >= ANIMATED_FRAMES / 2, "%s: the other window ran %d frames during this one's animation", line, interleaved)
	}
	testing.expectf(t, windows == 2, "the probe reported %d windows; it printed:\n%s%s", windows, string(stdout), string(stderr))
	// After a recovery the host draws every window on the new device.
	when gpu.SIMULATE_DEVICE_LOSS {
		redrawn := strings.count(string(stderr), "why=Device")
		log.infof("frames drawn for a new device: %d", redrawn)
		testing.expectf(t, redrawn >= 2, "%d frames ran for a new device; the trace:\n%s", redrawn, string(stderr))
	}
}

Animating :: struct {
	h:      ^host.Host,
	frames: [2]int,
	// When each window's first and last animated frame ran, and the other
	// window's frame count at those two moments.
	first_ns, last_ns:       [2]i64,
	other_first, other_last: [2]int,
	opened: bool,
}

@(init, private = "file")
host_probe_on_the_main_thread :: proc "contextless" () {
	context = runtime.default_context()
	if value, found := os.lookup_env(HOST_PROBE_VARIABLE, context.temp_allocator); !found || value == "" {return}
	h: host.Host
	if err := host.init(&h, {app_name = "host test"}); err != nil {
		fmt.println("host.init:", err)
		os.exit(1)
	}
	app := Animating{h = &h}
	if _, err := host.open_window(&h, {title = "odgx host first", size = {240, 120}}, &app, animate_first); err != nil {
		fmt.println("host.open_window:", err)
		os.exit(1)
	}
	if err := host.run(&h); err != nil {
		fmt.println("host.run:", err)
		os.exit(1)
	}
	host.destroy(&h)
	for window in 0 ..< 2 {
		fmt.printfln("window %d %.1f %.1f %d", app.frames[window], f64(app.first_ns[window]) / 1e6, f64(app.last_ns[window]) / 1e6, app.other_last[window] - app.other_first[window])
	}
	os.exit(0)
}

@(private = "file")
animate_first :: proc(cx: ^ui.Context, app: ^Animating) {
	if !app.opened {
		app.opened = true
		ui.open_window(cx, {title = "odgx host second", size = {200, 100}}, app, animate_second)
	}
	animate(cx, app, 0)
}

@(private = "file")
animate_second :: proc(cx: ^ui.Context, app: ^Animating) {
	animate(cx, app, 1)
}

// Asks for the next frame until the window has run ANIMATED_FRAMES, then closes it.
@(private = "file")
animate :: proc(cx: ^ui.Context, app: ^Animating, window: int) {
	ui.label(cx, "animating")
	if ui.settling(cx) {return}
	app.frames[window] += 1
	when gpu.SIMULATE_DEVICE_LOSS {
		if window == 0 && app.frames[window] == LOSS_AT_FRAME {gpu.simulate_device_loss(1)}
	}
	other := 1 - window
	if app.frames[window] == 1 {
		app.first_ns[window] = cx.input.time_ns
		app.other_first[window] = app.frames[other]
	}
	if app.frames[window] < ANIMATED_FRAMES {
		ui.request_frame(cx)
		return
	}
	if app.frames[window] == ANIMATED_FRAMES {
		app.last_ns[window] = cx.input.time_ns
		app.other_last[window] = app.frames[other]
		append(&cx.actions_out, ui.Close_Window{})
	}
}
