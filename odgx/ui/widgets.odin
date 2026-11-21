package ui

import "base:runtime"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "odgx:text"

// Built-in widgets. Each is written against the same procedures an application
// uses (open a box, interact, label, action), plus a Decoration where paint
// needs to know more than the style. An application's own widgets are built
// the same way.

// ---------------------------------------------------------------------------
// Icons. An icon is a glyph: one codepoint of a face in the Icons font stack,
// shaped and rasterized like text, tinted by text_color, crisp at every scale.
// No SVG rasterizer is needed.
//
// The framework ships no icon set. Which icons an application uses is part of
// its visual identity, so the application adds its own icon font (host.Desc
// .icon_font, or text.font_set_add_face on the Icons stack) and names its own
// codepoints:
//
//     ICON_FUNCTION :: ui.Icon(0xE1A4)
// ---------------------------------------------------------------------------

Icon :: distinct rune // a codepoint in the Icons font stack

ICON_NONE :: Icon(0)

// ---------------------------------------------------------------------------
// Buttons.
// ---------------------------------------------------------------------------

// Opens one named button. The root uses the supplied style verbatim. Its
// children can read the signal immediately and paint their own state looks.
@(deferred_in_out = _button_end)
button :: proc(
	cx: ^Context,
	name: string,
	signal: ^Signal,
	style := Style{},
	disabled := false,
	take_focus := false,
	id: Id_Source = nil,
	loc := #caller_location,
) -> bool {
	return open_control(cx, .Button, name, signal, style, disabled, take_focus, id, loc) != nil
}

