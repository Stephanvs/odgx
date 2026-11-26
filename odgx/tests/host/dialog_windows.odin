package host_test

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "odgx:host"
import "odgx:platform"
import "odgx:ui"

@(private = "file")
FOLDER_DIALOG :: ui.Id(5)

// What the dialog's stand-in answers with when a test chooses.
@(private = "file")
CHOSEN := []string{`C:\chosen`}

// The loop that stands in for Show in a test build (platform.Dialog_Stand_In).
// The process has one, and the tests that use it hold window_tests.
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

// A host with no script whose windows the platform keeps hidden, so its
// dialog requests reach the platform, which shows the stand-in.
@(private = "file")
init_unscripted :: proc(t: ^testing.T, h: ^host.Host) -> bool {
	init_err := host.init(h, {app_name = "host test", wait_for_hardware = true})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return false}
	h.platform_layer.desc.hidden = true
	stand_in_reset()
	return true
}

// Asks for a folder in its first frame and animates until its dialog is open.
// Each frame that runs while the dialog is open is counted, and the one
// numbered `end_at` ends the dialog: it chooses CHOSEN, or with `quit` it stops
// the host. The answer, when one comes, stops the host too.
@(private = "file")
Inside_App :: struct {
	h:          ^host.Host,
	end_at:     int,
	quit:       bool,
	asked:      bool,
	inside:     int,
	first_ns:   i64, // when the first frame inside the dialog ran
	last_ns:    i64, // when the frame that ended it ran, on the frame clock
	quit_ns:    i64, // when that frame stopped the host, on the platform's clock
	outcome:    Maybe(ui.Dialog_Outcome),
	path:       string,
}

@(private = "file")
build_inside :: proc(cx: ^ui.Context, app: ^Inside_App) {
	if answer, ok := ui.dialog_answer(cx, FOLDER_DIALOG); ok {
		app.outcome = answer.outcome
		if len(answer.paths) > 0 {app.path = strings.clone(answer.paths[0])}
		app.h.quit = true
	}
	if !app.asked {
		ui.dialog_open(cx, {id = FOLDER_DIALOG, pick = .Folder})
		app.asked = true
	}
	ui.label(cx, "inside")
	if !ui.settling(cx) && stand_in_showing() {
		app.inside += 1
		if app.inside == 1 {app.first_ns = ui.now_ns(cx)}
		if app.inside == app.end_at {
			app.last_ns = ui.now_ns(cx)
			if app.quit {
				app.quit_ns = platform.now_ns()
				app.h.quit = true
			} else {
				stand_in_answer(.Chosen, CHOSEN)
			}
		}
	}
	if app.inside < app.end_at {ui.request_frame(cx)}
}

// The window animates while its dialog is open: its frames run inside the
// dialog's loop, from the modal timer, and the answer comes in the frame after.
@(test)
frames_run_while_the_dialog_is_open :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	h: host.Host
	if !init_unscripted(t, &h) {return}
	defer host.destroy(&h)
	app := Inside_App {
		h      = &h,
		end_at = 12,
	}
	defer delete(app.path)
	_, open_err := host.open_window(&h, {title = "dialog-frames", size = {240, 120}}, &app, build_inside)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	log.infof("%d frames inside the dialog, %.1f ms apart on average", app.inside, f64(app.last_ns - app.first_ns) / 1e6 / f64(max(app.inside - 1, 1)))
	testing.expect_value(t, app.inside, 12)
	testing.expect_value(t, stand_in_shown(), 1)
	testing.expectf(t, app.outcome == ui.Dialog_Outcome.Chosen, "answered %v, not Chosen", app.outcome)
	testing.expect_value(t, app.path, `C:\chosen`)
}

// A frame inside the dialog stops the host. The dialog ends, the pump that
// showed it returns, and `run` returns without the answer being read.
@(test)
quitting_from_a_frame_inside_the_dialog_ends_the_dialog_and_the_run :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	h: host.Host
	if !init_unscripted(t, &h) {return}
	defer host.destroy(&h)
	app := Inside_App {
		h      = &h,
		end_at = 5,
		quit   = true,
	}
	defer delete(app.path)
	_, open_err := host.open_window(&h, {title = "dialog-quit", size = {240, 120}}, &app, build_inside)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	returned_ns := platform.now_ns()
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	log.infof("the quit in a frame inside the dialog to the return of run: %.3f ms", f64(returned_ns - app.quit_ns) / 1e6)
	// The stand-in would give up only after about 15 s.
	testing.expect(t, returned_ns - app.quit_ns < 1_000_000_000, "run returned without waiting for the dialog")
	testing.expect_value(t, app.inside, 5)
	testing.expect_value(t, stand_in_shown(), 1)
	testing.expect(t, !stand_in_showing(), "the dialog's loop has ended")
	testing.expectf(t, app.outcome == nil, "the run stopped before the answer was read, but it was %v", app.outcome)
}

