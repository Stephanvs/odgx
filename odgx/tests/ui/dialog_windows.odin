package ui_test

import "core:testing"
import "odgx:uitest"
import fixtures "odgx:tests"

// A path on any drive is absolute on Windows and arrives on that drive, in
// the Windows form: backslashes, and no `.` or `..` parts.
@(test)
a_path_on_another_drive_arrives_on_that_drive_in_windows_form :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	picker: Picker
	defer delete(picker.shown)
	uitest.run(&h, &picker, picker_build)
	click_open(&h, &picker)
	uitest.dialog_choose(&h, "Q:/first/./old/../second", "C:\\code\\canopy")
	uitest.run(&h, &picker, picker_build)
	testing.expect_value(t, picker.shown, "Chosen Q:\\first\\second;C:\\code\\canopy")
}
