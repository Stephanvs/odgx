package platform

// A place where a test holds the dialog's thread, to force an order of events
// between that thread and the window's that timing alone would seldom give.
// Only a program that `odin test` builds (ODIN_TEST) calls the hook, and such
// a program's dialog thread never calls Show, so no test can put a dialog on
// the desktop. In any other build nothing reads the hook.

// Where on the dialog's thread the hook is called.
Dialog_Point :: enum u8 {
	Before_Show, // after the last look at the cancellation, where Show takes the owner window
	Before_Wake, // after the answer is published, before the wake event is set
}

// What the dialog's thread is about to touch at that point.
Dialog_Touch :: struct {
	owner: rawptr, // the HWND that Show would own the dialog by
	wake:  rawptr, // the event HANDLE the thread sets to wake the window's thread
}

// Called on the dialog's thread at each point when not nil, in a test build
// only. Set it while no dialog is open.
dialog_hold: proc(point: Dialog_Point, touch: Dialog_Touch)