// The window is idle while its dialog is open until another thread rings its
// waker. The frame that ring runs, inside the dialog, reads what the thread wrote.
@(private = "file")
Woken_App :: struct {
	h:           ^host.Host,
	waker:       ui.Waker,
	asked:       bool,
	inside:      int,
	ringer:      ^thread.Thread,
	value:       u32, // atomic: written by the other thread before it rings
	rung_ns:     i64, // atomic: when it rang
	read:        u32, // what the frame that the ring ran read
	read_ns:     i64,
	read_inside: bool,
	outcome:     Maybe(ui.Dialog_Outcome),
}

@(private = "file")
ring_from_another_thread :: proc(app: ^Woken_App) {
	sync.atomic_store(&app.value, 7)
	sync.atomic_store(&app.rung_ns, platform.now_ns())
	ui.wake(app.waker)
}

@(private = "file")
build_woken :: proc(cx: ^ui.Context, app: ^Woken_App) {
	if answer, ok := ui.dialog_answer(cx, FOLDER_DIALOG); ok {
		app.outcome = answer.outcome
		app.h.quit = true
	}
	if !app.asked {
		ui.dialog_open(cx, {id = FOLDER_DIALOG, pick = .Folder})
		app.asked = true
	}
	ui.label(cx, "woken")
	if !ui.settling(cx) && stand_in_showing() {
		app.inside += 1
		switch app.inside {
		case 1:
			app.ringer = thread.create_and_start_with_poly_data(app, ring_from_another_thread)
		case 2:
			app.read = sync.atomic_load(&app.value)
			app.read_ns = platform.now_ns()
			app.read_inside = stand_in_showing()
			stand_in_answer(.Cancelled)
		}
	}
	// One frame inside the dialog, and then only the ring runs one.
	if app.inside == 0 {ui.request_frame(cx)}
}

@(test)
a_wake_from_another_thread_is_served_while_the_dialog_is_open :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	h: host.Host
	if !init_unscripted(t, &h) {return}
	defer host.destroy(&h)
	app := Woken_App {
		h = &h,
	}
	w, open_err := host.open_window(&h, {title = "dialog-wake", size = {240, 120}}, &app, build_woken)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
	app.waker = host.waker(&h, w)

	run_err := host.run(&h)
	if app.ringer != nil {
		thread.join(app.ringer)
		thread.destroy(app.ringer)
	}
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	log.infof("the ring ran its frame inside the dialog %.2f ms after it rang", f64(app.read_ns - sync.atomic_load(&app.rung_ns)) / 1e6)
	testing.expect_value(t, app.inside, 2)
	testing.expect_value(t, app.read, 7)
	testing.expect(t, app.read_inside, "the frame the ring ran was inside the dialog")
	testing.expectf(t, app.outcome == ui.Dialog_Outcome.Cancelled, "answered %v, not Cancelled", app.outcome)
	testing.expect_value(t, stand_in_shown(), 1)
}

// Asks for a folder in its first frame and keeps the answer. With
// `quit_after`, it runs that many frames and then stops the host itself.
@(private = "file")
Asker :: struct {
	h:          ^host.Host,
	quit_after: int,
	frames:     int,
	asked:      bool,
	outcome:    Maybe(ui.Dialog_Outcome),
	path:       string,
}

@(private = "file")
build_asker :: proc(cx: ^ui.Context, app: ^Asker) {
	if answer, ok := ui.dialog_answer(cx, FOLDER_DIALOG); ok {
		app.outcome = answer.outcome
		if len(answer.paths) > 0 {app.path = strings.clone(answer.paths[0])}
	}
	if !app.asked {
		ui.dialog_open(cx, {id = FOLDER_DIALOG, pick = .Folder})
		app.asked = true
	}
	ui.label(cx, "asker")
	if ui.settling(cx) || app.quit_after == 0 {return}
	app.frames += 1
	if app.frames >= app.quit_after {
		app.h.quit = true
	} else {
		ui.request_frame(cx)
	}
}

