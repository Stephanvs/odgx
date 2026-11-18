// An animating window on a real host runs one frame per refresh of the display
// it is on. A display whose monitor sleeps sends no refresh, and the window
// then runs one frame per host.REFRESH_TIMEOUT_NS. Each test asks the platform
// which state its display is in, logs it, and checks the rule of that state.
package host_test

import "base:runtime"
import "core:log"
import "core:slice"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "trellis:gpu"
import "trellis:host"
import "trellis:platform"
import "trellis:ui"

// Whether the display refreshes for the host, as the platform knows it: whether
// one of three refreshes asked for a hidden window there is answered within
// host.REFRESH_TIMEOUT_NS. Without `area`, the window stays where Windows
// opens it, as a host window does. Opens and closes a platform of its own, so
// it runs before host.init.
display_refreshes :: proc(area: win32.RECT = {}) -> (refreshes: bool) {
	p: platform.Platform
	if platform.init(&p, {app_name = "host test probe", hidden = true}) != .None {return false}
	defer platform.destroy(&p)
	w, err := platform.window_open(&p, {title = "host test probe", size = {240, 120}})
	if err != .None {return false}
	if area != {} {
		hwnd := win32.HWND(platform.surface_target(&p, w).(gpu.Hwnd_Target).hwnd)
		win32.SetWindowPos(hwnd, nil, area.left + 64, area.top + 64, 0, 0, win32.SWP_NOSIZE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE)
	}
	out: [dynamic]platform.Event_Out
	defer delete(out)
	for _ in 0 ..< 3 {
		signal := platform.window_refresh(&p, w)
		deadline := platform.now_ns() + host.REFRESH_TIMEOUT_NS
		for !platform.window_refreshed(&p, w) {
			left := deadline - platform.now_ns()
			if left <= 0 {break}
			clear(&out)
			platform.pump(&p, (left + 999_999) / 1_000_000, {signal}, &out, context.temp_allocator)
		}
		if platform.window_refreshed(&p, w) {return true}
	}
	return false
}

// The shortest interval an animation keeps on a display in each state: its
// refresh period, or the host's timeout.
paced_interval_ns :: proc(refreshes: bool, period_ns: i64) -> i64 {
	return period_ns if refreshes else host.REFRESH_TIMEOUT_NS
}

state_name :: proc(refreshes: bool) -> string {
	return "the display refreshes" if refreshes else "the display sends no refresh"
}

// How much longer than host.REFRESH_TIMEOUT_NS an animation frame without a
// refresh may come: the timeout rounds up to a whole millisecond, the timer
// wakes 0.1 to 0.5 ms late, and the frame itself takes its time.
UNPACED_SLACK_NS :: 5_000_000

PACING_TITLE :: "trellis host pacing"

// The first two frames are the window's first frame and the one for the window
// events the OS sends a new window; the animation frames follow.
PACING_FRAMES :: 64
PACING_SKIPPED :: 2

// The first frame an animating window drew on the hardware device, as its
// build saw it.
Move_Seen :: struct {
	frame:     int, // among the window's frames; -1 = none drew on the hardware device
	refreshed: bool, // the window's display had refreshed since the frame before asked for it
	waited_ns: i64, // since the frame before ended
}

// Records this frame of window slot 0 in `seen` if it is the first that draws
// on the hardware device.
see_move :: proc(cx: ^ui.Context, h: ^host.Host, frame: int, seen: ^Move_Seen) {
	if seen.frame >= 0 || h.device.adapter != .Hardware {return}
	slot := &h.windows[0]
	seen^ = {frame, platform.window_refreshed(&h.platform_layer, slot.os), ui.now_ns(cx) - slot.finished_ns}
}

// The move to the hardware device adds no frame to an animation: the frame of
// the move is the one the pacing rule lets run, after a refresh of the display
// or after host.REFRESH_TIMEOUT_NS without one. An extra frame for the move
// runs as soon as the device is there, with neither behind it.
expect_paced_move :: proc(t: ^testing.T, seen: Move_Seen, skipped: int, loc := #caller_location) {
	if seen.frame < 0 {
		log.info("skipped: no frame drew on the hardware device, so nothing moved")
		return
	}
	if seen.frame < skipped {
		log.infof("skipped: the move came with frame %d, before the animation", seen.frame)
		return
	}
	testing.expectf(t, seen.refreshed || seen.waited_ns >= host.REFRESH_TIMEOUT_NS, "frame %d, the move's, ran %.3f ms after the frame before ended, with no refresh behind it", seen.frame, f64(seen.waited_ns) / 1e6, loc = loc)
}

Pacing_App :: struct {
	h:      ^host.Host,
	starts: [PACING_FRAMES]i64,
	frames: int,
	move:   Move_Seen,
}

