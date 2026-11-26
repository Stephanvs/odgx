package ui_test

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

@(private)
FOLDER_DIALOG :: ui.Id(7)

// A window with a button that asks for a folder and a label that shows the
// last answer, the way an application uses the request and its answer.
@(private)
Picker :: struct {
	shown:   string,
	answers: int,
}

@(private)
picker_build :: proc(cx: ^ui.Context, picker: ^Picker) {
	if answer, ok := ui.dialog_answer(cx, FOLDER_DIALOG); ok {
		delete(picker.shown)
		picker.shown = fmt.aprintf("%v %s", answer.outcome, strings.join(answer.paths, ";", context.temp_allocator))
		picker.answers += 1
	}
	open: ui.Signal
	if ui.button(cx, "Open Folder", &open) {ui.label(cx, "Open Folder")}
	if open.clicked {
		ui.dialog_open(cx, {id = FOLDER_DIALOG, pick = .Folder, title = "Open Folder", start = "C:\\start"})
	}
	ui.label(cx, picker.shown)
}

@(private)
click_open :: proc(h: ^uitest.Harness, picker: ^Picker) {
	button, found := uitest.find(h, {role = .Button, name = "Open Folder"})
	ensure(found)
	uitest.click(h, button)
	uitest.run(h, picker, picker_build)
}

// The names joined with this system's separator under the working directory,
// or under the root of its volume when `rooted` is set: `C:\code\canopy` on
// Windows and `/code/canopy` elsewhere. Nothing needs to exist there.
@(private = "file")
system_path :: proc(rooted: bool, names: ..string) -> string {
	working, err := os.get_working_directory(context.temp_allocator)
	ensure(err == nil, "the working directory cannot be read")
	base := os.volume_name(working) if rooted else working
	return strings.join({base, strings.join(names, os.Path_Separator_String, context.temp_allocator)}, os.Path_Separator_String, context.temp_allocator)
}

@(test)
a_folder_request_is_answered_in_a_later_frame :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	click_open(&h, &picker)

	request, open := uitest.dialog_request(&h)
	testing.expect(t, open)
	testing.expect_value(t, request.id, FOLDER_DIALOG)
	testing.expect_value(t, request.pick, ui.Dialog_Pick.Folder)
	testing.expect_value(t, request.title, "Open Folder")
	testing.expect_value(t, request.start, "C:\\start")
	testing.expect_value(t, picker.answers, 0)

	chosen := system_path(true, "code", "canopy")
	uitest.dialog_choose(&h, chosen)
	uitest.run(&h, &picker, picker_build)
	_, still_open := uitest.dialog_request(&h)
	testing.expect(t, !still_open)
	testing.expect_value(t, picker.answers, 1)
	label, _ := uitest.find(&h, {role = .Label, contains = "Chosen"})
	testing.expect_value(t, label.text, fmt.tprintf("Chosen %s", chosen))
}

@(test)
a_cancelled_request_carries_no_paths :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	click_open(&h, &picker)
	uitest.dialog_cancel(&h)
	uitest.run(&h, &picker, picker_build)
	testing.expect_value(t, picker.answers, 1)
	testing.expect_value(t, picker.shown, "Cancelled ")
}

@(test)
a_second_request_while_one_is_open_is_answered_busy :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	click_open(&h, &picker)
	click_open(&h, &picker)
	testing.expect_value(t, picker.answers, 1)
	testing.expect_value(t, picker.shown, "Busy ")

	// The first request still waits, and its answer still arrives.
	request, open := uitest.dialog_request(&h)
	testing.expect(t, open)
	testing.expect_value(t, request.id, FOLDER_DIALOG)
	first := system_path(true, "first")
	uitest.dialog_choose(&h, first)
	uitest.run(&h, &picker, picker_build)
	testing.expect_value(t, picker.answers, 2)
	testing.expect_value(t, picker.shown, fmt.tprintf("Chosen %s", first))
}

// A test that chooses a relative path gets it absolute, as the OS's dialog
// would give it: joined to the working directory.
@(test)
a_relative_path_chosen_in_a_test_arrives_absolute :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	click_open(&h, &picker)
	uitest.dialog_choose(&h, strings.join({"repo", "sub"}, os.Path_Separator_String, context.temp_allocator))
	uitest.run(&h, &picker, picker_build)
	testing.expect_value(t, picker.shown, fmt.tprintf("Chosen %s", system_path(false, "repo", "sub")))
}

// A chosen path arrives cleaned of `.` and `..`, whether it is absolute or
// relative, and nothing asks the disk whether it exists.
@(test)
a_chosen_path_arrives_without_dot_parts :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	click_open(&h, &picker)
	rooted := system_path(true, "no such folder", ".", "old", "..", "canopy")
	relative := strings.join({".", "repo", "..", "sub"}, os.Path_Separator_String, context.temp_allocator)
	uitest.dialog_choose(&h, rooted, relative)
	uitest.run(&h, &picker, picker_build)
	expected := fmt.tprintf("Chosen %s;%s", system_path(true, "no such folder", "canopy"), system_path(false, "sub"))
	testing.expect_value(t, picker.shown, expected)
}

// A test that chooses more than MAX_DIALOG_PATHS paths gets the first ones,
// as the platform gives them.
@(test)
a_choice_of_more_than_max_dialog_paths_arrives_with_the_first_ones :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	click_open(&h, &picker)
	paths := make([]string, ui.MAX_DIALOG_PATHS + 1, context.temp_allocator)
	for &path, i in paths {path = system_path(true, "chosen", fmt.tprint(i))}
	uitest.dialog_choose(&h, ..paths)
	uitest.run(&h, &picker, picker_build)
	chosen := strings.split(strings.trim_prefix(picker.shown, "Chosen "), ";", context.temp_allocator)
	testing.expect_value(t, len(chosen), 1024)
	testing.expect_value(t, chosen[0], system_path(true, "chosen", "0"))
	testing.expect_value(t, chosen[len(chosen) - 1], system_path(true, "chosen", "1023"))
}

@(test)
an_answer_for_another_request_is_not_read_as_this_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	uitest.send(&h, ui.Dialog_Event{id = ui.Id(99), outcome = .Chosen, paths = {"E:\\other"}})
	uitest.run(&h, &picker, picker_build)
	testing.expect_value(t, picker.answers, 0)
	testing.expect_value(t, picker.shown, "")
}
