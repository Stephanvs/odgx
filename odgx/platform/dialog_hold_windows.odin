package platform

import win32 "core:sys/windows"

// Only in a program that `odin test` builds (ODIN_TEST): a place where a test
// holds the dialog's thread, to force an order of events between that thread
// and the window's that timing alone would seldom give. In a test build the
// thread also never calls Show, so no test can put a dialog on the desktop.
// In any other build neither the hook nor its calls exist.
when ODIN_TEST {
	// Where on the dialog's thread the hook is called.
	Dialog_Point :: enum u8 {
		Before_Show, // after the last look at the cancellation, where Show takes the owner window
		Before_Wake, // after the answer is published, before the wake event is set
	}

	// What the dialog's thread is about to touch at that point.
	Dialog_Touch :: struct {
		owner: win32.HWND, // the window Show would own the dialog by
		wake:  win32.HANDLE, // the event the thread sets to wake the window's thread
	}

	// Called on the dialog's thread at each point when not nil. Set it while
	// no dialog is open.
	dialog_hold: proc(point: Dialog_Point, touch: Dialog_Touch)
}