// Asks for the next frame until PACING_FRAMES have run, then closes the window.
build_pacing :: proc(cx: ^ui.Context, app: ^Pacing_App) {
	ui.label(cx, "pacing")
	if ui.settling(cx) {return}
	app.starts[app.frames] = ui.now_ns(cx)
	see_move(cx, app.h, app.frames, &app.move)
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
	return monitor_period_ns(win32.MonitorFromWindow(own_window(title), .MONITOR_DEFAULTTONEAREST))
}

monitor_period_ns :: proc(monitor: win32.HMONITOR) -> i64 {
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

// The work area of the display with the longest refresh period.
slowest_display :: proc() -> win32.RECT {
	Slowest :: struct {
		area:      win32.RECT,
		period_ns: i64,
	}
	slowest: Slowest
	consider :: proc "system" (monitor: win32.HMONITOR, _: win32.HDC, _: win32.LPRECT, data: win32.LPARAM) -> win32.BOOL {
		context = runtime.default_context()
		slowest := (^Slowest)(rawptr(uintptr(data)))
		info := win32.MONITORINFO {
			cbSize = size_of(win32.MONITORINFO),
		}
		if period := monitor_period_ns(monitor); period > slowest.period_ns && win32.GetMonitorInfoW(monitor, &info) {
			slowest^ = {info.rcWork, period}
		}
		return true
	}
	win32.EnumDisplayMonitors(nil, nil, consider, win32.LPARAM(uintptr(&slowest)))
	return slowest.area
}

// Without a refresh, a frame starts no sooner than the timeout after the last
// one ended, and not much later: the median interval lies within
// UNPACED_SLACK_NS past the timeout.
@(test)
an_animating_window_runs_one_frame_per_refresh_of_its_display :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	refreshes := display_refreshes()
	if !script_env(t, "pacing", "wait 5000\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Pacing_App {
		h = &h,
		move = {frame = -1},
	}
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
	log.infof("%s; refresh period %.3f ms; %d animation frames: median interval %.3f ms, shortest %.3f ms, longest %.3f ms; the move at frame %d", state_name(refreshes), f64(period) / 1e6, len(intervals), f64(median) / 1e6, f64(intervals[0]) / 1e6, f64(intervals[len(intervals) - 1]) / 1e6, app.move.frame)
	expect_paced_move(t, app.move, PACING_SKIPPED)
	if refreshes {
		testing.expectf(t, abs(median - period) * 100 < period * 3, "the median frame interval %d ns is within 3%% of the refresh period %d ns", median, period)
	} else {
		testing.expectf(t, intervals[0] >= host.REFRESH_TIMEOUT_NS, "the shortest frame interval %d ns is at least the timeout %d ns", intervals[0], host.REFRESH_TIMEOUT_NS)
		testing.expectf(t, median <= host.REFRESH_TIMEOUT_NS + UNPACED_SLACK_NS, "the median frame interval %d ns is at most %d ns past the timeout", median, UNPACED_SLACK_NS)
	}
}

PACED_TITLE :: "trellis host paced"
RUNG_TITLE :: "trellis host rung"

// Frame start times kept; frames past this are counted only.
PACED_CAPACITY :: 1024

Paced_App :: struct {
	h:      ^host.Host,
	starts: [PACED_CAPACITY]i64,
	frames: int,
	move:   Move_Seen,
}

// Asks for the next frame in every frame, until the script quits.
build_paced :: proc(cx: ^ui.Context, app: ^Paced_App) {
	ui.label(cx, "paced")
	if ui.settling(cx) {return}
	if app.frames < PACED_CAPACITY {app.starts[app.frames] = ui.now_ns(cx)}
	see_move(cx, app.h, app.frames, &app.move)
	app.frames += 1
	ui.request_frame(cx)
}

// Counts the frames that the ringer's wakes run.
build_rung :: proc(cx: ^ui.Context, frames: ^int) {
	ui.label(cx, "rung")
	if !ui.settling(cx) {frames^ += 1}
}

// Rings a waker about once a millisecond until stopped. A sleep or a pump
// timeout of 1 ms can last as long as the system timer's 15.6 ms period, so a
// high-resolution waitable timer keeps the rate, without spinning.
Ringer :: struct {
	waker: ui.Waker,
	stop:  bool, // atomic
}

run_ringer :: proc(r: ^Ringer) {
	timer := win32.CreateWaitableTimerExW(nil, nil, win32.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, win32.TIMER_ALL_ACCESS)
	if timer == nil {return}
	defer win32.CloseHandle(timer)
	due := win32.LARGE_INTEGER(-10_000) // 1 ms from now, in 100 ns units
	if !win32.SetWaitableTimerEx(timer, &due, 1, nil, nil, nil, 0) {return}
	for !sync.atomic_load(&r.stop) {
		win32.WaitForSingleObject(timer, win32.INFINITE)
		ui.wake(r.waker)
	}
}

// The frames before the animation settles: the first, the one for the window
// events a new window gets, and up to two for the move to the slowest display.
PACED_SKIPPED :: 4

