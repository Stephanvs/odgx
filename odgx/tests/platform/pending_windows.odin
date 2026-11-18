package platform_test

import win32 "core:sys/windows"
import "core:testing"
import "trellis:platform"
import "trellis:ui"

@(test)
close_request_sent_after_many_resizes_reaches_the_next_pump :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	for i in 0 ..< 32 {
		size := 64 + i
		win32.SendMessageW(f.hwnd, win32.WM_SIZE, win32.SIZE_RESTORED, win32.LPARAM(size | size << 16))
	}
	win32.SendMessageW(f.hwnd, win32.WM_CLOSE, 0, 0)

	platform.pump(&f.p, 0, nil, &f.out)
	delivered: [ui.Window_Event_Kind]int
	for event in f.out {
		if window_event, ok := event.event.(ui.Window_Event); ok && event.window == f.w {
			delivered[window_event.kind] += 1
		}
	}
	testing.expect_value(t, delivered[.Close_Requested], 1)
	testing.expect_value(t, delivered[.Resized], 1)
}
