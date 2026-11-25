package platform_test

import "core:fmt"
import "core:log"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "odgx:platform"
import "odgx:ui"

// These tests drive the file dialog through the loop that stands in for Show
// in a test build (platform.Dialog_Stand_In). pump runs it between frames, and
// the platform's on_modal_tick, from which a host runs its frames, acts from
// inside that loop. Nothing appears on the desktop.

// What a test does from inside the dialog's loop. Each modal tick while the
// stand-in shows is counted, and the tick numbered `at` calls `act`.
@(private = "file")
Inside :: struct {
	f:         ^Fixture,
	ticks:     int,
	at:        int,
	act:       proc(inside: ^Inside),
	other:     platform.Window, // a second window, for `act`
	closed_ns: i64, // when `act` closed a window
	busy:      [4]Maybe(ui.Dialog_Outcome), // what requests made while a dialog is asked for or open answered
	paths:     []string, // what `act` answers with
	closes:    int, // the close requests `act` found in the pump's events
}

@(private = "file")
on_tick :: proc(user: rawptr) {
	inside := (^Inside)(user)
	if !stand_in_showing() {return}
	inside.ticks += 1
	if inside.ticks == inside.at {inside.act(inside)}
}

@(private = "file")
open_with_ticks :: proc(f: ^Fixture, t: ^testing.T, inside: ^Inside) -> bool {
	inside.f = f
	if !fixture_open(f, t, desc = {app_name = "platform_test", on_modal_tick = on_tick, user = inside}) {return false}
	// After fixture_open, which gives this test its turn: the stand-in is the process's.
	stand_in_reset()
	return true
}

// One pump: it shows the dialog that was asked for and returns once it ended.
@(private = "file")
pump_dialog :: proc(f: ^Fixture) {
	clear(&f.out)
	platform.pump(&f.p, 0, nil, &f.out, context.temp_allocator)
}

@(private = "file")
answers :: proc(out: []platform.Event_Out) -> string {
	found := make([dynamic]string, context.temp_allocator)
	for item in out {
		if answer, is_answer := item.event.(ui.Dialog_Event); is_answer {
			append(&found, fmt.tprintf("window %d: id %d %v %d paths", item.window, answer.id, answer.outcome, len(answer.paths)))
		}
	}
	return fmt.tprint(found[:])
}

@(private = "file")
close_requests :: proc(out: []platform.Event_Out) -> int {
	count := 0
	for item in out {
		if e, is_window := item.event.(ui.Window_Event); is_window && e.kind == .Close_Requested {count += 1}
	}
	return count
}

// The windows of odgx's class that this thread has, hidden or not.
@(private = "file")
odgx_windows :: proc() -> int {
	count := 0
	thread := win32.GetCurrentThreadId()
	for hwnd := win32.FindWindowExW(nil, nil, win32.L("OdgxWindow"), nil); hwnd != nil; hwnd = win32.FindWindowExW(nil, hwnd, win32.L("OdgxWindow"), nil) {
		if win32.GetWindowThreadProcessId(hwnd, nil) == thread {count += 1}
	}
	return count
}

@(private = "file")
stand_in_reset :: proc() {
	when ODIN_TEST {platform.dialog_stand_in = {}}
}

@(private = "file")
stand_in_answer :: proc(outcome: ui.Dialog_Outcome, paths: []string = nil) {
	when ODIN_TEST {
		platform.dialog_stand_in.answer = outcome
		platform.dialog_stand_in.paths = paths
	}
}

@(private = "file")
stand_in_showing :: proc() -> bool {
	when ODIN_TEST {return platform.dialog_stand_in.showing} else {return false}
}

@(private = "file")
stand_in_shown :: proc() -> int {
	when ODIN_TEST {return platform.dialog_stand_in.shown} else {return 0}
}

@(private = "file")
stand_in_windowless :: proc(attempts: int) {
	when ODIN_TEST {platform.dialog_stand_in.windowless = attempts}
}

@(private = "file")
stand_in_attempts :: proc() -> int {
	when ODIN_TEST {return platform.dialog_stand_in.attempts} else {return 0}
}