// A script of comments only still makes the run scripted, so the request
// waits for the script and never reaches the platform. ODGX_HIDDEN is unset,
// so the host itself must see the run as scripted. The platform is told to
// keep its window hidden, and a request that reached it would show the
// stand-in for the dialog, so it is seen and nothing appears.
@(test)
a_script_of_comments_only_keeps_a_dialog_request_from_the_platform :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "dialog-comments", "# nothing but a comment\n") {return}
	defer script_env_clear()
	os.unset_env("ODGX_HIDDEN")

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	h.platform_layer.desc.hidden = true
	stand_in_reset()
	app := Asker {
		h          = &h,
		quit_after = 10,
	}
	defer delete(app.path)
	_, open_err := host.open_window(&h, {title = "dialog-comments", size = {240, 120}}, &app, build_asker)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, app.frames, 10)
	testing.expectf(t, app.outcome == nil, "the request still waits for the script, but was answered %v", app.outcome)
	testing.expect_value(t, stand_in_shown(), 0)
}

@(private = "file")
SECOND_DIALOG :: ui.Id(6)

// The first window asks for a folder and opens a second window, which asks for
// one too. Once the second has its answer, the first one's dialog is cancelled:
// from a frame inside the stand-in, or by the script.
@(private = "file")
Two_Askers :: struct {
	h:       ^host.Host,
	asked:   [2]bool,
	answers: [2]Maybe(ui.Dialog_Outcome),
}

@(private = "file")
build_first_asker :: proc(cx: ^ui.Context, app: ^Two_Askers) {
	if answer, ok := ui.dialog_answer(cx, FOLDER_DIALOG); ok {
		app.answers[0] = answer.outcome
		app.h.quit = true
	}
	if !app.asked[0] {
		ui.dialog_open(cx, {id = FOLDER_DIALOG, pick = .Folder})
		ui.open_window(cx, {title = "dialog-second", size = {240, 120}}, app, build_second_asker)
		app.asked[0] = true
	}
	ui.label(cx, "first")
	if !ui.settling(cx) && stand_in_showing() && app.answers[1] != nil {stand_in_answer(.Cancelled)}
	if app.answers[0] == nil {ui.request_frame(cx)}
}

@(private = "file")
build_second_asker :: proc(cx: ^ui.Context, app: ^Two_Askers) {
	if answer, ok := ui.dialog_answer(cx, SECOND_DIALOG); ok {app.answers[1] = answer.outcome}
	if !app.asked[1] {
		ui.dialog_open(cx, {id = SECOND_DIALOG, pick = .Folder})
		app.asked[1] = true
	}
	ui.label(cx, "second")
}

// One dialog request is open per host. While the first window's waits, the
// second window's is answered Busy, whether the platform would show the dialog
// or a script would answer it: both runs get the same answers.
@(test)
a_second_window_asking_while_a_request_is_open_is_answered_busy_with_or_without_a_script :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	for with_script in ([]bool{false, true}) {
		if with_script {
			if !script_env(t, "dialog-two-windows", "wait 300\ndialog-cancel\nwait 50\nquit\n") {return}
		}
		h: host.Host
		init_err := host.init(&h, {app_name = "host test", wait_for_hardware = true})
		if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {
			script_env_clear()
			return
		}
		h.platform_layer.desc.hidden = true
		stand_in_reset()
		app := Two_Askers {
			h = &h,
		}
		_, open_err := host.open_window(&h, {title = "dialog-first", size = {240, 120}}, &app, build_first_asker)
		run_err: host.Error
		if testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {run_err = host.run(&h)}
		host.destroy(&h)
		script_env_clear()
		testing.expectf(t, run_err == nil, "host.run: %v", run_err)
		testing.expect_value(t, fmt.tprint(app.answers), `["Cancelled", "Busy"]`)
		testing.expect_value(t, stand_in_shown(), 0 if with_script else 1)
	}
}

// The script's `dialog` command with a relative path answers with that path
// made absolute against the working directory, as the OS's dialog would give it.
@(test)
a_script_answers_a_dialog_with_a_relative_path_made_absolute :: proc(t: ^testing.T) {
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "dialog-relative", "wait 50\ndialog build\\host-test\\chosen\nwait 50\nquit\n") {return}
	defer script_env_clear()

	h: host.Host
	init_err := host.init(&h, {app_name = "host test"})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
	defer host.destroy(&h)
	app := Asker {
		h = &h,
	}
	defer delete(app.path)
	_, open_err := host.open_window(&h, {title = "dialog-relative", size = {240, 120}}, &app, build_asker)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}

	run_err := host.run(&h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	working, _ := os.get_working_directory(context.temp_allocator)
	testing.expectf(t, app.outcome == ui.Dialog_Outcome.Chosen, "answered %v, not Chosen", app.outcome)
	testing.expect_value(t, app.path, fmt.tprintf("%s\\build\\host-test\\chosen", working))
}
