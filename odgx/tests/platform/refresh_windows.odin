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

// Animates a window on each display, pacing every frame by window_refresh
// alone: ask, pump until the signal, render, present. The frames must come
// once per refresh of the display the window is on.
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
		stamps: [PACED_FRAMES]i64
		for &stamp, frame in stamps {
			signal := platform.window_refresh(&f.p, f.w)
			if !testing.expect(t, signal != nil, "the window has a refresh signal") {return}
			clear(&f.out)
			platform.pump(&f.p, 100, {signal}, &f.out)
			stamp = platform.now_ns()
			draw.list_reset(&list, TEST_SIZE_PX, draw.hex(0x20202000 | u32(frame % 256) << 24 | 0xFF))
			testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
		}
		intervals: [PACED_FRAMES - 1]i64
		for i in 1 ..< PACED_FRAMES {intervals[i - 1] = stamps[i] - stamps[i - 1]}
		slice.sort(intervals[:])
		median := intervals[len(intervals) / 2]
		log.infof(
			"display at %d,%d: refresh period %.3f ms; %d frames paced by window_refresh: median %.3f ms, shortest %.3f ms, longest %.3f ms",
			display.area.left,
			display.area.top,
			f64(display.period_ns) / 1e6,
			len(intervals),
			f64(median) / 1e6,
			f64(intervals[0]) / 1e6,
			f64(intervals[len(intervals) - 1]) / 1e6,
		)
		testing.expectf(t, abs(median - display.period_ns) * 100 < display.period_ns * 3, "the median frame interval %d ns is within 3%% of the refresh period %d ns", median, display.period_ns)
	}
}
