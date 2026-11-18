// Two windows on a real host. A frame opens the second with ui.open_window,
// each window runs its own frames, a waker reaches only the window it was made
// for, and closing one window leaves the other running.
//
// A window the OS has just created runs a second frame for the window events
// it sends, so a window that is left alone runs two frames.
package host_test

import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"
import "trellis:host"
import "trellis:ui"

FIRST_TITLE :: "trellis host first"
SECOND_TITLE :: "trellis host second"
THIRD_TITLE :: "trellis host third"

// The first window opens the second in its first frame, and with `reopen` a
// third once the second has closed. Each window counts its frames and makes
// its own waker in its first frame.
Windows_App :: struct {
	h:              ^host.Host,
	frames:         [3]int, // per window, settling passes not counted; atomic: a probe thread reads them
	wakers:         [3]ui.Waker,
	opened:         [3]bool,
	hovered:        bool, // the first window's button was under the pointer in some frame
	reopen:         bool,
	close_first_at: int, // the first window asks the OS to close it in this frame; 0 = never
}

count_frame :: proc(cx: ^ui.Context, app: ^Windows_App, window: int) {
	if ui.settling(cx) {return}
	frame := sync.atomic_add(&app.frames[window], 1) + 1
	if frame == 1 {app.wakers[window] = host.waker(app.h, host.window_of(app.h, cx))}
}

build_first :: proc(cx: ^ui.Context, app: ^Windows_App) {
	count_frame(cx, app, 0)
	if !app.opened[1] {
		app.opened[1] = true
		ui.open_window(cx, {title = SECOND_TITLE, size = {200, 100}}, app, build_second)
	}
	if app.reopen && !app.opened[2] && app.frames[1] > 0 {
		if found, _ := window_titled(win32.L(SECOND_TITLE)); !found {
			app.opened[2] = true
			ui.open_window(cx, {title = THIRD_TITLE, size = {200, 100}}, app, build_third)
		}
	}
	if !ui.settling(cx) && app.frames[0] == app.close_first_at {post_close(win32.L(FIRST_TITLE))}
	if ui.button(cx, "Hover").hovered {app.hovered = true}
}

build_second :: proc(cx: ^ui.Context, app: ^Windows_App) {
	count_frame(cx, app, 1)
	ui.label(cx, "second")
}

build_third :: proc(cx: ^ui.Context, app: ^Windows_App) {
	count_frame(cx, app, 2)
	ui.label(cx, "third")
}

// A thread that sleeps, reads every window's frame count, and then rings one
// window's waker, once per step.
Probe_Step :: struct {
	sleep_ms: int,
	ring:     int, // the window whose waker rings after the counts are read; -1 = none
}

Probe :: struct {
	app:   ^Windows_App,
	steps: []Probe_Step,
	seen:  [4][3]int, // the frame counts each step read
}

run_probe :: proc(p: ^Probe) {
	for step, i in p.steps {
		time.sleep(time.Duration(step.sleep_ms) * time.Millisecond)
		for &count, window in p.seen[i] {count = sync.atomic_load(&p.app.frames[window])}
		if step.ring >= 0 {ui.wake(p.app.wakers[step.ring])}
	}
}

// Opens the first window, which opens the second, runs the host with the
// probe on its own thread, and returns what the probe saw.
run_windows :: proc(t: ^testing.T, h: ^host.Host, app: ^Windows_App, steps: []Probe_Step, close_second := false) -> (probe: Probe, ok: bool) {
	app.h = h
	_, open_err := host.open_window(h, {title = FIRST_TITLE, size = {240, 120}}, app, build_first)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	testing.expect_value(t, app.frames, [3]int{1, 1, 0})
	if close_second && !testing.expect(t, post_close(win32.L(SECOND_TITLE)), "WM_CLOSE posted to the second window") {return}

	probe = {
		app   = app,
		steps = steps,
	}
	worker := thread.create_and_start_with_poly_data(&probe, run_probe)
	run_err := host.run(h)
	thread.join(worker)
	thread.destroy(worker)
	return probe, testing.expectf(t, run_err == nil, "host.run: %v", run_err)
}

// The pointer moves onto the first window's button at 100 ms, and its hover
// fade runs frames of the first window only, for about 450 ms. By 1000 ms the
// fade has ended, and neither window runs a frame from then on.
@(test)
a_window_opened_by_a_frame_runs_its_own_frames_and_its_own_fade :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "fade", "wait 100\nmove 20 12\nwait 1400\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Windows_App
	probe, ok := run_windows(t, &h, &app, {{1000, -1}, {300, -1}})
	if !ok {return}

	testing.expect(t, app.hovered, "the move reached the first window's button")
	// How many frames a fade takes depends on the clock, so only its start is
	// counted: without it the first window would stop at 3 frames.
	testing.expectf(t, probe.seen[0][0] > 3, "the first window ran its fade: %d frames, 3 without a fade", probe.seen[0][0])
	testing.expect_value(t, probe.seen[0][1], 2)
	testing.expect_value(t, probe.seen[1], probe.seen[0])
}

// The second window's waker rings at 250 ms and the first's at 450 ms. Each
// ring runs one frame of its own window and none of the other.
@(test)
a_ring_from_another_thread_runs_a_frame_of_its_window_only :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "rings", "wait 900\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Windows_App
	probe, ok := run_windows(t, &h, &app, {{250, 1}, {200, 0}, {200, -1}})
	if !ok {return}

	testing.expect_value(t, probe.seen[0], [3]int{2, 2, 0})
	testing.expect_value(t, probe.seen[1], [3]int{2, 3, 0})
	testing.expect_value(t, probe.seen[2], [3]int{3, 3, 0})
}

// The second window closes, and the first opens a third, which takes the
// second's slot. A ring of the second window's waker cannot be told apart from
// one of the third's: it runs one frame of the third, and none of the first.
@(test)
a_ring_after_its_window_closed_and_the_slot_was_reused_runs_a_frame_of_the_newer_window :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "reused-slot", "wait 600\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Windows_App {
		reopen = true,
	}
	probe, ok := run_windows(t, &h, &app, {{250, 1}, {200, -1}}, close_second = true)
	if !ok {return}

	testing.expect_value(t, probe.seen[0], [3]int{2, 1, 2})
	testing.expect_value(t, probe.seen[1], [3]int{2, 1, 3})
}

// The second window closes before the loop starts. The first keeps running: it
// runs a frame for the scripted move, and in that frame it asks to close too.
// `run` returns then, long before the script's last wait ends.
@(test)
closing_one_window_leaves_the_other_running_and_run_returns_after_the_last :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "close-both", "wait 100\nmove 200 100\nwait 3000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Windows_App {
		close_first_at = 3,
	}
	start := time.tick_now()
	_, ok := run_windows(t, &h, &app, {}, close_second = true)
	if !ok {return}
	elapsed := time.tick_since(start)

	testing.expect_value(t, app.frames, [3]int{3, 1, 0})
	first, _ := window_titled(win32.L(FIRST_TITLE))
	second, _ := window_titled(win32.L(SECOND_TITLE))
	testing.expect(t, !first && !second, "both windows closed before run returned")
	testing.expectf(t, elapsed < 2 * time.Second, "run returned after %v, at the last close and not at the script's quit", elapsed)
}
