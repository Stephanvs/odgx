// Two windows on a real host. A frame opens the second with ui.open_window,
// each window runs its own frames, a waker reaches only the window it was made
// for, and closing one window leaves the other running.
//
// A window the OS has just created runs a second frame for the window events
// it sends, so a window that is left alone runs two frames.
package host_test

import "core:log"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"
import "odgx:host"
import "odgx:ui"

FIRST_TITLE :: "odgx host first"
SECOND_TITLE :: "odgx host second"
THIRD_TITLE :: "odgx host third"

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
	period_ns:      i64, // the refresh period of the first window's display, read in its first frame
}

count_frame :: proc(cx: ^ui.Context, app: ^Windows_App, window: int) {
	if ui.settling(cx) {return}
	frame := sync.atomic_add(&app.frames[window], 1) + 1
	if frame == 1 {app.wakers[window] = host.waker(app.h, host.window_of(app.h, cx))}
}

build_first :: proc(cx: ^ui.Context, app: ^Windows_App) {
	count_frame(cx, app, 0)
	if app.period_ns == 0 {app.period_ns = display_period_ns(win32.L(FIRST_TITLE))}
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
	signal: ui.Signal
	if ui.button(cx, "Hover", &signal, style = {w = ui.px(60), h = ui.px(22), hover = {bg = ui.Color{54, 60, 70, 255}}}) {ui.label(cx, "Hover")}
	if signal.hovered {app.hovered = true}
}

build_second :: proc(cx: ^ui.Context, app: ^Windows_App) {
	count_frame(cx, app, 1)
	ui.label(cx, "second")
}

build_third :: proc(cx: ^ui.Context, app: ^Windows_App) {
	count_frame(cx, app, 2)
	ui.label(cx, "third")
}

// A thread that waits for a state of the windows' frame counts, then rings one
// window's waker, once per step, and at the end asks every window to close, so
// `run` returns. It polls the counts, so nothing it sees depends on how long a
// sleep takes.
Probe_Step :: struct {
	until: [3]int, // waits until each window has run at least this many frames
	ring:  int, // the window whose waker rings once they have; -1 = none
}

Probe :: struct {
	app:     ^Windows_App,
	steps:   []Probe_Step,
	seen:    [4][3]int, // the frame counts when each step's state was reached
	reached: int, // the steps whose state came within PROBE_TIMEOUT
}

PROBE_TIMEOUT :: 5 * time.Second

run_probe :: proc(p: ^Probe) {
	start := time.tick_now()
	steps: for step, i in p.steps {
		for {
			for &count, window in p.seen[i] {count = sync.atomic_load(&p.app.frames[window])}
			if p.seen[i][0] >= step.until[0] && p.seen[i][1] >= step.until[1] && p.seen[i][2] >= step.until[2] {break}
			if time.tick_since(start) > PROBE_TIMEOUT {break steps}
			time.sleep(time.Millisecond)
		}
		p.reached += 1
		if step.ring >= 0 {ui.wake(p.app.wakers[step.ring])}
	}
	for title in ([3]win32.wstring{win32.L(FIRST_TITLE), win32.L(SECOND_TITLE), win32.L(THIRD_TITLE)}) {post_close(title)}
}

// Opens the first window, which opens the second, runs the host with the
// probe on its own thread when there are steps, and returns what the probe saw.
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
	worker: ^thread.Thread
	if len(steps) > 0 {worker = thread.create_and_start_with_poly_data(&probe, run_probe)}
	run_err := host.run(h)
	if worker != nil {
		thread.join(worker)
		thread.destroy(worker)
	}
	testing.expectf(t, probe.reached == len(steps), "the probe reached %d of its %d states within %v: %v", probe.reached, len(steps), PROBE_TIMEOUT, probe.seen)
	return probe, testing.expectf(t, run_err == nil, "host.run: %v", run_err)
}

