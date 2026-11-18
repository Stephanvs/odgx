#+private
package platform

import "base:runtime"
import "core:sync"
import win32 "core:sys/windows"

// The refresh signal behind window_refresh. A display's vertical blank is
// reported by the kernel's display interface, whose wait blocks, so a thread
// per window waits for it and signals an event that pump can wait on.
//
// Measured on a machine with a 240 Hz and a 60 Hz display: the vertical-blank
// wait follows the display a window is on. The swap chain's frame-latency
// waitable and the compositor clock both run at 240 Hz on either display.

foreign import gdi32 "system:Gdi32.lib"

D3DKMT_OPENADAPTERFROMHDC :: struct {
	hDc:           win32.HDC,
	hAdapter:      u32,
	AdapterLuid:   win32.LUID,
	VidPnSourceId: u32,
}

D3DKMT_WAITFORVERTICALBLANKEVENT :: struct {
	hAdapter:      u32,
	hDevice:       u32, // 0: no device
	VidPnSourceId: u32,
}

D3DKMT_CLOSEADAPTER :: struct {
	hAdapter: u32,
}

@(default_calling_convention = "system")
foreign gdi32 {
	CreateDCW :: proc(driver, device, output: win32.LPCWSTR, init: rawptr) -> win32.HDC ---
	// These return an NTSTATUS: 0 on success.
	D3DKMTOpenAdapterFromHdc :: proc(open: ^D3DKMT_OPENADAPTERFROMHDC) -> i32 ---
	D3DKMTWaitForVerticalBlankEvent :: proc(wait: ^D3DKMT_WAITFORVERTICALBLANKEVENT) -> i32 ---
	D3DKMTCloseAdapter :: proc(close: ^D3DKMT_CLOSEADAPTER) -> i32 ---
}

// One window's refresh signal. The window and the thread both own it, and the
// last to let go frees it, so closing a window never waits on a display.
Refresh_Clock :: struct {
	hwnd:      win32.HWND,
	armed:     win32.HANDLE, // auto-reset: each arm asks for one signal
	signal:    win32.HANDLE, // auto-reset: what pump waits on
	thread:    win32.HANDLE,
	quit:      bool, // atomic
	owners:    i32, // atomic
	requested: u64, // atomic: the number of the latest window_refresh, from 1
	refreshed: u64, // atomic: the request a refresh answered; it equals `requested` once the latest is answered
	// The thread's own: the display it waits on.
	monitor:   win32.HMONITOR,
	vblank:    D3DKMT_WAITFORVERTICALBLANKEVENT,
}

_window_refresh_impl :: proc(p: ^Platform, w: Window) -> rawptr {
	win := &(^Win32)(p.backend).windows[w - 1]
	if win.refresh == nil {
		win.refresh = start_refresh_clock(win32.HWND(p.windows[w - 1].native))
		if win.refresh == nil {return nil}
	}
	sync.atomic_add(&win.refresh.requested, 1)
	// A signal left from an earlier arm that nobody waited for would end the
	// next wait before any refresh.
	win32.ResetEvent(win.refresh.signal)
	win32.SetEvent(win.refresh.armed)
	return win.refresh.signal
}

_window_refreshed_impl :: proc(p: ^Platform, w: Window) -> bool {
	clock := (^Win32)(p.backend).windows[w - 1].refresh
	if clock == nil {return false}
	requested := sync.atomic_load(&clock.requested)
	return requested != 0 && sync.atomic_load(&clock.refreshed) == requested
}

start_refresh_clock :: proc(hwnd: win32.HWND) -> ^Refresh_Clock {
	clock := new(Refresh_Clock, runtime.heap_allocator())
	if clock == nil {return nil}
	clock^ = {
		hwnd   = hwnd,
		armed  = win32.CreateEventW(nil, false, false, nil),
		signal = win32.CreateEventW(nil, false, false, nil),
		owners = 2,
	}
	if clock.armed != nil && clock.signal != nil {
		clock.thread = win32.CreateThread(nil, 0, refresh_thread, clock, 0, nil)
	}
	if clock.thread == nil {
		if clock.armed != nil {win32.CloseHandle(clock.armed)}
		if clock.signal != nil {win32.CloseHandle(clock.signal)}
		free(clock, runtime.heap_allocator())
		return nil
	}
	// A late wake shows as a late frame, and this thread runs for microseconds per refresh.
	win32.SetThreadPriority(clock.thread, win32.THREAD_PRIORITY_HIGHEST)
	return clock
}