// A frame inside the dialog closes the window that owns it. The dialog ends,
// and the pump that showed it destroys the window before it returns, with no
// answer for the closed window.
@(test)
closing_the_owner_from_a_frame_ends_the_dialog_and_destroys_the_window_in_the_same_pump :: proc(t: ^testing.T) {
	f: Fixture
	inside := Inside {
		at = 3,
		act = proc(inside: ^Inside) {
			inside.closed_ns = platform.now_ns()
			platform.window_close(&inside.f.p, inside.f.w)
		},
	}
	if !open_with_ticks(&f, t, &inside) {return}
	defer fixture_close(&f)
	testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 61, pick = .Folder}), nil)
	pump_dialog(&f)
	returned_ns := platform.now_ns()
	alive := bool(win32.IsWindow(f.hwnd))
	log.infof("window_close in a frame inside the dialog to the return of its pump: %.3f ms", f64(returned_ns - inside.closed_ns) / 1e6)
	testing.expect_value(t, inside.ticks, 3)
	testing.expect_value(t, stand_in_shown(), 1)
	testing.expect(t, !alive, "the window is destroyed when the pump returns")
	testing.expect_value(t, answers(f.out[:]), "[]")
	testing.expect(t, returned_ns - inside.closed_ns < 250_000_000, "the pump returned without waiting")
}

// The third review's order: a dialog is asked for, then a close of its owner,
// both before the pump. The close is among the events when the first frame
// inside the dialog runs, so a host can end the dialog there, and need not
// wait for the person.
@(test)
a_close_queued_before_the_dialog_opens_reaches_the_first_frame_inside_it :: proc(t: ^testing.T) {
	f: Fixture
	inside := Inside {
		at = 1,
		act = proc(inside: ^Inside) {
			inside.closes = close_requests(inside.f.out[:])
			platform.window_close(&inside.f.p, inside.f.w)
		},
	}
	if !open_with_ticks(&f, t, &inside) {return}
	defer fixture_close(&f)
	testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 62, pick = .Folder}), nil)
	platform.window_act(&f.p, f.w, ui.Close_Window{})
	pump_dialog(&f)
	testing.expect_value(t, inside.ticks, 1)
	testing.expect_value(t, inside.closes, 1)
	testing.expect_value(t, stand_in_shown(), 1)
	testing.expect(t, !win32.IsWindow(f.hwnd), "the window is destroyed when the pump returns")
}

// A close that arrives from outside a frame while the dialog is open, as the
// system's close button sends it, is among the events of the next frame inside
// the dialog.
@(test)
a_close_from_outside_a_frame_while_the_dialog_is_open_reaches_the_next_frame :: proc(t: ^testing.T) {
	f: Fixture
	inside := Inside {
		at = 1,
		act = proc(inside: ^Inside) {
			if inside.ticks == 1 {
				win32.PostMessageW(inside.f.hwnd, win32.WM_CLOSE, 0, 0)
				inside.at = 2
				return
			}
			inside.closes = close_requests(inside.f.out[:])
			platform.window_close(&inside.f.p, inside.f.w)
		},
	}
	if !open_with_ticks(&f, t, &inside) {return}
	defer fixture_close(&f)
	testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 63, pick = .Folder}), nil)
	pump_dialog(&f)
	testing.expect_value(t, inside.ticks, 2)
	testing.expect_value(t, inside.closes, 1)
	testing.expect(t, !win32.IsWindow(f.hwnd), "the window is destroyed when the pump returns")
}

