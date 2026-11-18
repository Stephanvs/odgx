// An animating window on a real host runs one frame per refresh of the display
// it is on.
package host_test

import "core:log"
import "core:slice"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "trellis:host"
import "trellis:ui"

PACING_TITLE :: "trellis host pacing"

// The first two frames are the window's first frame and the one for the window
// events the OS sends a new window; the animation frames follow.
PACING_FRAMES :: 64
PACING_SKIPPED :: 2

Pacing_App :: struct {
	starts: [PACING_FRAMES]i64,
	frames: int,
}

// Asks for the next frame until PACING_FRAMES have run, then closes the window.
build_pacing :: proc(cx: ^ui.Context, app: ^Pacing_App) {
	ui.label(cx, "pacing")
	if ui.settling(cx) {return}
	app.starts[app.frames] = ui.now_ns(cx)
	app.frames += 1
	if app.frames < PACING_FRAMES {
		ui.request_frame(cx)
	} else {
		post_close(win32.L(PACING_TITLE))
	}
}

// The refresh period of the display the window titled `title` is on, from the
// display's current mode; 0 when it cannot be read.
display_period_ns :: proc(title: win32.wstring) -> i64 {
	monitor := win32.MonitorFromWindow(win32.FindWindowW(nil, title), .MONITOR_DEFAULTTONEAREST)
	info := win32.MONITORINFOEXW {
		cbSize = size_of(win32.MONITORINFOEXW),
	}
	mode := win32.DEVMODEW {
		dmSize = size_of(win32.DEVMODEW),
	}
	if !win32.GetMonitorInfoW(monitor, (^win32.MONITORINFO)(&info)) {return 0}
	if !win32.EnumDisplaySettingsW(win32.LPCWSTR(&info.szDevice[0]), win32.ENUM_CURRENT_SETTINGS, &mode) || mode.dmDisplayFrequency <= 1 {return 0}
	return 1_000_000_000 / i64(mode.dmDisplayFrequency)
}

@(test)
an_animating_window_runs_one_frame_per_refresh_of_its_display :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "pacing", "wait 5000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Pacing_App
	_, open_err := host.open_window(&h, {title = PACING_TITLE, size = {240, 120}}, &app, build_pacing)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	period := display_period_ns(win32.L(PACING_TITLE))
	if !testing.expect(t, period > 0, "the display's refresh period is known") {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	if !testing.expect_value(t, app.frames, PACING_FRAMES) {return}
	intervals: [PACING_FRAMES - PACING_SKIPPED - 1]i64
	for &interval, i in intervals {
		frame := PACING_SKIPPED + 1 + i
		interval = app.starts[frame] - app.starts[frame - 1]
	}
	slice.sort(intervals[:])
	median := intervals[len(intervals) / 2]
	log.infof("refresh period %.3f ms; %d animation frames: median interval %.3f ms, shortest %.3f ms, longest %.3f ms", f64(period) / 1e6, len(intervals), f64(median) / 1e6, f64(intervals[0]) / 1e6, f64(intervals[len(intervals) - 1]) / 1e6)
	testing.expectf(t, abs(median - period) * 100 < period * 3, "the median frame interval %d ns is within 3%% of the refresh period %d ns", median, period)
}

PACED_TITLE :: "trellis host paced"
TIMER_TITLE :: "trellis host timer"

// Frame start times kept; frames past this are counted only.
PACED_CAPACITY :: 1024

Paced_App :: struct {
	starts: [PACED_CAPACITY]i64,
	frames: int,
}

// Asks for the next frame in every frame, until the script quits.
build_paced :: proc(cx: ^ui.Context, app: ^Paced_App) {
	ui.label(cx, "paced")
	if ui.settling(cx) {return}
	if app.frames < PACED_CAPACITY {app.starts[app.frames] = ui.now_ns(cx)}
	app.frames += 1
	ui.request_frame(cx)
}

// Asks for a frame 100 us after each of its frames, so the loop wakes about
// once a millisecond, several times per refresh of a 240 Hz display.
build_timer :: proc(cx: ^ui.Context, frames: ^int) {
	ui.label(cx, "timer")
	if ui.settling(cx) {return}
	frames^ += 1
	ui.request_frame_at(cx, ui.now_ns(cx) + 100_000)
}

Paced_Run :: struct {
	frames:       int, // the animating window's frames after the two every new window runs
	shortest_ns:  i64, // between two of those frames
	period_ns:    i64, // of the animating window's display
	timer_frames: int,
}

// Runs the animating window for the same 500 ms script, alone or beside the
// timer window.
paced_run :: proc(t: ^testing.T, beside_timer: bool) -> (run: Paced_Run, ok: bool) {
	if !script_env(t, "paced-beside" if beside_timer else "paced-alone", "wait 500\nquit\n") {return}
	defer script_env_clear()
	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app: Paced_App
	_, open_err := host.open_window(&h, {title = PACED_TITLE, size = {240, 120}}, &app, build_paced)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	if beside_timer {
		_, timer_err := host.open_window(&h, {title = TIMER_TITLE, size = {240, 120}}, &run.timer_frames, build_timer)
		if !testing.expectf(t, timer_err == nil, "host.open_window: %v", timer_err) {return}
	}
	run.period_ns = display_period_ns(win32.L(PACED_TITLE))
	if !testing.expect(t, run.period_ns > 0, "the display's refresh period is known") {return}
	run_err := host.run(&h)
	if !testing.expectf(t, run_err == nil, "host.run: %v", run_err) {return}
	run.frames = app.frames - PACING_SKIPPED
	run.shortest_ns = max(i64)
	for frame in PACING_SKIPPED + 1 ..< min(app.frames, PACED_CAPACITY) {
		run.shortest_ns = min(run.shortest_ns, app.starts[frame] - app.starts[frame - 1])
	}
	return run, true
}

// A wake for another window is no refresh of the animating window's display,
// so a window that wakes the loop every millisecond adds no animation frames
// and shortens no interval between them.
@(test)
an_animation_beside_a_window_whose_timer_keeps_waking_the_loop_runs_no_more_frames_than_alone :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	alone, alone_ok := paced_run(t, beside_timer = false)
	if !alone_ok {return}
	beside, beside_ok := paced_run(t, beside_timer = true)
	if !beside_ok {return}
	log.infof(
		"refresh period %.3f ms; alone: %d animation frames, shortest interval %.3f ms; beside a 100 us timer (%d timer frames): %d animation frames, shortest interval %.3f ms",
		f64(alone.period_ns) / 1e6,
		alone.frames,
		f64(alone.shortest_ns) / 1e6,
		beside.timer_frames,
		beside.frames,
		f64(beside.shortest_ns) / 1e6,
	)
	testing.expectf(t, beside.frames <= alone.frames + PACED_FRAME_TOLERANCE, "beside the timer the animation ran %d frames, alone %d", beside.frames, alone.frames)
	testing.expectf(t, beside.shortest_ns * 2 >= beside.period_ns, "the shortest interval beside the timer, %d ns, is at least half the refresh period %d ns", beside.shortest_ns, beside.period_ns)
}

PACED_FRAME_TOLERANCE :: 3
