// AppKit creates windows on the main thread only, and core:testing runs every
// test on a thread of its own. So the test runs this test program again with
// ODGX_PLATFORM_PROBE set: there an @(init) procedure, which runs on the main
// thread before the test runner starts, drives a hidden window, prints one
// line per check that failed, and exits. The test reads those lines.
package platform_test

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "odgx:gpu"
import "odgx:platform"
import "odgx:ui"

PROBE_VARIABLE :: "ODGX_PLATFORM_PROBE"

// The scale the probe's window reports: not 1, and not the display's.
PROBE_SCALE :: "1.25"

@(test)
a_hidden_appkit_window_opens_wakes_and_changes_state_without_showing :: proc(t: ^testing.T) {
	environment, env_err := os.environ(context.allocator)
	testing.expect_value(t, env_err, nil)
	env := make([dynamic]string)
	append(&env, ..environment)
	append(&env, PROBE_VARIABLE + "=1", "ODGX_SCALE=" + PROBE_SCALE)
	self, path_err := os.get_executable_path(context.allocator)
	if !testing.expect_value(t, path_err, nil) {return}
	state, stdout, stderr, err := os.process_exec({command = {self}, env = env[:]}, context.allocator)
	if !testing.expect_value(t, err, nil) {return}
	report := string(stdout)
	testing.expectf(t, state.exited && state.exit_code == 0, "the probe exited with %d; it printed:\n%s%s", state.exit_code, report, string(stderr))
	testing.expectf(t, strings.has_suffix(report, "probe done\n"), "the probe did not finish; it printed:\n%s%s", report, string(stderr))
	for line in strings.split_lines_iterator(&report) {
		testing.expectf(t, !strings.has_prefix(line, "FAIL"), "%s", line)
	}
}

@(init, private = "file")
probe_on_the_main_thread :: proc "contextless" () {
	context = runtime.default_context()
	if value, found := os.lookup_env(PROBE_VARIABLE, context.temp_allocator); !found || value == "" {return}
	probe()
	fmt.println("probe done")
	os.exit(0)
}

@(private = "file")
check :: proc(ok: bool, format: string, args: ..any) {
	if ok {return}
	fmt.print("FAIL ")
	fmt.printfln(format, ..args)
}

@(private = "file")
probe :: proc() {
	p: platform.Platform
	if err := platform.init(&p, {app_name = "platform_test", hidden = true}); err != .None {
		check(false, "platform.init: %v", err)
		return
	}
	defer platform.destroy(&p)
	size := ui.Logical{256, 64}
	w, open_err := platform.window_open(&p, {title = "platform_test", size = size, chrome = .Custom})
	if open_err != .None {
		check(false, "platform.window_open: %v", open_err)
		return
	}
	out: [dynamic]platform.Event_Out
	defer delete(out)

	info := platform.window_info(&p, w)
	check(info.size == size, "a new window's client size is %v, want %v", info.size, size)
	check(info.scale == 1.25, "the window's scale is %v, want ODGX_SCALE's 1.25", info.scale)
	check(!info.visible && !info.occluded, "a hidden window is visible %v and occluded %v, want neither", info.visible, info.occluded)
	target, is_layer := platform.surface_target(&p, w).(gpu.Metal_Layer_Target)
	check(is_layer && target.layer != nil, "the surface target is %v, want a CAMetalLayer", platform.surface_target(&p, w))

	// Shown, a hidden window stays hidden and nothing takes the focus.
	platform.window_show(&p, w, activate = true)
	platform.pump(&p, 0, nil, &out)
	info = platform.window_info(&p, w)
	check(!info.visible && !info.active, "after window_show a hidden window is visible %v and active %v", info.visible, info.active)

	// A timeout with nothing to do ends the wait after about that long.
	start := time.tick_now()
	clear(&out)
	platform.pump(&p, 100, nil, &out)
	waited := time.duration_milliseconds(time.tick_since(start))
	check(waited >= 95 && waited < 1000, "a pump with a 100 ms timeout waited %.1f ms", waited)

	// A wake from another thread ends the wait. Any AppKit event also ends it,
	// so the pumps go on until the wake has rung, each with a long timeout.
	Wake :: struct {
		p:    ^platform.Platform,
		rung: bool,
	}
	wake := Wake{p = &p}
	waker := thread.create_and_start_with_poly_data(&wake, proc(wake: ^Wake) {
		time.sleep(50 * time.Millisecond)
		sync.atomic_store(&wake.rung, true)
		platform.wake(wake.p)
	})
	start = time.tick_now()
	for !sync.atomic_load(&wake.rung) && time.tick_since(start) < 5 * time.Second {platform.pump(&p, 2000, nil, &out)}
	waited = time.duration_milliseconds(time.tick_since(start))
	thread.join(waker)
	thread.destroy(waker)
	check(waited >= 45 && waited < 1000, "a wake 50 ms in ended the wait after %.1f ms", waited)

	// Maximize and restore change the state and the size, and show nothing.
	platform.window_act(&p, w, ui.Toggle_Maximize{})
	platform.pump(&p, 0, nil, &out)
	info = platform.window_info(&p, w)
	check(info.maximized && info.size.x > size.x && info.size.y > size.y && !info.visible, "maximized: %v", info)
	platform.window_act(&p, w, ui.Toggle_Maximize{})
	platform.pump(&p, 0, nil, &out)
	info = platform.window_info(&p, w)
	check(!info.maximized && info.size == size && !info.visible, "restored: %v", info)

	// A minimized hidden window is occluded, and cannot be restored unseen.
	platform.window_act(&p, w, ui.Minimize_Window{})
	platform.window_act(&p, w, ui.Toggle_Maximize{})
	info = platform.window_info(&p, w)
	check(info.occluded && !info.maximized && !info.visible, "minimized: %v", info)

	// Closing is the host's decision: the request arrives as an event.
	clear(&out)
	platform.window_act(&p, w, ui.Close_Window{})
	platform.pump(&p, 0, nil, &out)
	close_requested := false
	for e in out {
		if event, ok := e.event.(ui.Window_Event); ok && e.window == w && event.kind == .Close_Requested {close_requested = true}
	}
	check(close_requested, "Close_Window gave the events %v, want a Close_Requested", out[:])
	platform.window_close(&p, w)
}
