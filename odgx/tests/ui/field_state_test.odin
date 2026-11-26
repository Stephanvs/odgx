package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

@(test)
disabling_an_editor_cancels_input_addressed_to_its_previous_frame :: proc(t: ^testing.T) {
	Editor :: struct {
		field: ui.Text_Field,
		disabled: bool,
		clicks, changes, submits: int,
	}
	INK :: ui.Color{31, 107, 83, 255}
	build :: proc(cx: ^ui.Context, editor: ^Editor) {
		s := ui.text_field(cx, &editor.field, name = "Title", take_focus = true, disabled = editor.disabled,
		                  style = {w = ui.px(100), h = ui.px(24), font = .Mono, text_size = 10, text_color = INK})
		if s.clicked {editor.clicks += 1}
		if s.changed {editor.changes += 1}
		if s.submitted {editor.submits += 1}
		button: ui.Signal
		ui.button(cx, "Next", &button)
	}
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	editor: Editor
	ui.text_field_set(&editor.field, "kept")
	uitest.run(&h, &editor, build)
	node, _ := uitest.find(&h, {role = .Text_Field})
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {50, 8}})
	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "x", caret = 1})
	typing := uitest.run(&h, &editor, build)
	testing.expect_value(t, typing.out.ime.marked_utf16, [2]int{4, 5})

	// Each event was routed against an enabled, focused field.
	for e in ([?]ui.Event{
		ui.Ime_Event{kind = .Commit, text = "commit"},
		ui.Text_Event{text = "typed"},
		ui.Key_Event{key = .Backspace, down = true},
		ui.Key_Event{key = .Enter, down = true},
		ui.Clipboard_Event{target = node.id, text = "pasted"},
	}) {
		editor.disabled = true
		uitest.send(&h, e)
		r := uitest.run(&h, &editor, build)
		testing.expect_value(t, r.out.ime, ui.Ime_State{})
		node, _ = uitest.find(&h, {role = .Text_Field})
		testing.expect(t, node.disabled && !node.focused)
		testing.expect_value(t, node.text, "kept")
		testing.expect_value(t, ui.text_field_string(&editor.field), "kept")
		editor.disabled = false
		uitest.run(&h, &editor, build)
	}
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {50, 8}})
	uitest.run(&h, &editor, build)
	testing.expect_value(t, editor.clicks, 0)
	testing.expect_value(t, editor.changes, 0)
	testing.expect_value(t, editor.submits, 0)
	editor.disabled = true
	r := uitest.run(&h, &editor, build)
	glyphs := 0
	for inst in r.draw.instances {
		if inst.kind == .Glyph && inst.color == INK {glyphs += 1}
	}
	testing.expect_value(t, glyphs, 4)
	uitest.key(&h, "tab")
	uitest.run(&h, &editor, build)
	next, _ := uitest.find(&h, {role = .Button, name = "Next"})
	testing.expect(t, next.focused)
}

@(test)
caret_width_controls_the_painted_caret_and_the_active_ime_rect :: proc(t: ^testing.T) {
	Editor :: struct {field: ui.Text_Field, width: f32}
	CARET :: ui.Color{201, 71, 199, 255}
	build :: proc(cx: ^ui.Context, editor: ^Editor) {
		ui.text_field(cx, &editor.field, name = "Title", take_focus = true,
		              style = {w = ui.px(100), h = ui.px(24), font = .Mono, text_size = 10},
		              paint = {caret = CARET, caret_width = editor.width})
	}
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	editor := Editor{width = 5}
	ui.text_field_set(&editor.field, "ab")
	uitest.run(&h, &editor, build)
	field, _ := uitest.find(&h, {role = .Text_Field})
	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "x", caret = 1})
	for width in ([2]f32{5, 0}) {
		editor.width = width
		r := uitest.run(&h, &editor, build)
		testing.expect_value(t, r.out.ime, ui.Ime_State{
			active = true, caret = {{18, 0}, {18 + width, 13}}, selection_utf16 = {3, 3}, marked_utf16 = {2, 3}, field = field.id,
		})
		carets := 0
		for inst in r.draw.instances {
			if inst.color != CARET {continue}
			testing.expect_value(t, inst.rect, [4]f32{18, 0, 23, 13})
			carets += 1
		}
		testing.expect_value(t, carets, 1 if width == 5 else 0)
		if width == 0 {testing.expect_value(t, r.next.deadline_ns, 0)}
	}
}