// The pointer moves onto the first window's button at 100 ms, and its hover
// fade runs frames of the first window only. The fade ends: over the script's
// 1500 ms the first window runs its first two frames, one for the move, and at
// most one per refresh for FADE_LIMIT_NS, where a fade that never ended would
// run one per refresh to the end. Where the display sends no refresh, at most
// one per host.REFRESH_TIMEOUT_NS. The second window runs its first two frames
// and no more.
@(test)
a_window_opened_by_a_frame_runs_its_own_frames_and_its_own_fade :: proc(t: ^testing.T) {
	// The frames counted here are this test's own; the move to the hardware device would add one.
	expect_own_fade(t, {app_name = "host test", wait_for_hardware = true}, move_frames = 0)
}

// The same on the default path, where each window may run one more frame for
// its move to the hardware device.
@(test)
a_window_opened_by_a_frame_runs_its_own_fade_on_the_default_path :: proc(t: ^testing.T) {
	expect_own_fade(t, {app_name = "host test"}, move_frames = 1)
}

expect_own_fade :: proc(t: ^testing.T, desc: host.Desc, move_frames: int) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	refreshes := display_refreshes()
	if !script_env(t, "fade", "wait 100\nmove 20 12\nwait 1400\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	theme := ui.Theme{metrics = {hover_fade_ms = 60}}
	options := desc
	options.theme = &theme
	init_err := host.init(&h, options)
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Windows_App
	_, ok := run_windows(t, &h, &app, nil)
	if !ok || !testing.expect(t, app.period_ns > 0, "the display's refresh period is known") {return}

	testing.expect(t, app.hovered, "the move reached the first window's button")
	most := 4 + move_frames + int(FADE_LIMIT_NS / paced_interval_ns(refreshes, app.period_ns))
	log.infof("%s; the first window ran %d frames, at most %d allowed; the second %d; the last frame drew on the %v device", state_name(refreshes), app.frames[0], most, app.frames[1], h.device.adapter)
	testing.expectf(t, app.frames[0] > 3 && app.frames[0] <= most, "the first window ran %d frames: more than 3 with a fade, and at most %d with one that ends", app.frames[0], most)
	testing.expectf(t, app.frames[1] >= 2 && app.frames[1] <= 2 + move_frames, "the second window ran %d frames: its first two, and at most %d for the move", app.frames[1], move_frames)
}

// The hover fade ends well within this. Its frames are counted from the move.
FADE_LIMIT_NS :: 1_000_000_000

// Once both windows have run their first two frames, the second window's waker
// rings, and once the second has run a frame for it, the first's rings. Rings
// can merge with other frames of their window, so each ring waits for a state
// in which nothing else is due; then it runs exactly one frame of its own
// window and none of the other, whatever the timing.
@(test)
a_ring_from_another_thread_runs_a_frame_of_its_window_only :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "rings", "wait 10000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test", wait_for_hardware = true})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Windows_App
	probe, ok := run_windows(t, &h, &app, {{{2, 2, 0}, 1}, {{2, 3, 0}, 0}, {{3, 3, 0}, -1}})
	if !ok {return}

	testing.expect_value(t, probe.seen[1], [3]int{2, 3, 0})
	testing.expect_value(t, app.frames, [3]int{3, 3, 0})
}

// The second window closes, and the first opens a third, which takes the
// second's slot. Once the third has run its first two frames, the second
// window's waker rings. That ring cannot be told apart from one of the
// third's: it runs one frame of the third, and none of the first.
@(test)
a_ring_after_its_window_closed_and_the_slot_was_reused_runs_a_frame_of_the_newer_window :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "reused-slot", "wait 10000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test", wait_for_hardware = true})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Windows_App {
		reopen = true,
	}
	probe, ok := run_windows(t, &h, &app, {{{2, 1, 2}, 1}, {{2, 1, 3}, -1}}, close_second = true)
	if !ok {return}

	testing.expect_value(t, probe.seen[1], [3]int{2, 1, 3})
	testing.expect_value(t, app.frames, [3]int{2, 1, 3})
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
