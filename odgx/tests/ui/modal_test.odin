package ui_test

import "core:strings"
import "core:testing"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

Modal_App :: struct {
	dialog:     ui.Popup,
	name, note: ui.Text_Field,
	below:      int,
	done:       int,
}

// The dialog at (72, 48) has 4 px of padding around two 24 px fields
// and a 22 px button, with no gaps.
modal_build :: proc(cx: ^ui.Context, s: ^Modal_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(10), gap = 6}) {
		if test_button(cx, "Open").clicked {ui.popup_open(cx, &s.dialog)}
		if test_button(cx, "Below").clicked {s.below += 1}
	}
	if ui.modal(cx, &s.dialog, ui.Float_At_Point{{72, 48}}, {bg = {10, 20, 30, 90}}, {w = ui.px(200), dir = .Column, pad = ui.pad_all(4)}) {
		example_style.field(cx, &s.name, placeholder = "Name")
		example_style.field(cx, &s.note, placeholder = "Note")
		if test_button(cx, "Done").clicked {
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
	testing.expect_value(t, dialog.rect, ui.Rect{{72, 48}, {272, 126}})
	testing.expect(t, strings.contains(uitest.dump_draw(h, context.temp_allocator), "#0a141e5a"))
	testing.expect_value(t, carets(h), 1)
	testing.expect(t, !r.next.asap, "the frame that opens the modal draws its autofocus")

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
	fixtures.init(&h, {size = {400, 300}})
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
	fixtures.init(&h, {size = {400, 300}})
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

Notice_App :: struct {
	dialog: ui.Popup,
	field:  ui.Text_Field,
}

// Enter in the field opens a modal that holds nothing to focus.
notice_build :: proc(cx: ^ui.Context, s: ^Notice_App) {
	if example_style.field(cx, &s.field, placeholder = "Field").submitted {ui.popup_open(cx, &s.dialog)}
	if ui.modal(cx, &s.dialog, ui.Float_Window_Top_Center{}) {ui.label(cx, "Saved")}
}

@(test)
a_modal_with_nothing_to_focus_takes_the_keys_from_the_field_below :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Notice_App
	uitest.run(&h, &s, notice_build)
	uitest.key(&h, "tab")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, notice_build)
	testing.expect(t, ui.popup_is_open(s.dialog))

	uitest.type_text(&h, "x")
	uitest.run(&h, &s, notice_build)
	testing.expect_value(t, ui.text_field_string(&s.field), "")
	testing.expect_value(t, carets(&h), 0)

	uitest.key(&h, "escape")
	uitest.run(&h, &s, notice_build)
	testing.expect(t, !ui.popup_is_open(s.dialog))
	testing.expect_value(t, focused_name(&h), "Field")
}

Stacked_App :: struct {
	lower, upper:       ui.Popup,
	field, lower_field: ui.Text_Field,
}

// Enter in the field opens two modals side by side in one layer; the one
// built last is on top.
stacked_build :: proc(cx: ^ui.Context, s: ^Stacked_App) {
	if example_style.field(cx, &s.field, placeholder = "Field").submitted {
		ui.popup_open(cx, &s.lower)
		ui.popup_open(cx, &s.upper)
	}
	if ui.modal(cx, &s.lower, ui.Float_Window_Top_Center{}) {example_style.field(cx, &s.lower_field, placeholder = "Lower")}
	if ui.modal(cx, &s.upper, ui.Float_Window_Top_Center{}) {test_button(cx, "Upper")}
}

@(test)
closing_the_upper_of_two_modals_gives_focus_to_the_lower_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Stacked_App
	uitest.run(&h, &s, stacked_build)
	uitest.key(&h, "tab")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, stacked_build)
	testing.expect_value(t, focused_name(&h), "Upper")

	uitest.key(&h, "escape")
	uitest.run(&h, &s, stacked_build)
	testing.expect(t, ui.popup_is_open(s.lower) && !ui.popup_is_open(s.upper))
	testing.expect_value(t, focused_name(&h), "Lower")
	uitest.type_text(&h, "x")
	uitest.run(&h, &s, stacked_build)
	testing.expect_value(t, ui.text_field_string(&s.field), "")
	testing.expect_value(t, ui.text_field_string(&s.lower_field), "x")
}

