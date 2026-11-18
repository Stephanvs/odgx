package ui_test

import "core:strings"
import "core:testing"
import "trellis:ui"

// A field from text in which '|' marks the caret and '^' the anchor. Without
// a '^' the anchor is the caret.
field_of :: proc(marked: string) -> (f: ui.Text_Field) {
	caret, anchor := -1, -1
	for i in 0 ..< len(marked) {
		switch marked[i] {
		case '|':
			caret = f.len
		case '^':
			anchor = f.len
		case:
			f.bytes[f.len] = marked[i]
			f.len += 1
		}
	}
	f.caret = caret
	f.anchor = anchor if anchor >= 0 else caret
	return
}

// The field's text with its caret and anchor marked as field_of reads them.
marked_of :: proc(f: ^ui.Text_Field) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..= f.len {
		if i == f.caret {strings.write_byte(&sb, '|')}
		if i == f.anchor && f.anchor != f.caret {strings.write_byte(&sb, '^')}
		if i < f.len {strings.write_byte(&sb, f.bytes[i])}
	}
	return strings.to_string(sb)
}

@(test)
each_edit_operation_leaves_the_text_caret_and_selection_it_should :: proc(t: ^testing.T) {
	Case :: struct {
		before:  string,
		action:  ui.Std,
		after:   string,
		changed: bool,
	}
	cases := [?]Case {
		{"hello|", .Move_Left, "hell|o", false},
		{"|hello", .Move_Left, "|hello", false},
		{"h^ell|o", .Move_Left, "h|ello", false},
		{"h|ell^o", .Move_Right, "hell|o", false},
		{"hé|llo", .Move_Left, "h|éllo", false},
		{"cé|x", .Move_Left, "c|éx", false},
		{"c|éx", .Move_Right, "cé|x", false},
		{"日本|語", .Move_Right, "日本語|", false},
		{"foo bar_baz|", .Move_Word_Left, "foo |bar_baz", false},
		{"|foo, bar", .Move_Word_Right, "foo|, bar", false},
		{"foo|, bar", .Move_Word_Right, "foo, bar|", false},
		{"Grüße |Welt", .Move_Word_Left, "|Grüße Welt", false},
		// e and a combining acute accent: the accent belongs to the word.
		{"|éx", .Move_Word_Right, "éx|", false},
		{"éx|", .Move_Word_Left, "|éx", false},
		{"|éx y", .Delete_Word_Forward, "| y", true},
		{"a éx|", .Delete_Word_Back, "a |", true},
		{"ab|c", .Move_Line_Start, "|abc", false},
		{"a|bc", .Move_Line_End, "abc|", false},
		{"ab|c", .Select_Left, "a|b^c", false},
		{"a|bc", .Select_Right, "a^b|c", false},
		{"x foo|", .Select_Word_Left, "x |foo^", false},
		{"x| foo", .Select_Word_Right, "x^ foo|", false},
		{"ab|c", .Select_Line_Start, "|ab^c", false},
		{"a|bc", .Select_Line_End, "a^bc|", false},
		{"a|bc", .Select_All, "^abc|", false},
		{"héllo|", .Delete_Back, "héll|", true},
		{"hé|llo", .Delete_Back, "h|llo", true},
		{"h|éllo", .Delete_Forward, "h|llo", true},
		{"h^éll|o", .Delete_Back, "h|o", true},
		{"h^éll|o", .Delete_Forward, "h|o", true},
		{"日本語|", .Delete_Back, "日本|", true},
		{"foo bar|", .Delete_Word_Back, "foo |", true},
		{"|foo bar", .Delete_Word_Forward, "| bar", true},
		{"|abc", .Delete_Back, "|abc", false},
		{"abc|", .Delete_Forward, "abc|", false},
		{"abc|", .Copy, "abc|", false},
	}
	for c in cases {
		f := field_of(c.before)
		changed := ui.text_field_edit(&f, c.action)
		testing.expectf(t, marked_of(&f) == c.after, "%q %v: %q, want %q", c.before, c.action, marked_of(&f), c.after)
		testing.expectf(t, changed == c.changed, "%q %v: changed %v", c.before, c.action, changed)
	}
}