@(private)
_button_end :: proc(cx: ^Context, _: string, _: ^Signal, _: Style, _: bool, _: bool, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// ---------------------------------------------------------------------------
// Text fields.
// ---------------------------------------------------------------------------

TEXT_FIELD_CAPACITY :: 512
TEXT_FIELD_UNDO :: 8

Text_Snapshot :: struct {
	bytes:  [TEXT_FIELD_CAPACITY]u8,
	len:    int,
	caret:  int,
	anchor: int,
}

// A single-line field's state, owned by the application. The zero value is an
// empty field. Fixed capacity: no allocator, nothing to destroy, safe to copy.
// The framework writes it only inside the text_field call that receives it.
Text_Field :: struct {
	bytes:         [TEXT_FIELD_CAPACITY]u8,
	len:           int,
	caret:         int, // byte offset, always on a UTF-8 boundary
	anchor:        int, // selection = [min(caret, anchor), max(caret, anchor))
	compose:       [64]u8, // IME composition, drawn in place of the selection, not yet in `bytes`
	compose_len:   int,
	compose_caret: int,
	scroll_x:      f32, // keeps the caret visible in a narrow field
	undo:          [TEXT_FIELD_UNDO]Text_Snapshot,
	undo_len:      int,
	undo_at:       int,
}

Field_Signal :: struct {
	using signal: Signal,
	changed:      bool, // the text changed this frame
	submitted:    bool, // Std.Confirm (Enter) while focused
}

// A single-line text field (role Text_Field). Its accessible name is `name`,
// or the placeholder when `name` is empty; a field with neither is an
// Unnamed_Control finding.
// While focused it declares the TextInput context, receives coalesced text and
// IME composition, and handles the editing actions, clipboard included:
// Copy and Cut emit Clipboard_Write; Paste emits Clipboard_Read and inserts
// when the Clipboard_Event arrives. It publishes its caret rect for the IME.
// take_focus = true moves focus here this frame, outranking a modal's autofocus
// and an overlay's focus restore.
//
// The pointer: a press places the caret (Shift extends the selection), a drag
// selects, and a double click selects the word under it. The field scrolls
// sideways to keep the caret in view. The caret blinks on frame deadlines
// (Next_Frame.deadline_ns) while the field has focus, restarting at every
// change, and stays on after theme.metrics.caret_blink_timeout_ms without
// one. The frame that takes focus already draws as focused.
//
// Paint for the editable text. Widths are logical pixels. A zero width
// hides that mark without changing selection or IME behavior.
Field_Paint :: struct {
	placeholder, selection, caret, composition: Color,
	caret_width, underline_width: f32,
}

// Edits the application's UTF-8 buffer and returns the input consumed this frame.
// The caller sets the field's geometry, typography, and edit decorations.
text_field :: proc(
	cx: ^Context,
	f: ^Text_Field,
	placeholder := "",
	name := "",
	take_focus := false,
	style := Style{},
	paint := Field_Paint{},
	id: Id_Source = nil,
	loc := #caller_location,
) -> Field_Signal {
	st := style
	b := open_box(cx, st, .Text_Field, {}, id, loc)
	if b == nil {return {}}
	defer close_box(cx)
	key_context(cx, CTX_TEXT_INPUT)
	s := Field_Signal {
		signal = interact(cx, {.Hover, .Click, .Drag, .Focus, .Text_Input}),
	}
	hint := strings.clone(placeholder, cx.curr.allocator)
	b.name = strings.clone(name, cx.curr.allocator) if name != "" else hint
	if take_focus || s.pressed {request_focus(cx, s.id, .Explicit)}
	focused := s.focused
	// A field that lost focus drops its composition: the input method stops
	// composing once Ime_State is no longer active.
	if !focused {f.compose_len, f.compose_caret = 0, 0}
	before := field_look(f)

	r := &cx.routed
	if r.text_target == s.id && (r.text != "" || r.ime != nil) {
		cx.curr.consumed_input = true
		if text_field_insert(f, r.text) {s.changed = true}
		if e, composing := r.ime.?; composing && field_compose(f, e) {s.changed = true}
	}
	if answer, answered := r.clipboard.?; answered && answer.target == s.id {
		cx.curr.consumed_input = true
		if text_field_insert(f, answer.text) {s.changed = true}
	}
	for a in EDIT_ACTIONS {
		if declare_action(cx, action_of(a)) && text_field_edit(f, a) {s.changed = true}
	}
	if declare_action(cx, action_of(Std.Copy)) {field_copy(cx, f)}
	if declare_action(cx, action_of(Std.Cut)) && field_copy(cx, f) && text_field_edit(f, .Delete_Back) {s.changed = true}
	if declare_action(cx, action_of(Std.Paste)) {append(&cx.actions_out, Clipboard_Read{s.id})}
	s.submitted = declare_action(cx, action_of(Std.Confirm))

	ts := cx.desc.text_system
	size := st.text_size if st.text_size > 0 else cx.desc.theme.metrics.text_base
	plain := text_field_string(f)
	// A drag's last moves can arrive with its release, after `dragging` ends.
	if s.pressed || s.dragging || s.drag_delta != 0 || s.double_clicked {
		at := 0
		if run := text.shape_cached(ts, plain, st.font) if plain != "" else nil; run != nil {
			at = text.hit_byte(run, size, s.pointer.x - s.rect.min.x - st.pad[3] + f.scroll_x)
		}
		f.caret = at
		if s.pressed && .Shift not_in s.mods {f.anchor = at}
		if s.double_clicked {f.anchor, f.caret = word_around(plain, at)}
	}

	// What the label shows: the text with the composition in place of the
	// selection, or the placeholder.
	shown := strings.clone(plain, cx.curr.allocator)
	edit := Edit_Decoration {
		caret  = f.caret,
		anchor = f.anchor if focused else f.caret,
	}
	if f.compose_len > 0 {
		lo, hi := field_selection(f)
		shown = strings.concatenate({plain[:lo], string(f.compose[:f.compose_len]), plain[hi:]}, cx.curr.allocator)
		edit.compose = {lo, lo + f.compose_len}
		edit.caret = lo + f.compose_caret
		edit.anchor = edit.caret
	}
	if shown == "" {
		shown = hint
		edit = {placeholder = true}
	}
	run := text.shape_cached(ts, shown, st.font) if shown != "" else nil
	width := text.measure(run, size).x if run != nil else 0

	caret_width := max(0, paint.caret_width)
	inner := s.rect.max.x - s.rect.min.x - st.pad[1] - st.pad[3]
	if edit.placeholder {
		f.scroll_x = 0
	} else if inner > 0 && run != nil {
		at := text.caret_x(run, size, edit.caret)
		if at - f.scroll_x > inner - caret_width {f.scroll_x = at - inner + caret_width}
		if at < f.scroll_x {f.scroll_x = at}
		f.scroll_x = clamp(f.scroll_x, 0, max(width + caret_width - inner, 0))
	}
	edit.scroll_x = f.scroll_x
	edit.paint = paint

	if slot := b.slot; slot != nil {
		if !focused || caret_width == 0 || paint.caret.a == 0 {
			slot.blink_epoch_ns = 0
		} else {
			if slot.blink_epoch_ns == 0 || field_look(f) != before {slot.blink_epoch_ns = max(cx.input.time_ns, 1)}
			edit.caret_visible = caret_phase(cx, slot.blink_epoch_ns)
		}
	}

	if open_box(cx, {w = grow(), clip = true}, .Group, {}, nil, loc) != nil {
		current_box(cx).scroll = {f.scroll_x, 0}
		label_style := Style {
			w          = px(width),
			font       = st.font,
			text_size  = st.text_size,
			text_color = paint.placeholder if edit.placeholder else st.text_color,
		}
		if l := add_box(cx, label_style, .Label, 0, loc); l != nil {
			l.label = shown
			l.deco = edit
		}
		close_box(cx)
	}
	return s
}

@(private = "file", rodata)
EDIT_ACTIONS := [?]Std {
	.Move_Left,
	.Move_Right,
	.Move_Word_Left,
	.Move_Word_Right,
	.Move_Line_Start,
	.Move_Line_End,
	.Select_Left,
	.Select_Right,
	.Select_Word_Left,
	.Select_Word_Right,
	.Select_Line_Start,
	.Select_Line_End,
	.Select_All,
	.Delete_Back,
	.Delete_Forward,
	.Delete_Word_Back,
	.Delete_Word_Forward,
	.Undo,
	.Redo,
}

// What a change to the field changes: any difference restarts the blink.
@(private = "file")
Field_Look :: struct {
	len, caret, anchor, compose_len, compose_caret: int,
}

@(private = "file")
field_look :: proc(f: ^Text_Field) -> Field_Look {
	return {f.len, f.caret, f.anchor, f.compose_len, f.compose_caret}
}

// Puts the selection on the clipboard. False when nothing is selected.
@(private = "file")
field_copy :: proc(cx: ^Context, f: ^Text_Field) -> bool {
	lo, hi := field_selection(f)
	if lo == hi {return false}
	clipboard_set(cx, string(f.bytes[lo:hi]))
	return true
}

// Applies an input method's event. A composition shows in place of the
// selection and changes no text; a commit replaces the selection with its
// text, and a cancel leaves the text as it was. Returns whether the text
// changed.
@(private = "file")
field_compose :: proc(f: ^Text_Field, e: Ime_Event) -> bool {
	changed := false
	switch e.kind {
	case .Compose:
		f.compose_len = copy_line(f.compose[:], e.text)
		caret := clamp(e.caret, 0, f.compose_len)
		for caret > 0 && caret < f.compose_len && f.compose[caret] & 0xc0 == 0x80 {caret -= 1}
		f.compose_caret = caret
	case .Commit:
		f.compose_len, f.compose_caret = 0, 0
		changed = text_field_insert(f, e.text)
	case .Cancel:
		f.compose_len, f.compose_caret = 0, 0
	}
	return changed
}

// The word that contains byte `at`, or an empty range at `at` between words.
@(private = "file")
word_around :: proc(s: string, at: int) -> (lo, hi: int) {
	hi = at
	start := 0
	it := utf8.decode_grapheme_iterator_make(s)
	for {
		cluster, _, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {break}
		end := start + len(cluster)
		switch {
		case end <= at:
			if !is_word_cluster(cluster) {lo = end}
		case !is_word_cluster(cluster):
			return
		case:
			hi = end
		}
		start = end
	}
	return
}

// Whether the caret shows now, and a frame asked for at its next change. The
// caret blinks from `epoch` for caret_blink_timeout_ms, then stays on.
@(private = "file")
caret_phase :: proc(cx: ^Context, epoch: i64) -> bool {
	period := cx.desc.settings.caret_blink_ms
	if period == 0 {period = 530}
	if period < 0 {return true}
	period *= 1_000_000
	timeout := cx.desc.theme.metrics.caret_blink_timeout_ms * 1_000_000
	elapsed := cx.input.time_ns - epoch
	if timeout > 0 && elapsed >= timeout {return true}
	phase := elapsed / period
	next := epoch + (phase + 1) * period
	request_frame_at(cx, min(next, epoch + timeout) if timeout > 0 else next)
	return phase % 2 == 0
}

text_field_string :: proc(f: ^Text_Field) -> string {
	return string(f.bytes[:f.len])
}

// Replaces the text; the caret goes to the end. Truncates on a UTF-8 boundary
// at capacity. Control characters are dropped, as in every insertion: the
// field holds one line. The undo history starts again.
text_field_set :: proc(f: ^Text_Field, s: string) {
	f^ = {}
	f.len = copy_line(f.bytes[:], s)
	f.caret, f.anchor = f.len, f.len
}

text_field_clear :: proc(f: ^Text_Field) {
	f^ = {}
}

// The editing core, pure and testable without a frame: insert at the caret,
// replacing the selection. Returns whether the text changed.
//
// Control characters are dropped. What does not fit is cut at a UTF-8
// boundary, so a full field refuses more.
text_field_insert :: proc(f: ^Text_Field, s: string) -> bool {
	lo, hi := field_selection(f)
	line: [TEXT_FIELD_CAPACITY]u8
	n := copy_line(line[:TEXT_FIELD_CAPACITY - f.len + hi - lo], s)
	if n == 0 {return false}
	field_replace(f, lo, hi, line[:n])
	return true
}

// Applies one editing action (moves, selections, deletions, undo, redo,
// select all). Clipboard actions are not handled here: they need the host.
//
// Moves step over grapheme clusters, so "é" written as e and a combining
// accent is one step. A word is a run of grapheme clusters that each begin
// with a letter, a digit, or an underscore, so an accent stays with its letter.
// Returns whether the text changed.
text_field_edit :: proc(f: ^Text_Field, a: Std) -> bool {
	s := text_field_string(f)
	lo, hi := field_selection(f)
	#partial switch a {
	case .Move_Left:
		move_caret(f, lo if lo != hi else prev_char(s, f.caret), false)
	case .Move_Right:
		move_caret(f, hi if lo != hi else next_char(s, f.caret), false)
	case .Move_Word_Left:
		move_caret(f, prev_word(s, f.caret), false)
	case .Move_Word_Right:
		move_caret(f, next_word(s, f.caret), false)
	case .Move_Line_Start:
		move_caret(f, 0, false)
	case .Move_Line_End:
		move_caret(f, f.len, false)
	case .Select_Left:
		move_caret(f, prev_char(s, f.caret), true)
	case .Select_Right:
		move_caret(f, next_char(s, f.caret), true)
	case .Select_Word_Left:
		move_caret(f, prev_word(s, f.caret), true)
	case .Select_Word_Right:
		move_caret(f, next_word(s, f.caret), true)
	case .Select_Line_Start:
		move_caret(f, 0, true)
	case .Select_Line_End:
		move_caret(f, f.len, true)
	case .Select_All:
		f.anchor, f.caret = 0, f.len
	case .Delete_Back:
		return field_replace(f, lo if lo != hi else prev_char(s, f.caret), hi, nil)
	case .Delete_Forward:
		return field_replace(f, lo, hi if lo != hi else next_char(s, f.caret), nil)
	case .Delete_Word_Back:
		return field_replace(f, lo if lo != hi else prev_word(s, f.caret), hi, nil)
	case .Delete_Word_Forward:
		return field_replace(f, lo, hi if lo != hi else next_word(s, f.caret), nil)
	case .Undo:
		if f.undo_at == 0 {return false}
		f.undo_at -= 1
		field_restore(f, &f.undo[f.undo_at])
		return true
	case .Redo:
		if f.undo_at + 1 >= f.undo_len {return false}
		f.undo_at += 1
		field_restore(f, &f.undo[f.undo_at])
		return true
	}
	return false
}