// A close asked for in the first frame inside the dialog, while the dialog has
// no window yet: the first two attempts find none. The close is tried again on
// each tick, from the owner's timer even when the owner is the window that
// closed or the platform was destroyed, and the third attempt ends the dialog.
@(test)
a_close_before_the_dialog_has_its_window_is_tried_again_on_each_tick :: proc(t: ^testing.T) {
	Case :: struct {
		act:         proc(inside: ^Inside),
		destroys:    bool,
		ticks:       int, // frames inside the dialog; none after destroy
		answers:     string,
		owner_alive: bool,
	}
	cases := []Case {
		{act = proc(inside: ^Inside) {platform.dialog_close(&inside.f.p)}, ticks = 3, answers = `["window 1: id 64 Cancelled 0 paths"]`, owner_alive = true},
		{act = proc(inside: ^Inside) {platform.window_close(&inside.f.p, inside.f.w)}, ticks = 3, answers = "[]"},
		{act = proc(inside: ^Inside) {platform.destroy(&inside.f.p)}, destroys = true, ticks = 1, answers = "[]"},
	}
	for c, i in cases {
		f: Fixture
		inside := Inside {
			at  = 1,
			act = c.act,
		}
		if !open_with_ticks(&f, t, &inside) {return}
		stand_in_windowless(2)
		testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 64, pick = .Folder}), nil)
		started := platform.now_ns()
		pump_dialog(&f)
		returned := platform.now_ns()
		log.infof("case %d: %d attempts, the pump returned %.1f ms after it began", i, stand_in_attempts(), f64(returned - started) / 1e6)
		testing.expectf(t, stand_in_attempts() == 3, "case %d: %d attempts, not 3", i, stand_in_attempts())
		testing.expectf(t, inside.ticks == c.ticks, "case %d: %d ticks, not %d", i, inside.ticks, c.ticks)
		testing.expectf(t, answers(f.out[:]) == c.answers, "case %d: answers %s, not %s", i, answers(f.out[:]), c.answers)
		testing.expectf(t, bool(win32.IsWindow(f.hwnd)) == c.owner_alive, "case %d: the owner is alive: %v", i, !c.owner_alive)
		testing.expectf(t, returned - started < 1_000_000_000, "case %d: the pump returned without waiting for the person", i)
		if c.destroys {
			restore_keys(f.keys)
			delete(f.out)
			sync.mutex_unlock(&one_platform_at_a_time)
		} else {
			fixture_close(&f)
		}
	}
}

// The schedule of the second review: each window closes while its dialog is
// open, nine in turn, one more than a platform has windows. None stays.
@(test)
nine_windows_closed_in_turn_with_a_dialog_open_leave_no_window_behind :: proc(t: ^testing.T) {
	f: Fixture
	inside := Inside {
		at = 1,
		act = proc(inside: ^Inside) {platform.window_close(&inside.f.p, inside.other)},
	}
	if !open_with_ticks(&f, t, &inside) {return}
	defer fixture_close(&f)
	for i in 0 ..< 9 {
		w, err := platform.window_open(&f.p, {title = "platform_test dialog owner", size = TEST_SIZE})
		if !testing.expect_value(t, err, platform.Error.None) {return}
		inside.other = w
		inside.ticks = 0
		testing.expect_value(t, platform.dialog_open(&f.p, w, {id = ui.Id(70 + i), pick = .Folder}), nil)
		pump_dialog(&f)
		testing.expect_value(t, answers(f.out[:]), "[]")
	}
	testing.expect_value(t, stand_in_shown(), 9)
	testing.expect_value(t, odgx_windows(), 1) // the fixture's own
}

// destroy runs in a frame inside the dialog. Once the pump returns, no window
// of the platform is left, and a new platform in the same process registers
// its window class again and opens a window.
@(test)
destroying_the_platform_from_a_frame_inside_the_dialog_leaves_nothing_behind :: proc(t: ^testing.T) {
	f: Fixture
	inside := Inside {
		at = 2,
		act = proc(inside: ^Inside) {platform.destroy(&inside.f.p)},
	}
	if !open_with_ticks(&f, t, &inside) {return}
	testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 80, pick = .Folder}), nil)
	pump_dialog(&f)
	testing.expect_value(t, inside.ticks, 2)
	testing.expect_value(t, stand_in_shown(), 1)
	testing.expect_value(t, odgx_windows(), 0)
	testing.expect_value(t, answers(f.out[:]), "[]")

	init_err := platform.init(&f.p, {app_name = "platform_test"})
	if !testing.expect_value(t, init_err, platform.Error.None) {
		restore_keys(f.keys)
		delete(f.out)
		sync.mutex_unlock(&one_platform_at_a_time)
		return
	}
	defer fixture_close(&f)
	_, open_err := platform.window_open(&f.p, {title = "platform_test again", size = TEST_SIZE})
	testing.expect_value(t, open_err, platform.Error.None)
}

