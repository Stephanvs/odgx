package ui_test

import "core:mem"
import "core:strings"
import "core:testing"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

Field_App :: struct {
	field:              ui.Text_Field,
	changed, submitted: int,
	saved, killed:      int,
	take:               bool,
}

// Lilex at 10 px advances 6 px per character. The field's text starts at
// x = 16 (10 of padding around the column, 6 inside the field) and its line
// spans y = 15.5 to 28.5, centered in the 24 px field at y = 10.
field_build :: proc(cx: ^ui.Context, s: ^Field_App) {
	if ui.action(cx, Cmd.Save) {s.saved += 1}
	if ui.action(cx, Cmd.Kill) {s.killed += 1}
	if ui.v_flex(cx, {pad = ui.pad_all(10), gap = 8}) {
		sig := example_style.field(cx, &s.field, placeholder = "Search", take_focus = s.take, style = {w = ui.px(200), font = .Mono, text_size = 10})
		if sig.changed {s.changed += 1}
		if sig.submitted {s.submitted += 1}
		test_button(cx, "After")
	}
}

// x of the caret before character `n` of an ASCII text in the field.
char_x :: proc(n: int) -> f32 {
	return 16 + 6 * f32(n)
}

FIELD_Y :: 22

field_init :: proc(k: ^Keys) {
	keys_init(k, {300, 100}, {{"shift-a", .Save, ""}, {"ctrl-alt-q", .Kill, ""}})
}

@(test)
a_key_that_types_goes_to_the_focused_field_and_fires_no_binding :: proc(t: ^testing.T) {
	k: Keys
	field_init(&k)
	defer keys_destroy(&k)
	s: Field_App
	uitest.run(&k.h, &s, field_build)

	uitest.key(&k.h, "tab")
	uitest.type_text(&k.h, "Hi A")
	uitest.run(&k.h, &s, field_build)
	testing.expect_value(t, ui.text_field_string(&s.field), "Hi A")
	testing.expect_value(t, s.saved, 0)

	// AltGr arrives as Ctrl and Alt; the press that types "@" is typing.
	uitest.send(&k.h, ui.Key_Event{key = .Q, mods = {.Ctrl, .Alt}, down = true, text = "@"})
	uitest.run(&k.h, &s, field_build)
	testing.expect_value(t, ui.text_field_string(&s.field), "Hi A@")
	testing.expect_value(t, s.killed, 0)
	// The same press without text is the binding.
	uitest.key(&k.h, "ctrl-alt-q")
	uitest.run(&k.h, &s, field_build)
	testing.expect_value(t, s.killed, 1)
	testing.expect_value(t, ui.text_field_string(&s.field), "Hi A@")

	// With the button focused, shift-a is the binding.
	uitest.key(&k.h, "tab")
	uitest.key(&k.h, "shift-a")
	uitest.run(&k.h, &s, field_build)
	testing.expect_value(t, s.saved, 1)
	testing.expect_value(t, ui.text_field_string(&s.field), "Hi A@")
}

@(test)
typing_editing_keys_and_enter_reach_the_field :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	uitest.run(&h, &s, field_build)

	uitest.key(&h, "tab")
	uitest.type_text(&h, "Grüße, Welt")
	uitest.key(&h, "ctrl-backspace")
	uitest.key(&h, "ctrl-left")
	uitest.key(&h, "shift-end")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "^Grüße, |")
	testing.expect_value(t, s.submitted, 0)

	uitest.type_text(&h, "Hallo")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "Hallo|")
	testing.expect_value(t, s.submitted, 1)
	// Typed text joins the frame of the binding that follows it: the typing
	// and the deleted word change one frame, the replacement another.
	testing.expect_value(t, s.changed, 2)
}

@(test)
a_click_places_the_caret_a_drag_selects_and_a_double_click_selects_a_word :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	ui.text_field_set(&s.field, "hello world")
	uitest.run(&h, &s, field_build)

	uitest.click_at(&h, {char_x(3) + 1, FIELD_Y})
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "hel|lo world")
	field, _ := uitest.find(&h, {role = .Text_Field})
	testing.expect(t, field.focused)

	uitest.advance(&h, 600) // no double click
	uitest.click_at(&h, {char_x(11) + 20, FIELD_Y}) // past the end of the text
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "hello world|")

	uitest.advance(&h, 600)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {char_x(2), FIELD_Y}})
	uitest.pointer_move(&h, {char_x(7) + 2, FIELD_Y})
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {char_x(7) + 2, FIELD_Y}})
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "he^llo w|orld")

	uitest.advance(&h, 600)
	uitest.click_at(&h, {char_x(8) + 1, FIELD_Y})
	uitest.click_at(&h, {char_x(8) + 1, FIELD_Y})
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "hello ^world|")
}