Paced_Run :: struct {
	frames:       int, // the animating window's frames
	shortest_ns:  i64, // between two frames after the first PACED_SKIPPED
	period_ns:    i64, // of the animating window's display
	rung_frames:  int, // of the window whose waker the ringer rings
	refreshes:    bool, // whether that display refreshed before the run
	move:         Move_Seen,
}

// Runs the animating window on the display with the longest refresh period for
// the same 500 ms script, alone or beside a window whose waker rings every
// millisecond.
paced_run :: proc(t: ^testing.T, beside_rung: bool) -> (run: Paced_Run, ok: bool) {
	run.refreshes = display_refreshes(slowest_display())
	if !script_env(t, "paced-beside" if beside_rung else "paced-alone", "wait 500\nquit\n") {return}
	defer script_env_clear()
	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Paced_App {
		h = &h,
		move = {frame = -1},
	}
	_, open_err := host.open_window(&h, {title = PACED_TITLE, size = {240, 120}}, &app, build_paced)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	area := slowest_display()
	win32.SetWindowPos(own_window(win32.L(PACED_TITLE)), nil, area.left + 64, area.top + 64, 0, 0, win32.SWP_NOSIZE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE)
	ringer: Ringer
	if beside_rung {
		rung, rung_err := host.open_window(&h, {title = RUNG_TITLE, size = {240, 120}}, &run.rung_frames, build_rung)
		if !testing.expectf(t, rung_err == nil, "host.open_window: %v", rung_err) {return}
		ringer.waker = host.waker(&h, rung)
	}
	run.period_ns = display_period_ns(win32.L(PACED_TITLE))
	if !testing.expect(t, run.period_ns > 0, "the display's refresh period is known") {return}
	ringing: ^thread.Thread
	if beside_rung {ringing = thread.create_and_start_with_poly_data(&ringer, run_ringer)}
	run_err := host.run(&h)
	if ringing != nil {
		sync.atomic_store(&ringer.stop, true)
		thread.join(ringing)
		thread.destroy(ringing)
	}
	if !testing.expectf(t, run_err == nil, "host.run: %v", run_err) {return}
	run.frames = app.frames
	run.move = app.move
	run.shortest_ns = max(i64)
	for frame in PACED_SKIPPED + 1 ..< min(app.frames, PACED_CAPACITY) {
		run.shortest_ns = min(run.shortest_ns, app.starts[frame] - app.starts[frame - 1])
	}
	return run, true
}

// A wake for another window is no refresh of the animating window's display,
// so a window whose waker rings about every millisecond adds no animation
// frames, and puts none between two refreshes. Without refreshes it puts none
// between two timeouts.
//
// The animation runs on the display with the longest refresh period, 60 Hz on
// the machine this was measured on. On a busy desktop a frame can start up to
// 3 ms after its refresh, most of a 240 Hz period, so there a late frame and an
// extra one look alike; at 60 Hz the lateness is under a fifth of a period.
@(test)
an_animation_beside_a_window_woken_every_millisecond_runs_no_more_frames_than_alone :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	alone, alone_ok := paced_run(t, beside_rung = false)
	if !alone_ok {return}
	beside, beside_ok := paced_run(t, beside_rung = true)
	if !beside_ok {return}
	log.infof(
		"%s; refresh period %.3f ms; alone: %d animation frames, shortest interval %.3f ms; beside a window woken every millisecond (%d frames): %d animation frames, shortest interval %.3f ms",
		state_name(beside.refreshes),
		f64(alone.period_ns) / 1e6,
		alone.frames,
		f64(alone.shortest_ns) / 1e6,
		beside.rung_frames,
		beside.frames,
		f64(beside.shortest_ns) / 1e6,
	)
	testing.expectf(t, alone.refreshes == beside.refreshes, "the display stayed in one state over both runs: %s, then %s", state_name(alone.refreshes), state_name(beside.refreshes))
	log.infof("the move at frame %d alone, at frame %d beside", alone.move.frame, beside.move.frame)
	expect_paced_move(t, alone.move, PACED_SKIPPED)
	expect_paced_move(t, beside.move, PACED_SKIPPED)
	testing.expectf(t, beside.frames <= alone.frames + PACED_FRAME_TOLERANCE, "beside the woken window the animation ran %d frames, alone %d", beside.frames, alone.frames)
	if beside.refreshes {
		testing.expectf(t, beside.shortest_ns * 2 >= beside.period_ns, "the shortest interval beside the woken window, %d ns, is at least half the refresh period %d ns", beside.shortest_ns, beside.period_ns)
	} else {
		testing.expectf(t, beside.shortest_ns >= host.REFRESH_TIMEOUT_NS, "the shortest interval beside the woken window, %d ns, is at least the timeout %d ns", beside.shortest_ns, host.REFRESH_TIMEOUT_NS)
	}
}

// Measured at 60 Hz in 10 runs: 31 to 33 frames alone, and beside the woken
// window between one fewer and one more than alone, never shorter apart than
// 13.9 ms. Without the pacing rule, 223 to 319 frames beside it, 1.05 ms apart.
PACED_FRAME_TOLERANCE :: 2