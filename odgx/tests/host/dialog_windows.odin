package host_test

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "odgx:host"
import "odgx:ui"

@(private = "file")
FOLDER_DIALOG :: ui.Id(5)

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
// keep its window hidden, and it answers Failed rather than show a dialog, so
// a request that reaches it is seen and nothing appears.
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
