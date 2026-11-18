package ui_test

import "core:strings"
import "core:testing"
import "trellis:ui"
import "trellis:uitest"

Modal_App :: struct {
	dialog:     ui.Popup,
	name, note: ui.Text_Field,
	below:      int,
	done:       int,
}

// The dialog is 200 px wide and 86 tall: 4 of padding, two 24 px fields, a
// 22 px button, and two 4 px gaps. In a 400 x 300 window it sits at x = 100
// and y = (300 - 86) / 5.
modal_build :: proc(cx: ^ui.Context, s: ^Modal_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(10), gap = 6}) {
		if ui.button(cx, "Open").clicked {ui.popup_open(cx, &s.dialog)}
		if ui.button(cx, "Below").clicked {s.below += 1}
	}
	if ui.modal(cx, &s.dialog, {w = ui.px(200)}) {
		ui.text_field(cx, &s.name, placeholder = "Name")
		ui.text_field(cx, &s.note, placeholder = "Note")
		if ui.button(cx, "Done").clicked {
			s.done += 1
			ui.popup_close(cx, &s.dialog)
		}
	}
}

// The name of the focused box, or "" when nothing has focus.
focused_name :: proc(h: ^uitest.Harness) -> string {
	for n in uitest.find_all(h, {}) {
		if n.focused {return n.name}
	}
	return ""
}

@(test)
a_modal_focuses_its_first_field_traps_tab_and_gives_focus_back_on_escape :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {400, 300})
	defer uitest.destroy(&f.h)
	h := &f.h
	s: Modal_App
	uitest.run(h, &s, modal_build)
	uitest.key(h, "tab")
	uitest.run(h, &s, modal_build)
	uitest.send(h, ui.Key_Event{key = .Enter, down = true})
	r := uitest.run(h, &s, modal_build)
	testing.expect(t, ui.popup_is_open(s.dialog))
	testing.expect_value(t, focused_name(h), "Name")
	dialog, _ := uitest.find(h, {role = .Dialog})
	testing.expect_value(t, dialog.rect, ui.Rect{{100, 42.8}, {300, 128.8}})
	testing.expect_value(t, carets(h), 0)
	testing.expect(t, r.next.asap, "autofocus asks for the frame that draws it")
	r = uitest.run(h, &s, modal_build)
	testing.expect_value(t, carets(h), 1)
	testing.expect(t, !r.next.asap)

	got: [dynamic]string
	got.allocator = context.temp_allocator
	for chord in ([?]string{"tab", "tab", "tab", "shift-tab"}) {
		uitest.key(h, chord)
		uitest.run(h, &s, modal_build)
		append(&got, focused_name(h))
	}
	testing.expect_value(t, strings.join(got[:], " ", context.temp_allocator), "Note Done Name Done")

	uitest.key(h, "escape")
	uitest.run(h, &s, modal_build)
	testing.expect(t, !ui.popup_is_open(s.dialog))
	_, built := uitest.find(h, {role = .Dialog})
	testing.expect(t, !built)
	testing.expect_value(t, focused_name(h), "Open")
}

@(test)
a_press_on_the_scrim_closes_the_modal_and_reaches_nothing_below :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Modal_App
	uitest.run(&h, &s, modal_build)
	open, _ := uitest.find(&h, {role = .Button, name = "Open"})
	below, _ := uitest.find(&h, {role = .Button, name = "Below"})
	uitest.click(&h, open)
	uitest.run(&h, &s, modal_build)
	testing.expect(t, ui.popup_is_open(s.dialog))

	// The dialog's own padding blocks the press too.
	dialog, _ := uitest.find(&h, {role = .Dialog})
	uitest.click_at(&h, dialog.rect.min + {2, 2})
	uitest.run(&h, &s, modal_build)
	testing.expect(t, ui.popup_is_open(s.dialog))

	uitest.click(&h, below)
	uitest.run(&h, &s, modal_build)
	testing.expect(t, !ui.popup_is_open(s.dialog))
	testing.expect_value(t, s.below, 0)
	testing.expect_value(t, focused_name(&h), "Open")

	uitest.click(&h, below)
	uitest.run(&h, &s, modal_build)
	testing.expect_value(t, s.below, 1)
}

@(test)
a_click_inside_the_modal_reaches_its_button :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Modal_App
	s.dialog = ui.Popup_Open{}
	uitest.run(&h, &s, modal_build)
	done, found := uitest.find(&h, {role = .Button, name = "Done", within = .Dialog})
	testing.expect(t, found)
	uitest.click(&h, done)
	uitest.run(&h, &s, modal_build)
	testing.expect_value(t, s.done, 1)
	testing.expect(t, !ui.popup_is_open(s.dialog))
}

// A modal opened by setting the application's state has no autofocus frame,
// so focus stays on the button below it. Tab still goes into the modal.
@(test)
tab_from_below_an_open_modal_goes_into_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Modal_App
	uitest.run(&h, &s, modal_build)
	uitest.key(&h, "tab")
	uitest.run(&h, &s, modal_build)
	testing.expect_value(t, focused_name(&h), "Open")

	s.dialog = ui.Popup_Open{}
	uitest.run(&h, &s, modal_build)
	testing.expect_value(t, focused_name(&h), "Open")
	uitest.key(&h, "tab")
	uitest.run(&h, &s, modal_build)
	testing.expect_value(t, focused_name(&h), "Name")
}