@(test)
the_field_scrolls_to_keep_the_caret_in_view_and_shows_its_placeholder_when_empty :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	uitest.run(&h, &s, field_build)
	field, _ := uitest.find(&h, {role = .Text_Field})
	testing.expect_value(t, field.name, "Search")
	testing.expect_value(t, field.text, "Search")

	// 40 characters are 240 px; the field shows 188 px of text and keeps 2 for
	// the caret, so it scrolls by 54.
	uitest.key(&h, "tab")
	uitest.type_text(&h, strings.repeat("m", 40, context.temp_allocator))
	r := uitest.run(&h, &s, field_build)
	testing.expectf(t, abs(s.field.scroll_x - 54) < 0.01, "scroll_x %v", s.field.scroll_x)
	testing.expect_value(t, r.out.ime.caret.min.x, 202)
	label, _ := uitest.find(&h, {role = .Label, within = .Text_Field})
	testing.expectf(t, abs(label.rect.min.x - -38) < 0.01, "the text starts at %v", label.rect.min.x)

	uitest.key(&h, "home")
	r = uitest.run(&h, &s, field_build)
	testing.expect_value(t, s.field.scroll_x, 0)
	testing.expect_value(t, r.out.ime.caret.min.x, 16)

	uitest.key(&h, "ctrl-a")
	uitest.key(&h, "backspace")
	uitest.run(&h, &s, field_build)
	field, _ = uitest.find(&h, {role = .Text_Field})
	testing.expect_value(t, field.text, "Search")
	testing.expect_value(t, s.field.scroll_x, 0)
}

Two_Fields_App :: struct {
	path, query: ui.Text_Field,
}

// A field with no placeholder is named by `name`; one with both shows its
// placeholder and is named by `name`. The harness ends the test on an
// unnamed control.
@(test)
name_names_a_field_with_or_without_a_placeholder :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, s: ^Two_Fields_App) {
		if ui.v_flex(cx, {gap = 4}) {
			example_style.field(cx, &s.path, name = "Path")
			example_style.field(cx, &s.query, placeholder = "Type to search", name = "Query")
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Two_Fields_App
	uitest.run(&h, &s, build)
	path, found_path := uitest.find(&h, {role = .Text_Field, name = "Path"})
	testing.expect(t, found_path)
	testing.expect_value(t, path.text, "")
	query, found_query := uitest.find(&h, {role = .Text_Field, name = "Query"})
	testing.expect(t, found_query)
	testing.expect_value(t, query.text, "Type to search")
}

@(test)
cut_copy_and_paste_go_through_the_clipboard :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	ui.text_field_set(&s.field, "hello world")
	uitest.run(&h, &s, field_build)

	uitest.key(&h, "tab")
	uitest.key(&h, "ctrl-shift-left")
	uitest.key(&h, "ctrl-c")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, uitest.clipboard(&h), "world")
	testing.expect_value(t, marked_of(&s.field), "hello |world^")

	uitest.key(&h, "ctrl-x")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, uitest.clipboard(&h), "world")
	testing.expect_value(t, marked_of(&s.field), "hello |")

	uitest.key(&h, "home")
	uitest.key(&h, "ctrl-v")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "world|hello ")

	// Copying with nothing selected leaves the clipboard alone.
	uitest.set_clipboard(&h, "kept")
	uitest.key(&h, "ctrl-c")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, uitest.clipboard(&h), "kept")
}

@(test)
a_full_field_refuses_typing :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	ui.text_field_set(&s.field, strings.repeat("x", ui.TEXT_FIELD_CAPACITY, context.temp_allocator))
	uitest.run(&h, &s, field_build)
	uitest.key(&h, "tab")
	uitest.type_text(&h, "y")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, s.field.len, 512)
	testing.expect(t, !strings.contains(ui.text_field_string(&s.field), "y"))
	testing.expect_value(t, s.changed, 0)
}

// Rect instances in the caret's color: text_accent.
carets :: proc(h: ^uitest.Harness) -> int {
	return strings.count(uitest.dump_draw(h, context.temp_allocator), "#74ade8ff clip")
}