// While one dialog is asked for or open, a request from its own window and one
// from another window are both answered Busy at once, before the pump and from
// a frame inside the dialog. Only the first is shown.
@(test)
a_second_request_from_the_same_window_or_another_is_answered_busy :: proc(t: ^testing.T) {
	f: Fixture
	inside := Inside {
		at = 1,
		act = proc(inside: ^Inside) {
			inside.busy[2] = platform.dialog_open(&inside.f.p, inside.f.w, {id = 92, pick = .File})
			inside.busy[3] = platform.dialog_open(&inside.f.p, inside.other, {id = 93, pick = .File})
			stand_in_answer(.Cancelled)
		},
	}
	if !open_with_ticks(&f, t, &inside) {return}
	defer fixture_close(&f)
	other, err := platform.window_open(&f.p, {title = "platform_test other", size = TEST_SIZE})
	if !testing.expect_value(t, err, platform.Error.None) {return}
	inside.other = other
	testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 90, pick = .Folder}), nil)
	inside.busy[0] = platform.dialog_open(&f.p, f.w, {id = 90, pick = .Folder})
	inside.busy[1] = platform.dialog_open(&f.p, other, {id = 91, pick = .Folder})
	pump_dialog(&f)
	testing.expect_value(t, fmt.tprint(inside.busy), `["Busy", "Busy", "Busy", "Busy"]`)
	testing.expect_value(t, answers(f.out[:]), `["window 1: id 90 Cancelled 0 paths"]`)
	testing.expect_value(t, stand_in_shown(), 1)
}

// A class of another window procedure holds odgx's class name in this process.
// init refuses it, with a line on stderr, instead of making windows of it.
@(test)
init_fails_when_another_class_holds_the_window_class_name :: proc(t: ^testing.T) {
	sync.mutex_lock(&one_platform_at_a_time)
	defer sync.mutex_unlock(&one_platform_at_a_time)
	instance := win32.HINSTANCE(win32.GetModuleHandleW(nil))
	foreign_class := win32.WNDCLASSEXW {
		cbSize        = size_of(win32.WNDCLASSEXW),
		lpfnWndProc   = win32.DefWindowProcW,
		hInstance     = instance,
		lpszClassName = win32.L("OdgxWindow"),
	}
	if !testing.expect(t, win32.RegisterClassExW(&foreign_class) != 0, "the foreign class is registered") {return}
	p: platform.Platform
	err := platform.init(&p, {app_name = "platform_test"})
	win32.UnregisterClassW(win32.L("OdgxWindow"), instance)
	testing.expect_value(t, err, platform.Error.Init_Failed)
	if err == .None {platform.destroy(&p)}
}

// The dialog needs a single-threaded apartment. On a thread that is in a
// multithreaded one, a request is answered Failed and nothing is shown.
@(test)
a_request_on_a_thread_in_a_multithreaded_apartment_is_answered_failed :: proc(t: ^testing.T) {
	f: Fixture
	inside: Inside
	if !open_with_ticks(&f, t, &inside) {return}
	defer fixture_close(&f)
	entered := win32.CoInitializeEx(nil, .MULTITHREADED)
	if !testing.expectf(t, win32.SUCCEEDED(entered), "CoInitializeEx: 0x%08X", u32(entered)) {return}
	defer win32.CoUninitialize()
	testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 95, pick = .Folder}), ui.Dialog_Outcome.Failed)
	pump_dialog(&f)
	testing.expect_value(t, stand_in_shown(), 0)
	testing.expect_value(t, answers(f.out[:]), "[]")
}

// A person who chooses more than MAX_DIALOG_PATHS files gets the first ones.
@(test)
a_choice_of_more_than_max_dialog_paths_brings_the_first_ones :: proc(t: ^testing.T) {
	f: Fixture
	inside := Inside {
		at = 1,
		act = proc(inside: ^Inside) {stand_in_answer(.Chosen, inside.paths)},
	}
	inside.paths = make([]string, ui.MAX_DIALOG_PATHS + 1, context.temp_allocator)
	for &path, i in inside.paths {path = fmt.tprintf("C:\\chosen\\%d", i)}
	if !open_with_ticks(&f, t, &inside) {return}
	defer fixture_close(&f)
	testing.expect_value(t, platform.dialog_open(&f.p, f.w, {id = 96, pick = .Files}), nil)
	pump_dialog(&f)
	testing.expect_value(t, answers(f.out[:]), `["window 1: id 96 Chosen 1024 paths"]`)
	for item in f.out {
		answer := item.event.(ui.Dialog_Event) or_continue
		if len(answer.paths) != 1024 {continue}
		testing.expect_value(t, answer.paths[0], "C:\\chosen\\0")
		testing.expect_value(t, answer.paths[1023], "C:\\chosen\\1023")
	}
}