stop_refresh_clock :: proc(clock: ^Refresh_Clock) {
	sync.atomic_store(&clock.quit, true)
	win32.SetEvent(clock.armed)
	release_refresh_clock(clock)
}

release_refresh_clock :: proc "contextless" (clock: ^Refresh_Clock) {
	if sync.atomic_sub(&clock.owners, 1) != 1 {return}
	win32.CloseHandle(clock.thread)
	win32.CloseHandle(clock.armed)
	win32.CloseHandle(clock.signal)
	context = runtime.default_context()
	free(clock, runtime.heap_allocator())
}

refresh_thread :: proc "system" (parameter: rawptr) -> win32.DWORD {
	clock := (^Refresh_Clock)(parameter)
	for {
		win32.WaitForSingleObject(clock.armed, win32.INFINITE)
		if sync.atomic_load(&clock.quit) {break}
		request := sync.atomic_load(&clock.requested)
		refreshed := wait_for_refresh(clock)
		// A refresh answers only the request the wait began after, on the display
		// the window is still on. Otherwise the latest request waits again.
		if sync.atomic_load(&clock.requested) != request || win32.MonitorFromWindow(clock.hwnd, .MONITOR_DEFAULTTONEAREST) != clock.monitor {
			win32.SetEvent(clock.armed)
			continue
		}
		// No evidence leaves the request unanswered, and the thread waits for the
		// next one: the caller's own timeout paces the window meanwhile.
		if !refreshed {continue}
		sync.atomic_store(&clock.refreshed, request)
		win32.SetEvent(clock.signal)
	}
	if clock.vblank.hAdapter != 0 {D3DKMTCloseAdapter(&{hAdapter = clock.vblank.hAdapter})}
	release_refresh_clock(clock)
	return 0
}

// The shortest DwmFlush that counts as the compositor's frame: about a tenth of
// the shortest period of a 240 Hz compositor. One that returns sooner comes
// back without a frame: measured at 0.09 to 0.28 ms while every display sleeps.
FLUSH_MIN_NS :: 1_000_000

// Waits for the next refresh of the display the window is on now, and says
// whether there is evidence that it came. Only evidence answers a request:
//   - D3DKMTWaitForVerticalBlankEvent returned success: the display refreshed.
//   - It returned an error: no evidence, and no other wait stands in for it.
//     While the displays sleep it fails at once (0xC01E0006), and DwmFlush then
//     either returns at once or blocks for a tick of the compositor's own clock
//     (measured at 265 ms): neither is a refresh of this display.
//   - No adapter could be opened for the display: the compositor's next frame,
//     by DwmFlush, is the only refresh there is. It counts when the flush
//     blocked for FLUSH_MIN_NS. A flush that returned sooner may have met a
//     frame that was about to come, so it is tried once more, and a second
//     quick return is no evidence.
wait_for_refresh :: proc "contextless" (clock: ^Refresh_Clock) -> bool {
	monitor := win32.MonitorFromWindow(clock.hwnd, .MONITOR_DEFAULTTONEAREST)
	if monitor != clock.monitor {
		if clock.vblank.hAdapter != 0 {D3DKMTCloseAdapter(&{hAdapter = clock.vblank.hAdapter})}
		clock.vblank = {}
		clock.monitor = monitor
		info := win32.MONITORINFOEXW {
			cbSize = size_of(win32.MONITORINFOEXW),
		}
		if win32.GetMonitorInfoW(monitor, (^win32.MONITORINFO)(&info)) {
			open := D3DKMT_OPENADAPTERFROMHDC {
				hDc = CreateDCW(nil, win32.LPCWSTR(&info.szDevice[0]), nil, nil),
			}
			if open.hDc != nil {
				if D3DKMTOpenAdapterFromHdc(&open) == 0 {clock.vblank = {hAdapter = open.hAdapter, VidPnSourceId = open.VidPnSourceId}}
				win32.DeleteDC(open.hDc)
			}
		}
	}
	if clock.vblank.hAdapter != 0 {return D3DKMTWaitForVerticalBlankEvent(&clock.vblank) == 0}
	for _ in 0 ..< 2 {
		start := _now_ns_impl()
		if win32.DwmFlush() != 0 {return false}
		if _now_ns_impl() - start >= FLUSH_MIN_NS {return true}
	}
	return false
}
