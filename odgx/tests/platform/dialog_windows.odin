package platform_test

import "core:log"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "odgx:platform"
import "odgx:ui"

// A test holds the dialog's thread at one point through platform.dialog_hold,
// does what the window's thread does meanwhile, lets the thread go, and reads
// what the thread found when it went on. A test build never calls Show, so no
// dialog appears.
@(private = "file")
Hold :: struct {
	at:            platform.Dialog_Point,
	arrived:       win32.HANDLE, // set when the thread reaches `at`
	go:            win32.HANDLE, // set by the test to let it go on
	passed:        win32.HANDLE, // set when the thread passes Before_Wake, its last point
	owner_alive:   bool, // at Before_Show, after going on
	owner_visible: bool,
	wake_set:      bool, // at Before_Wake, after going on: whether its wake event could be set
	wake_error:    win32.DWORD,
}

@(private = "file")
hold: Hold

// One hold at a time, for a whole test: a test lets the platform go before its
// thread is done, and the next test must not replace the hold meanwhile.
@(private = "file")
one_hold_at_a_time: sync.Mutex

// How long a test waits for the thread before it fails instead of hanging.
@(private = "file")
HOLD_TIMEOUT_MS :: 10_000

@(private = "file")
hold_start :: proc(at: platform.Dialog_Point) {
	sync.mutex_lock(&one_hold_at_a_time)
	hold = {
		at      = at,
		arrived = win32.CreateEventW(nil, true, false, nil),
		go      = win32.CreateEventW(nil, true, false, nil),
		passed  = win32.CreateEventW(nil, true, false, nil),
	}
	platform.dialog_hold = hold_thread
}

@(private = "file")
hold_end :: proc() {
	platform.dialog_hold = nil
	win32.CloseHandle(hold.arrived)
	win32.CloseHandle(hold.go)
	win32.CloseHandle(hold.passed)
	sync.mutex_unlock(&one_hold_at_a_time)
}

@(private = "file")
hold_thread :: proc(point: platform.Dialog_Point, touch: platform.Dialog_Touch) {
	if point == hold.at {
		win32.SetEvent(hold.arrived)
		win32.WaitForSingleObject(hold.go, HOLD_TIMEOUT_MS)
		switch point {
		case .Before_Show:
			hold.owner_alive = bool(win32.IsWindow(win32.HWND(touch.owner)))
			hold.owner_visible = bool(win32.IsWindowVisible(win32.HWND(touch.owner)))
		case .Before_Wake:
			hold.wake_set = bool(win32.SetEvent(win32.HANDLE(touch.wake)))
			hold.wake_error = win32.GetLastError()
		}
	}
	if point == .Before_Wake {win32.SetEvent(hold.passed)}
}

@(private = "file")
reached :: proc(event: win32.HANDLE) -> bool {
	return win32.WaitForSingleObject(event, HOLD_TIMEOUT_MS) == win32.WAIT_OBJECT_0
}

// The answer is delivered and the platform destroyed while the thread is
// between publishing its answer and setting the wake event. The event it sets
// must still exist.
@(test)
a_dialog_thread_that_wakes_after_its_platform_is_destroyed_sets_a_live_event :: proc(t: ^testing.T) {
	hold_start(.Before_Wake)
	defer hold_end()
	f: Fixture
	if !fixture_open(&f, t) {return}
	opened := platform.dialog_open(&f.p, f.w, {id = 42, pick = .Folder})
	testing.expect_value(t, opened, nil)
	if !testing.expect(t, reached(hold.arrived), "the thread reached Before_Wake") {
		fixture_close(&f)
		return
	}
	answers := 0
	for event in pump_events(&f) {
		if answer, is_answer := event.(ui.Dialog_Event); is_answer {
			testing.expect_value(t, answer.id, ui.Id(42))
			testing.expect_value(t, answer.outcome, ui.Dialog_Outcome.Cancelled)
			answers += 1
		}
	}
	testing.expect_value(t, answers, 1)
	fixture_close(&f)

	win32.SetEvent(hold.go)
	testing.expect(t, reached(hold.passed), "the thread went on")
	testing.expectf(t, hold.wake_set, "the wake event exists when the thread sets it (error %d)", hold.wake_error)
}

// The window is closed while the thread is where Show takes the owner window.
// The owner must still exist there, unseen, and go once the thread is done.
@(test)
a_closed_window_outlives_the_dialog_thread_that_owns_a_dialog_by_it :: proc(t: ^testing.T) {
	hold_start(.Before_Show)
	defer hold_end()
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	opened := platform.dialog_open(&f.p, f.w, {id = 43, pick = .Folder})
	testing.expect_value(t, opened, nil)
	if !testing.expect(t, reached(hold.arrived), "the thread reached Before_Show") {return}

	owner := f.hwnd
	start := platform.now_ns()
	platform.window_close(&f.p, f.w)
	log.infof("window_close took %.1f ms with the dialog's thread held", f64(platform.now_ns() - start) / 1e6)
	win32.SetEvent(hold.go)
	if !testing.expect(t, reached(hold.passed), "the thread went on") {return}
	testing.expect(t, hold.owner_alive, "the owner window exists where Show takes it")
	testing.expect(t, !hold.owner_visible, "nobody sees the owner window of a closed window")

	clear(&f.out)
	platform.pump(&f.p, 0, nil, &f.out)
	testing.expect(t, !bool(win32.IsWindow(owner)), "the window is destroyed once its dialog's thread is done")
	for out in f.out {
		_, is_answer := out.event.(ui.Dialog_Event)
		testing.expect(t, !is_answer, "a closed window's dialog brings no answer")
	}
}

// destroy waits a bounded time for a closed window's dialog thread, and then
// leaves the window to the process, because the thread may still use it. A
// platform made afterwards still opens windows.
@(test)
a_platform_destroyed_while_a_dialog_thread_is_held_leaves_its_owner_window :: proc(t: ^testing.T) {
	hold_start(.Before_Show)
	defer hold_end()
	f: Fixture
	if !fixture_open(&f, t) {return}
	opened := platform.dialog_open(&f.p, f.w, {id = 44, pick = .Folder})
	testing.expect_value(t, opened, nil)
	if !testing.expect(t, reached(hold.arrived), "the thread reached Before_Show") {
		fixture_close(&f)
		return
	}
	owner := f.hwnd
	platform.window_close(&f.p, f.w)
	start := platform.now_ns()
	fixture_close(&f)
	log.infof("destroy took %.1f ms with a closed window's dialog thread held", f64(platform.now_ns() - start) / 1e6)
	testing.expect(t, bool(win32.IsWindow(owner)), "the process keeps the window the thread may still use")

	again: Fixture
	if testing.expect(t, fixture_open(&again, t), "a new platform opens a window") {fixture_close(&again)}

	win32.SetEvent(hold.go)
	testing.expect(t, reached(hold.passed), "the thread went on")
	testing.expect(t, hold.owner_alive, "the owner window exists where Show takes it")
	win32.DestroyWindow(owner)
}
