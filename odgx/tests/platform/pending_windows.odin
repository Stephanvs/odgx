package platform_test

import win32 "core:sys/windows"
import "core:testing"
import "trellis:gpu"
import "trellis:platform"
import "trellis:ui"

@(test)
close_request_sent_after_many_resizes_reaches_the_next_pump :: proc(t: ^testing.T) {
	p: platform.Platform
	testing.expect_value(t, platform.init(&p, {app_name = "platform_test"}), platform.Error.None)
	defer platform.destroy(&p)
	w, open_err := platform.window_open(&p, {title = "platform_test", size = {64, 64}})
	testing.expect_value(t, open_err, platform.Error.None)
	if open_err != .None {return}
	hwnd := win32.HWND(platform.surface_target(&p, w).(gpu.Hwnd_Target).hwnd)

	for i in 0 ..< 32 {
		size := 64 + i
		win32.SendMessageW(hwnd, win32.WM_SIZE, win32.SIZE_RESTORED, win32.LPARAM(size | size << 16))
	}
	win32.SendMessageW(hwnd, win32.WM_CLOSE, 0, 0)

	out: [dynamic]platform.Event_Out
	defer delete(out)
	platform.pump(&p, 0, nil, &out)
	delivered: [ui.Window_Event_Kind]int
	for event in out {
		if window_event, ok := event.event.(ui.Window_Event); ok && event.window == w {
			delivered[window_event.kind] += 1
		}
	}
	testing.expect_value(t, delivered[.Close_Requested], 1)
	testing.expect_value(t, delivered[.Resized], 1)
}