@(test)
an_insertion_replaces_the_selection_and_drops_control_characters :: proc(t: ^testing.T) {
	Case :: struct {
		before, insert, after: string,
		changed:               bool,
	}
	cases := [?]Case {
		{"a|c", "b", "ab|c", true},
		{"a^bc|", "X", "aX|", true},
		{"|", "x\ny\tz\r", "xyz|", true},
		{"a|", "日本", "a日本|", true},
		{"a^b|", "", "a^b|", false},
		{"a|", "\n", "a|", false},
	}
	for c in cases {
		f := field_of(c.before)
		changed := ui.text_field_insert(&f, c.insert)
		testing.expectf(t, marked_of(&f) == c.after, "%q + %q: %q, want %q", c.before, c.insert, marked_of(&f), c.after)
		testing.expectf(t, changed == c.changed, "%q + %q: changed %v", c.before, c.insert, changed)
	}
}

@(test)
a_full_field_refuses_more_and_set_cuts_on_a_character_boundary :: proc(t: ^testing.T) {
	f: ui.Text_Field
	ui.text_field_set(&f, strings.repeat("é", 300, context.temp_allocator)) // 600 bytes
	testing.expect_value(t, f.len, 512)
	testing.expect_value(t, f.caret, 512)
	testing.expect_value(t, ui.text_field_string(&f), strings.repeat("é", 256, context.temp_allocator))

	testing.expect(t, !ui.text_field_insert(&f, "x"))
	testing.expect_value(t, f.len, 512)

	// One selected é leaves two bytes: room for "ab" of "abc".
	ui.text_field_edit(&f, .Select_Left)
	testing.expect(t, ui.text_field_insert(&f, "abc"))
	testing.expect_value(t, f.len, 512)
	testing.expect(t, strings.has_suffix(ui.text_field_string(&f), "éab"))
}

@(test)
undo_and_redo_walk_the_history_of_edits :: proc(t: ^testing.T) {
	f: ui.Text_Field
	ui.text_field_insert(&f, "one")
	ui.text_field_insert(&f, " two")
	ui.text_field_edit(&f, .Delete_Word_Back)
	testing.expect_value(t, marked_of(&f), "one |")

	testing.expect(t, ui.text_field_edit(&f, .Undo))
	testing.expect_value(t, marked_of(&f), "one two|")
	testing.expect(t, ui.text_field_edit(&f, .Undo))
	testing.expect_value(t, marked_of(&f), "one|")
	testing.expect(t, ui.text_field_edit(&f, .Undo))
	testing.expect_value(t, marked_of(&f), "|")
	testing.expect(t, !ui.text_field_edit(&f, .Undo))

	testing.expect(t, ui.text_field_edit(&f, .Redo))
	testing.expect_value(t, marked_of(&f), "one|")
	// An edit drops what Redo could have brought back.
	ui.text_field_insert(&f, "!")
	testing.expect_value(t, marked_of(&f), "one!|")
	testing.expect(t, !ui.text_field_edit(&f, .Redo))

	// The history holds the last eight states: seven edits can be undone.
	ui.text_field_clear(&f)
	for c in ([?]string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j"}) {ui.text_field_insert(&f, c)}
	undone := 0
	for ui.text_field_edit(&f, .Undo) {undone += 1}
	testing.expect_value(t, undone, 7)
	testing.expect_value(t, marked_of(&f), "abc|")
}

// Undo puts the caret and the selection back where they were just before the
// edit it takes back, also when they moved after the edit before that one.
@(test)
undo_puts_the_caret_and_selection_back_where_they_were_before_the_edit :: proc(t: ^testing.T) {
	f: ui.Text_Field
	ui.text_field_set(&f, "ab")
	ui.text_field_insert(&f, "c")
	ui.text_field_edit(&f, .Move_Line_Start)
	ui.text_field_insert(&f, "x")
	testing.expect_value(t, marked_of(&f), "x|abc")
	ui.text_field_edit(&f, .Undo)
	testing.expect_value(t, marked_of(&f), "|abc")

	ui.text_field_edit(&f, .Select_Line_End)
	ui.text_field_insert(&f, "y")
	testing.expect_value(t, marked_of(&f), "y|")
	ui.text_field_edit(&f, .Undo)
	testing.expect_value(t, marked_of(&f), "^abc|")
}