// The selection as [lo, hi).
@(private)
field_selection :: proc(f: ^Text_Field) -> (lo, hi: int) {
	return min(f.caret, f.anchor), max(f.caret, f.anchor)
}

@(private = "file")
move_caret :: proc(f: ^Text_Field, at: int, extend: bool) {
	f.caret = at
	if !extend {f.anchor = at}
}

// Replaces [lo, hi) with `with`, puts the caret after it, and records the
// result in the undo history. False when nothing changes.
//
// The history is a timeline of states: undo[undo_at] is the text as it is now,
// the entries before it are what Undo goes back to, and those after it are
// what Redo goes forward to. An edit drops the entries after undo_at, and when
// the timeline is full the oldest state goes. The caret and the selection move
// without an edit, so an edit first stores them in the entry of the state it
// leaves: Undo puts them back where they were just before the edit.
@(private = "file")
field_replace :: proc(f: ^Text_Field, lo, hi: int, with: []u8) -> bool {
	if lo == hi && len(with) == 0 {return false}
	f.undo[f.undo_at] = field_snapshot(f)
	copy(f.bytes[lo + len(with):], f.bytes[hi:f.len])
	copy(f.bytes[lo:], with)
	f.len += lo + len(with) - hi
	f.caret, f.anchor = lo + len(with), lo + len(with)

	f.undo_len = f.undo_at + 1
	if f.undo_len == TEXT_FIELD_UNDO {
		copy(f.undo[:], f.undo[1:])
		f.undo_len -= 1
	}
	f.undo[f.undo_len] = field_snapshot(f)
	f.undo_at = f.undo_len
	f.undo_len += 1
	return true
}

