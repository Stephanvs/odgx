package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

@(test)
a_frame_publishes_the_focused_field_and_the_last_text_serial_it_routed :: proc(t: ^testing.T) {
	Form :: struct {
		first, second: ui.Text_Field,
		shown:         bool,
	}
	build :: proc(cx: ^ui.Context, form: ^Form) {
		if !form.shown {return}
		if ui.v_flex(cx, {gap = 8}) {
			ui.text_field(cx, &form.first, name = "First", style = {w = ui.px(100), h = ui.px(24), font = .Mono, text_size = 10})
			ui.text_field(cx, &form.second, name = "Second", style = {w = ui.px(100), h = ui.px(24), font = .Mono, text_size = 10})
		}
	}
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	form := Form{shown = true}
	r := uitest.run(&h, &form, build)
	testing.expect_value(t, r.out.ime, ui.Ime_State{})
	first, _ := uitest.find(&h, {role = .Text_Field, name = "First"})
	second, _ := uitest.find(&h, {role = .Text_Field, name = "Second"})
	testing.expect(t, first.id != 0 && second.id != 0 && first.id != second.id)

	uitest.key(&h, "tab")
	uitest.send(&h, ui.Key_Event{key = .A, down = true, text = "a", serial = 7})
	r = uitest.run(&h, &form, build)
	testing.expect_value(t, r.out.ime.field, first.id)
	testing.expect_value(t, r.out.ime.handled_serial, 7)
	testing.expect_value(t, ui.text_field_string(&form.first), "a")

	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "か", caret = 3, serial = 8})
	r = uitest.run(&h, &form, build)
	testing.expect_value(t, r.out.ime.marked_utf16, [2]int{1, 2})
	testing.expect_value(t, r.out.ime.handled_serial, 8)
	r = uitest.run(&h, &form, build)
	testing.expect_value(t, r.out.ime.field, first.id)
	testing.expect_value(t, r.out.ime.handled_serial, 8)

	uitest.key(&h, "tab")
	r = uitest.run(&h, &form, build)
	testing.expect_value(t, r.out.ime.field, second.id)
	testing.expect_value(t, r.out.ime.handled_serial, 8)

	uitest.send(&h, ui.Text_Event{text = "b", serial = 9})
	r = uitest.run(&h, &form, build)
	testing.expect_value(t, r.out.ime.handled_serial, 9)
	// A platform that counts nothing sends 0, which lowers nothing.
	uitest.send(&h, ui.Text_Event{text = "c"})
	r = uitest.run(&h, &form, build)
	testing.expect_value(t, ui.text_field_string(&form.second), "bc")
	testing.expect_value(t, r.out.ime, ui.Ime_State{
		active = true, caret = r.out.ime.caret, selection_utf16 = {2, 2}, field = second.id, handled_serial = 9,
	})

	form.shown = false
	r = uitest.run(&h, &form, build)
	testing.expect_value(t, r.out.ime, ui.Ime_State{handled_serial = 9})
}