@(test)
the_caret_blinks_on_frame_deadlines_only_while_the_field_has_focus :: proc(t: ^testing.T) {
	f: Instant
	f.theme = example_style.one_dark()
	f.theme.metrics.hover_fade_ms = 0
	fixtures.init(&f.h, {size = {300, 100}, theme = &f.theme, frame_ms = 10})
	defer uitest.destroy(&f.h)
	s: Field_App
	r := uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, r.next, ui.Next_Frame{})
	testing.expect_value(t, carets(&f.h), 0)

	// Tab runs at 10 ms and starts the blink; its key-up frame runs at 20 ms.
	uitest.key(&f.h, "tab")
	r = uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, carets(&f.h), 1)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 540_000_000})

	uitest.advance(&f.h, 520) // the next frame runs at 550 ms: the caret is off
	r = uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, carets(&f.h), 0)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 1_070_000_000})

	// Typing restarts the blink with the caret on.
	uitest.type_text(&f.h, "a")
	r = uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, carets(&f.h), 1)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 1_090_000_000})

	// Ten seconds without a change: the caret stays on and asks for nothing.
	uitest.advance(&f.h, 10_000)
	r = uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, carets(&f.h), 1)
	testing.expect_value(t, r.next, ui.Next_Frame{})

	uitest.key(&f.h, "tab")
	r = uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, carets(&f.h), 0)
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

@(test)
take_focus_or_a_press_draws_the_field_focused_in_that_same_frame :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {300, 100})
	defer uitest.destroy(&f.h)
	s: Field_App
	uitest.run(&f.h, &s, field_build)
	s.take = true
	uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, carets(&f.h), 1)
	field, _ := uitest.find(&f.h, {role = .Text_Field})
	testing.expect(t, field.focused)

	s.take = false
	uitest.key(&f.h, "tab") // to the button
	uitest.run(&f.h, &s, field_build)
	testing.expect_value(t, carets(&f.h), 0)
	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {char_x(0), FIELD_Y}})
	uitest.run(&f.h, &s, field_build) // the press alone, with no release yet
	testing.expect_value(t, carets(&f.h), 1)
}

@(test)
an_input_method_composes_at_the_caret_and_commits :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	uitest.run(&h, &s, field_build)
	uitest.key(&h, "tab")
	uitest.type_text(&h, "é")
	r := uitest.run(&h, &s, field_build)
	focused, _ := uitest.find(&h, {role = .Text_Field})
	testing.expect_value(t, r.out.ime, ui.Ime_State{active = true, caret = {{char_x(1), 15.5}, {char_x(1) + 2, 28.5}}, selection_utf16 = {1, 1}, field = focused.id})

	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "にほ", caret = 6})
	r = uitest.run(&h, &s, field_build)
	testing.expect_value(t, ui.text_field_string(&s.field), "é")
	field, _ := uitest.find(&h, {role = .Text_Field})
	testing.expect_value(t, field.text, "éにほ")
	testing.expect_value(t, r.out.ime, ui.Ime_State{active = true, caret = {{char_x(3), 15.5}, {char_x(3) + 2, 28.5}}, selection_utf16 = {3, 3}, marked_utf16 = {1, 3}, field = focused.id})

	// A caret inside the composition, and a character outside the BMP: two UTF-16 units.
	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "𝄞日本", caret = 4})
	r = uitest.run(&h, &s, field_build)
	testing.expect_value(t, r.out.ime, ui.Ime_State{active = true, caret = {{char_x(2), 15.5}, {char_x(2) + 2, 28.5}}, selection_utf16 = {3, 3}, marked_utf16 = {1, 5}, field = focused.id})

	uitest.send(&h, ui.Ime_Event{kind = .Commit, text = "𝄞日本"})
	r = uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "é𝄞日本|")
	testing.expect_value(t, s.changed, 2)
	testing.expect_value(t, r.out.ime, ui.Ime_State{active = true, caret = {{char_x(4), 15.5}, {char_x(4) + 2, 28.5}}, selection_utf16 = {5, 5}, field = focused.id})

	// Focus leaves during a composition: the composition goes, the text stays,
	// and the input method has nothing to talk to.
	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "か", caret = 3})
	uitest.key(&h, "tab")
	r = uitest.run(&h, &s, field_build)
	testing.expect_value(t, r.out.ime, ui.Ime_State{})
	field, _ = uitest.find(&h, {role = .Text_Field})
	testing.expect_value(t, field.text, "é𝄞日本")
	testing.expect_value(t, s.field.compose_len, 0)
}