@(private = "file")
field_snapshot :: proc(f: ^Text_Field) -> (s: Text_Snapshot) {
	copy(s.bytes[:], f.bytes[:f.len])
	s.len, s.caret, s.anchor = f.len, f.caret, f.anchor
	return
}

@(private = "file")
field_restore :: proc(f: ^Text_Field, s: ^Text_Snapshot) {
	copy(f.bytes[:], s.bytes[:s.len])
	f.len, f.caret, f.anchor = s.len, s.caret, s.anchor
	f.compose_len, f.compose_caret = 0, 0
}

// Copies the characters of `src` that a single line holds into `dst`, as many
// as fit whole. Control characters and invalid bytes are dropped.
@(private = "file")
copy_line :: proc(dst: []u8, src: string) -> int {
	n := 0
	for i := 0; i < len(src); {
		c, width := utf8.decode_rune_in_string(src[i:])
		chunk := src[i:i + width]
		i += width
		if c < 0x20 || c == 0x7f || (c == utf8.RUNE_ERROR && width == 1) {continue}
		if n + width > len(dst) {break}
		copy(dst[n:], chunk)
		n += width
	}
	return n
}

// The grapheme boundary before `at`, or 0.
@(private = "file")
prev_char :: proc(s: string, at: int) -> int {
	it := utf8.decode_grapheme_iterator_make(s[:at])
	start := 0
	for {
		_, g := utf8.decode_grapheme_iterate(&it) or_break
		start = g.byte_index
	}
	return start
}