Vanishing_App :: struct {
	dialog:      Modal_App,
	opener:      ui.Text_Field,
	hide_opener: bool,
}

// Enter in the opener opens Modal_App's dialog and removes the opener.
vanishing_build :: proc(cx: ^ui.Context, s: ^Vanishing_App) {
	if !s.hide_opener && example_style.field(cx, &s.opener, placeholder = "Opener").submitted {
		ui.popup_open(cx, &s.dialog.dialog)
		s.hide_opener = true
	}
	if ui.modal(cx, &s.dialog.dialog, ui.Float_Window_Top_Center{}, style = {w = ui.px(200)}) {example_style.field(cx, &s.dialog.name, placeholder = "Name")}
}

// Focus does not stay on an id that nothing has: a box that comes back later
// does not come back focused.
@(test)
closing_a_modal_whose_opener_is_gone_leaves_nothing_focused :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Vanishing_App
	uitest.run(&h, &s, vanishing_build)
	uitest.key(&h, "tab")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, vanishing_build)
	testing.expect_value(t, focused_name(&h), "Name")

	uitest.key(&h, "escape")
	uitest.run(&h, &s, vanishing_build)
	testing.expect(t, !ui.popup_is_open(s.dialog.dialog))
	s.hide_opener = false
	uitest.run(&h, &s, vanishing_build)
	testing.expect_value(t, focused_name(&h), "")
}

@(test)
closing_a_modal_opened_with_nothing_focused_leaves_nothing_focused :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Modal_App
	s.dialog = ui.Popup_Open{}
	uitest.run(&h, &s, modal_build)
	uitest.key(&h, "tab")
	uitest.run(&h, &s, modal_build)
	testing.expect_value(t, focused_name(&h), "Name")

	uitest.key(&h, "escape")
	uitest.run(&h, &s, modal_build)
	testing.expect(t, !ui.popup_is_open(s.dialog))
	s.dialog = ui.Popup_Open{}
	uitest.run(&h, &s, modal_build)
	testing.expect_value(t, focused_name(&h), "")
}

Scrolled_Modal_App :: struct {
	dialog: ui.Popup,
	list:   ui.List_State,
}

// A button above a 240 px list of 100 rows; the button opens a modal.
scrolled_modal_build :: proc(cx: ^ui.Context, s: ^Scrolled_Modal_App) {
	if ui.v_flex(cx) {
		if test_button(cx, "Open").clicked {ui.popup_open(cx, &s.dialog)}
		if ui.uniform_list(cx, &s.list, 100, row_height = 24, style = {w = ui.px(200), h = ui.px(240)}) {
			for row in s.list.visible.first ..< s.list.visible.end {
				if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
			}
		}
	}
	if ui.modal(cx, &s.dialog, ui.Float_Window_Top_Center{}) {ui.label(cx, "Modal")}
}

@(test)
a_run_of_scrolls_ends_at_a_modal_that_opens_over_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Scrolled_Modal_App
	uitest.run(&h, &s, scrolled_modal_build)
	uitest.scroll(&h, {100, 100}, {0, 24})
	uitest.run(&h, &s, scrolled_modal_build)
	testing.expect_value(t, s.list.top_row, 1)

	uitest.key(&h, "tab")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, scrolled_modal_build)
	testing.expect(t, ui.popup_is_open(s.dialog))
	uitest.scroll(&h, {100, 100}, {0, 24})
	uitest.run(&h, &s, scrolled_modal_build)
	testing.expect_value(t, s.list.top_row, 1)
}

// A modal opened by setting the application's state has no autofocus frame,
// so focus stays on the button below it. Tab still goes into the modal.
@(test)
tab_from_below_an_open_modal_goes_into_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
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