// A composition shows in place of the selection. A cancel leaves the text and
// the selection as they were; a commit replaces the selection in one step,
// which one undo takes back.
@(test)
a_composition_over_a_selection_replaces_it_only_when_it_commits :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	ui.text_field_set(&s.field, "old")
	uitest.run(&h, &s, field_build)
	uitest.key(&h, "tab")
	uitest.key(&h, "ctrl-a")
	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "に", caret = 3})
	uitest.run(&h, &s, field_build)
	field, _ := uitest.find(&h, {role = .Text_Field})
	testing.expect_value(t, field.text, "に")

	uitest.send(&h, ui.Ime_Event{kind = .Cancel})
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "^old|")

	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "新", caret = 3})
	uitest.send(&h, ui.Ime_Event{kind = .Commit, text = "新"})
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "新|")
	uitest.key(&h, "ctrl-z")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, marked_of(&s.field), "^old|")
}

@(test)
a_warm_frame_with_key_input_allocates_nothing_outside_the_frame_arena_and_the_fixed_pools :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	uitest.run(&h, &s, field_build)
	type_and_leave :: proc(h: ^uitest.Harness, s: ^Field_App) {
		uitest.key(h, "tab")
		uitest.type_text(h, "ab")
		uitest.key(h, "shift-left")
		uitest.key(h, "backspace")
		uitest.key(h, "ctrl-z")
		uitest.key(h, "ctrl-a")
		uitest.key(h, "backspace")
		uitest.key(h, "tab")
		uitest.key(h, "space")
		uitest.run(h, s, field_build)
	}
	for _ in 0 ..< 3 {type_and_leave(&h, &s)}
	before := track.total_allocation_count
	for _ in 0 ..< 5 {type_and_leave(&h, &s)}
	testing.expect_value(t, track.total_allocation_count - before, 0)
	testing.expect_value(t, ui.text_field_string(&s.field), "")
}

two_fields_build :: proc(cx: ^ui.Context, s: ^Two_Fields_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(10), gap = 8}) {
		example_style.field(cx, &s.path, placeholder = "Path")
		example_style.field(cx, &s.query, placeholder = "Query")
	}
}

// The field a press moves focus to draws the caret in that frame, and the
// field that loses focus stops drawing it in the same frame.
@(test)
a_press_on_another_field_draws_one_caret_in_the_field_that_takes_focus :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Two_Fields_App
	uitest.run(&h, &s, two_fields_build)
	uitest.key(&h, "tab")
	uitest.run(&h, &s, two_fields_build)
	testing.expect_value(t, carets(&h), 1)

	query, _ := uitest.find(&h, {role = .Text_Field, name = "Query"})
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(query)})
	uitest.run(&h, &s, two_fields_build) // the press alone, with no release yet
	testing.expect_value(t, carets(&h), 1)
	query, _ = uitest.find(&h, {role = .Text_Field, name = "Query"})
	testing.expect(t, query.focused)
}

Handover_App :: struct {
	first, second, inside: ui.Text_Field,
	dialog:                ui.Popup,
	take:                  bool,
}

// Enter in the first field opens a modal with a field of its own.
handover_build :: proc(cx: ^ui.Context, s: ^Handover_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(10), gap = 8}) {
		if example_style.field(cx, &s.first, placeholder = "First").submitted {ui.popup_open(cx, &s.dialog)}
		example_style.field(cx, &s.second, placeholder = "Second", take_focus = s.take)
	}
	if ui.modal(cx, &s.dialog, ui.Float_Window_Top_Center{}) {example_style.field(cx, &s.inside, placeholder = "Inside")}
}

// Focus moved by a request from code, or given back when a modal closes,
// draws in the frame that moves it, in one field, whichever field is built
// first. Fades are instant, so a frame that asks for another is one that
// has not drawn focus yet.
@(test)
focus_moved_from_code_or_given_back_draws_one_caret_in_the_frame_that_moves_it :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {300, 200})
	defer uitest.destroy(&f.h)
	h := &f.h
	s: Handover_App
	uitest.run(h, &s, handover_build)
	uitest.key(h, "tab")
	uitest.run(h, &s, handover_build)
	testing.expect_value(t, focused_name(h), "First")

	s.take = true
	r := uitest.run(h, &s, handover_build)
	s.take = false
	testing.expect_value(t, focused_name(h), "Second")
	testing.expect_value(t, carets(h), 1)
	testing.expect(t, !r.next.asap)

	first, _ := uitest.find(h, {role = .Text_Field, name = "First"})
	uitest.click(h, first)
	uitest.key(h, "enter")
	r = uitest.run(h, &s, handover_build)
	testing.expect_value(t, focused_name(h), "Inside")
	testing.expect_value(t, carets(h), 1)
	testing.expect(t, !r.next.asap)

	uitest.key(h, "escape")
	r = uitest.run(h, &s, handover_build)
	testing.expect_value(t, focused_name(h), "First")
	testing.expect_value(t, carets(h), 1)
	testing.expect(t, !r.next.asap)
}