// The grapheme boundary after `at`, or the end.
@(private = "file")
next_char :: proc(s: string, at: int) -> int {
	it := utf8.decode_grapheme_iterator_make(s[at:])
	text, _, ok := utf8.decode_grapheme_iterate(&it)
	return at + len(text) if ok else len(s)
}

// A grapheme cluster belongs to a word when its first rune does, so a letter
// keeps the combining marks that follow it.
@(private = "file")
is_word_cluster :: proc(cluster: string) -> bool {
	c, _ := utf8.decode_rune_in_string(cluster)
	return c == '_' || unicode.is_letter(c) || unicode.is_digit(c)
}

// The start of the word before `at`, past any spaces and punctuation.
@(private = "file")
prev_word :: proc(s: string, at: int) -> int {
	word_start, start := 0, 0
	in_word := false
	it := utf8.decode_grapheme_iterator_make(s[:at])
	for {
		cluster, _, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {break}
		word := is_word_cluster(cluster)
		if word && !in_word {word_start = start}
		in_word = word
		start += len(cluster)
	}
	return word_start
}

// The end of the word after `at`, past any spaces and punctuation.
@(private = "file")
next_word :: proc(s: string, at: int) -> int {
	i := at
	in_word := false
	it := utf8.decode_grapheme_iterator_make(s[at:])
	for {
		cluster, _, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {break}
		word := is_word_cluster(cluster)
		if in_word && !word {break}
		in_word ||= word
		i += len(cluster)
	}
	return i
}
