package platform_test

import "base:runtime"
import "core:log"
import "core:slice"
import win32 "core:sys/windows"
import "core:testing"
import "trellis:draw"
import "trellis:gpu"
import "trellis:platform"

// Animation frames measured per display: 120 intervals.
PACED_FRAMES :: 121

Display :: struct {
	area:      win32.RECT,
	period_ns: i64,
}

// Every display, with its refresh period from its current mode.
displays :: proc(allocator := context.temp_allocator) -> []Display {
	found := make([dynamic]Display, allocator)
	add :: proc "system" (monitor: win32.HMONITOR, _: win32.HDC, _: win32.LPRECT, data: win32.LPARAM) -> win32.BOOL {
		found := (^[dynamic]Display)(rawptr(uintptr(data)))
		context = runtime.default_context()
		info := win32.MONITORINFOEXW {
			cbSize = size_of(win32.MONITORINFOEXW),
		}
		mode := win32.DEVMODEW {
			dmSize = size_of(win32.DEVMODEW),
		}
		if win32.GetMonitorInfoW(monitor, (^win32.MONITORINFO)(&info)) && win32.EnumDisplaySettingsW(win32.LPCWSTR(&info.szDevice[0]), win32.ENUM_CURRENT_SETTINGS, &mode) && mode.dmDisplayFrequency > 1 {
			append(found, Display{info.rcMonitor, 1_000_000_000 / i64(mode.dmDisplayFrequency)})
		}
		return true
	}
	win32.EnumDisplayMonitors(nil, nil, add, win32.LPARAM(uintptr(&found)))
	return found[:]
}

// How long a pacer waits for a refresh before it draws without one: the host's
// timeout. Three periods of a 60 Hz display.
PACE_TIMEOUT_MS :: 50

// Frames measured per display that sends no refresh: 20 waits of a whole
// PACE_TIMEOUT_MS.
UNPACED_FRAMES :: 21

// Whether the display the fixture's window is on refreshes, as the platform
// knows it: whether one of three refreshes asked for is answered within
// PACE_TIMEOUT_MS.
display_refreshes :: proc(f: ^Fixture) -> bool {
	for _ in 0 ..< 3 {
		signal := platform.window_refresh(&f.p, f.w)
		deadline := platform.now_ns() + PACE_TIMEOUT_MS * 1_000_000
		for !platform.window_refreshed(&f.p, f.w) {
			left := deadline - platform.now_ns()
			if left <= 0 {break}
			clear(&f.out)
			platform.pump(&f.p, (left + 999_999) / 1_000_000, {signal}, &f.out)
		}
		if platform.window_refreshed(&f.p, f.w) {return true}
	}
	return false
}

// Animates a window on each display, pacing every frame by window_refresh
// alone: ask, pump until the signal or PACE_TIMEOUT_MS, render, present. On a
// display that refreshes, the frames come once per refresh. On one that sends
// none (its monitor asleep), no request is answered, and each wait lasts its
// whole timeout, as precisely as the platform's timer keeps it.
@(test)
an_animation_paced_by_window_refresh_runs_at_the_rate_of_the_windows_display :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	d, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	s, surface_err := gpu.surface_create(d, platform.surface_target(&f.p, f.w), TEST_SIZE_PX)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)

	for display in displays() {
		win32.SetWindowPos(f.hwnd, nil, display.area.left + 64, display.area.top + 64, 0, 0, win32.SWP_NOSIZE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE)
		drain(&f)
		refreshes := display_refreshes(&f)
		frames := PACED_FRAMES if refreshes else UNPACED_FRAMES
		stamps: [PACED_FRAMES]i64
		waits: [PACED_FRAMES]i64
		answered := 0
		for frame in 0 ..< frames {
			signal := platform.window_refresh(&f.p, f.w)
			if !testing.expect(t, signal != nil, "the window has a refresh signal") {return}
			clear(&f.out)
			asked := platform.now_ns()
			platform.pump(&f.p, PACE_TIMEOUT_MS, {signal}, &f.out)
			stamps[frame] = platform.now_ns()
			waits[frame] = stamps[frame] - asked
			if platform.window_refreshed(&f.p, f.w) {answered += 1}
			draw.list_reset(&list, TEST_SIZE_PX, draw.hex(0x20202000 | u32(frame % 256) << 24 | 0xFF))
			testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
		}
		if refreshes {
			intervals: [PACED_FRAMES - 1]i64
			for i in 1 ..< PACED_FRAMES {intervals[i - 1] = stamps[i] - stamps[i - 1]}
			slice.sort(intervals[:])
			median := intervals[len(intervals) / 2]
			log.infof(
				"display at %d,%d refreshes: period %.3f ms; %d frames paced by window_refresh: median %.3f ms, shortest %.3f ms, longest %.3f ms",
				display.area.left,
				display.area.top,
				f64(display.period_ns) / 1e6,
				len(intervals),
				f64(median) / 1e6,
				f64(intervals[0]) / 1e6,
				f64(intervals[len(intervals) - 1]) / 1e6,
			)
			testing.expectf(t, abs(median - display.period_ns) * 100 < display.period_ns * 3, "the median frame interval %d ns is within 3%% of the refresh period %d ns", median, display.period_ns)
		} else {
			sorted := waits[:frames]
			slice.sort(sorted)
			median := sorted[len(sorted) / 2]
			log.infof(
				"display at %d,%d sends no refresh: %d frames, %d answered; waits of %d ms: median %.3f ms, shortest %.3f ms, longest %.3f ms",
				display.area.left,
				display.area.top,
				frames,
				answered,
				PACE_TIMEOUT_MS,
				f64(median) / 1e6,
				f64(sorted[0]) / 1e6,
				f64(sorted[len(sorted) - 1]) / 1e6,
			)
			testing.expect_value(t, answered, 0)
			testing.expectf(t, median >= PACE_TIMEOUT_MS * 1_000_000 && median <= PACE_TIMEOUT_MS * 1_000_000 + UNPACED_SLACK_NS, "the median wait %d ns lasts the whole %d ms timeout and at most %d ns more", median, PACE_TIMEOUT_MS, UNPACED_SLACK_NS)
		}
	}
}

// How much longer than its timeout a wait may last. Measured on an idle
// display: 50.1 to 50.5 ms for a 50 ms wait, where the wait's own timeout
// took 55.8 to 62.2 ms.
UNPACED_SLACK_NS :: 2_000_000
