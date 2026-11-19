package ui

import "base:intrinsics"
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
//
// The few glyphs the framework's own widgets need (window controls, a tab's
// close button, chevrons, a check mark) are drawn from lines and rectangles
// (Chrome_Glyph in paint.odin), so they exist with no font at all.
// ---------------------------------------------------------------------------

Icon :: distinct rune // a codepoint in the Icons font stack

ICON_NONE :: Icon(0)

// ---------------------------------------------------------------------------
// Buttons.
// ---------------------------------------------------------------------------

Button_Kind :: enum u8 {
	Subtle, // Zed's default: transparent until hovered (ghost element colors)
	Filled, // element colors
	Outlined,
	Transparent, // only the foreground changes on hover
}

// Opens one named button. The root uses the supplied style verbatim. Its
// children can read the signal immediately and paint their own state looks.
@(deferred_in_out = _button_root_end)
button_root :: proc(
	cx: ^Context,
	name: string,
	signal: ^Signal,
	style := Style{},
	disabled := false,
	take_focus := false,
	id: Id_Source = nil,
	loc := #caller_location,
) -> bool {
	b := open_box(cx, style, .Button, {.Disabled} if disabled else {}, id, loc)
	if b == nil {
		signal^ = {}
		return false
	}
	b.name = strings.clone(name, cx.curr.allocator)
	signal^ = interact(cx, {.Hover} if disabled else {.Hover, .Click, .Focus})
	if disabled {
		// Input was routed against the previous frame, when the button may
		// still have been enabled.
		for mouse_button in Mouse_Button {
			if cx.ix.held[mouse_button] == signal.id {
				release_capture(&cx.ix, mouse_button)
			}
		}
		if cx.ix.clicks.id == signal.id {cx.ix.clicks = {}}
		signal.held, signal.dragging, signal.drag_delta = false, false, {}
		signal.pressed, signal.clicked, signal.double_clicked, signal.right_clicked = false, false, false, false
	} else {
		if declare_action(cx, action_of(Std.Activate)) {signal.clicked = true}
		if take_focus || signal.pressed {request_focus(cx, signal.id, .Explicit)}
	}
	return true
}

@(private)
_button_root_end :: proc(cx: ^Context, _: string, _: ^Signal, _: Style, _: bool, _: bool, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Zed's Button: an optional icon and a label in one box, theme.metrics.button_height
// tall, radius_sm corners. A tab stop; Std.Activate clicks it. A disabled button
// has no Click sense, so it cannot be clicked (RAD's Disabled was visual only).
//
// `name` is the accessible name when the label does not say what the button
// does, which is always the case for an icon-only button (label = ""). Empty =
// the label. A button with neither is an Unnamed_Control finding.
//
// The kind supplies the colors and looks. `style` supplies layout, and any
// color or look it sets wins over the kind's. A press or take_focus asks for
// focus (Focus_Priority.Explicit). A disabled button reports no press and no
// click, even when the previous frame routed one to it.
button :: proc(
	cx: ^Context,
	label: string,
	kind := Button_Kind.Subtle,
	icon := ICON_NONE,
	name := "",
	disabled := false,
	take_focus := false,
	style := Style{},
	id: Id_Source = nil,
	loc := #caller_location,
) -> (signal: Signal) {
	root, caption, glyph := button_styles(theme(cx), kind, disabled, style)
	if button_root(cx, name if name != "" else label, &signal, root, disabled, take_focus, id, loc) {
		button_content(cx, label, icon, caption, glyph, loc)
	}
	return
}

@(private = "file")
button_content :: proc(cx: ^Context, caption: string, glyph: Icon, caption_style, glyph_style: Style, loc: runtime.Source_Code_Location) {
	if glyph != ICON_NONE {icon(cx, glyph, glyph_style, loc)}
	if caption != "" {label(cx, caption, caption_style, loc)}
}

// Resolves the stock styles for a button root, its label, and its icon.
button_styles :: proc(th: ^Theme, kind := Button_Kind.Subtle, disabled := false, style := Style{}) -> (root, caption, glyph: Style) {
	look := button_look(&th.colors, kind, disabled)
	st := style
	st.dir = .Row
	if st.h == {} {st.h = px(th.metrics.button_height)}
	if st.pad == {} {st.pad = pad_xy(8, 0)}
	if st.gap == 0 {st.gap = 4}
	if st.radius == 0 {st.radius = th.metrics.radius_sm}
	if st.align == .Start {st.align = .Center}
	if st.cursor == .Arrow {st.cursor = .Not_Allowed if disabled else .Pointer}
	if st.bg == {} {st.bg = look.box.bg}
	if st.border == {} && st.border_w == 0 {st.border, st.border_w = look.box.border, look.box.border_w}
	// A kind without a border gets an invisible one for the focus look to show.
	if st.border_w == 0 {st.border, st.border_w = transparent(th.colors.border_focused), 1}
	if !paint_delta_set(st.hover) {st.hover = look.box.hover}
	if !paint_delta_set(st.active) {st.active = look.box.active}
	if !paint_delta_set(st.focused) {st.focused = {border = th.colors.border_focused}}

	return st, foreground(style, look.text, look.text_hover), foreground(style, look.icon, look.icon_hover)
}

// The style of a button's label or icon: the kind's colors, and the text
// colors of the button's style where it sets them, its looks included.
@(private = "file")
foreground :: proc(style: Style, color: Color, hover: Maybe(Color)) -> Style {
	fg := Style {
		text_color = style.text_color if style.text_color != {} else color,
		hover      = {text_color = hover},
		active     = {text_color = hover},
		focused    = {text_color = style.focused.text_color},
	}
	if c, set := style.hover.text_color.?; set {fg.hover.text_color = c}
	if c, set := style.active.text_color.?; set {fg.active.text_color = c}
	return fg
}

// `c` with no alpha: a border that is there for a look to fade it in.
@(private)
transparent :: proc(c: Color) -> Color {
	out := c
	out.a = 0
	return out
}

// A button kind's colors, from Zed's ButtonLike styles. The foreground looks
// are nil for every kind but Transparent, whose hover only mutes the
// foreground.
@(private = "file")
Button_Look :: struct {
	box:        Style,
	text:       Color,
	icon:       Color,
	text_hover: Maybe(Color),
	icon_hover: Maybe(Color),
}

@(private = "file")
button_look :: proc(c: ^Theme_Colors, kind: Button_Kind, disabled: bool) -> (l: Button_Look) {
	l.text, l.icon = c.text, c.icon
	if disabled {
		l.text, l.icon = c.text_disabled, c.icon_disabled
		switch kind {
		case .Subtle:
			l.box.bg = c.ghost_element_disabled
		case .Filled:
			l.box.bg = c.element_disabled
		case .Outlined:
			l.box.bg, l.box.border, l.box.border_w = c.element_disabled, c.border_disabled, 1
		case .Transparent:
		}
		return
	}
	switch kind {
	case .Subtle:
		l.box = {bg = c.ghost_element_background, hover = {bg = c.ghost_element_hover}, active = {bg = c.ghost_element_active}}
	case .Filled:
		l.box = {bg = c.element_background, hover = {bg = c.element_hover}, active = {bg = c.element_active}}
	case .Outlined:
		l.box = {bg = c.ghost_element_background, border = c.border_variant, border_w = 1, hover = {bg = c.ghost_element_hover, border = c.border}, active = {bg = c.ghost_element_active, border = c.border}}
	case .Transparent:
		l.text_hover, l.icon_hover = c.text_muted, c.icon_muted
	}
	return
}

// The chord bound to `a`, drawn as key caps (Zed's KeyBinding). Nothing when
// unbound.
keybinding :: proc(cx: ^Context, a: $A, style := Style{}) where intrinsics.type_is_enum(A) {
	keys, bound := bound_keys(cx, action_of(a))
	if !bound {return}
	keycaps(cx, keys, style)
}

// One cap per modifier and key, in the OS's order; the keystrokes of a chord
// stand a little apart.
@(private = "file")
keycaps :: proc(cx: ^Context, keys: []Keystroke, style: Style) {
	th := cx.desc.theme
	row := style
	row.dir = .Row
	if row.align == .Start {row.align = .Center}
	if row.gap == 0 {row.gap = 6}
	key_cap := Style {
		pad        = pad_xy(4, 0),
		radius     = th.metrics.radius_sm,
		bg         = th.colors.element_background,
		border     = th.colors.border_variant,
		border_w   = 1,
		text_size  = th.metrics.text_sm,
		text_color = th.colors.text_muted,
	}
	if open_box(cx, row, .Group, {}, nil, #location()) == nil {return}
	defer close_box(cx)
	for k in keys {
		if open_box(cx, {dir = .Row, gap = 2}, .Group, {}, nil, #location()) == nil {return}
		for part in keystroke_parts(k, cx.desc.os) {
			if part == "" {continue}
			if b := add_box(cx, key_cap, .Label, 0, #location()); b != nil {b.label = part}
		}
		close_box(cx)
	}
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
// The style's font and text_size set the text. An empty field shows the
// placeholder in text_placeholder.
text_field :: proc(
	cx: ^Context,
	f: ^Text_Field,
	placeholder := "",
	name := "",
	take_focus := false,
	style := Style{},
	id: Id_Source = nil,
	loc := #caller_location,
) -> Field_Signal {
	th := cx.desc.theme
	st := style
	st.dir = .Row
	if st.w == {} {st.w = px(200)}
	if st.h == {} {st.h = px(th.metrics.row_height)}
	if st.pad == {} {st.pad = pad_xy(6, 0)}
	if st.align == .Start {st.align = .Center}
	if st.radius == 0 {st.radius = th.metrics.radius_sm}
	if st.cursor == .Arrow {st.cursor = .Text}
	if st.bg == {} {st.bg = th.colors.editor_background}
	if st.border == {} && st.border_w == 0 {st.border, st.border_w = th.colors.border_variant, 1}
	if !paint_delta_set(st.focused) {st.focused = {border = th.colors.border_focused}}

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
	size := st.text_size if st.text_size > 0 else th.metrics.text_base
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

	inner := s.rect.max.x - s.rect.min.x - st.pad[1] - st.pad[3]
	if edit.placeholder {
		f.scroll_x = 0
	} else if inner > 0 && run != nil {
		at := text.caret_x(run, size, edit.caret)
		if at - f.scroll_x > inner - CARET_WIDTH {f.scroll_x = at - inner + CARET_WIDTH}
		if at < f.scroll_x {f.scroll_x = at}
		f.scroll_x = clamp(f.scroll_x, 0, max(width + CARET_WIDTH - inner, 0))
	}
	edit.scroll_x = f.scroll_x

	if slot := b.slot; slot != nil {
		if !focused {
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
			text_color = th.colors.text_placeholder if edit.placeholder else st.text_color,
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

// ---------------------------------------------------------------------------
// Lists.
// ---------------------------------------------------------------------------

Row_Range :: struct {
	first, end: int, // build rows [first, end)
}

// A uniform list's state, owned by the application. The zero value is scrolled
// to the top with row 0 selected.
//
// The scroll position is a row plus an offset inside it (RAD's scroll point),
// not a pixel total: exact at any length, where an f32 pixel offset loses
// precision past a few million pixels.
List_State :: struct {
	top_row:    int,
	top_offset: f32, // px of top_row above the viewport, in [0, row_height)
	selected:   int,
	reveal:     bool, // scroll `selected` into view at the next build; set by list_move
	visible:    Row_Range, // written by uniform_list: the rows to build this frame
}

// A virtualized list of `count` rows of equal height (GPUI's uniform_list).
// Writes state.visible and expects only those rows to be built, so the cost of
// a frame does not depend on `count`. Owns wheel and drag scrolling, a Zed-style
// overlay scrollbar, and, while focused (context List), Select_Next,
// Select_Prev, Page_Up, Page_Down, Select_First, and Select_Last. A tab stop.
//
// The visible range is computed from the viewport height of the last layout;
// when this frame's layout disagrees (a resize), the frame is rebuilt once
// before it is shown, so rows never go missing at the bottom edge.
//
// h = fit(max = n) makes the list as tall as its rows, up to n px.
//
// The rows built inside are the list's children, one after another, and each
// is row_height tall whatever its style asks: the scroll position counts on
// it. A press on a row that is not a tab stop itself focuses the list. The
// scrollbar's thumb shows while the rows overflow and can be dragged.
@(deferred_in_out = _uniform_list_end)
uniform_list :: proc(
	cx: ^Context,
	state: ^List_State,
	count: int,
	row_height: f32 = 0, // 0 = theme.metrics.row_height
	style := Style{},
	id: Id_Source = nil,
	loc := #caller_location,
) -> bool {
	rh := list_row_height(cx, row_height)
	extent := f64(count) * f64(rh)
	st := style
	st.dir = .Column
	st.gap = 0
	st.clip = true
	if st.h.kind == .Fit {
		h := f32(extent) + pad_sum(&st, 1)
		if st.h.max > 0 {h = min(h, st.h.max)}
		st.h = px(max(h, st.h.min))
	}
	b := open_box(cx, st, .List, {.Scroll_Y}, id, loc)
	if b == nil {return false}
	key_context(cx, CTX_LIST)
	s := interact(cx, {.Focus, .Scroll})
	if b.style.h.kind != .Fixed {b.assumed = s.rect.max - s.rect.min}
	viewport := list_viewport(b)

	page := max(int(viewport / rh), 1)
	keys := [?]List_Key{{.Select_Next, 1}, {.Select_Prev, -1}, {.Page_Down, page}, {.Page_Up, -page}, {.Select_First, -count}, {.Select_Last, count}}
	for k in keys {
		if declare_action(cx, action_of(k.action)) {list_move(state, k.rows, count)}
	}
	state.selected = clamp(state.selected, 0, max(count - 1, 0))

	pos := list_position(state, rh) + f64(s.scroll.y)
	// The first pass reveals in the height of the last layout. When this
	// frame's layout changes it, the pass after reveals again in the new one.
	revealed := b.slot != nil && b.slot.revealed_frame == cx.frame
	if (state.reveal || revealed) && viewport > 0 {
		top := f64(state.selected) * f64(rh)
		if top < pos {
			pos = top
		} else if top + f64(rh) > pos + f64(viewport) {
			pos = top + f64(rh) - f64(viewport)
		}
		state.reveal = false
		if b.slot != nil {b.slot.revealed_frame = cx.frame}
	}
	list_scroll_to(state, pos, rh, extent - f64(viewport))

	// A growing list's first pass has no height yet and builds no row; the
	// layout that gives it one moves its slot's rect, which rebuilds it.
	rows := 0
	if viewport > 0 {
		covered := viewport + state.top_offset
		rows = int(covered / rh)
		if f32(rows) * rh < covered {rows += 1}
	}
	state.visible = {state.top_row, min(count, state.top_row + rows)}
	b.scroll = {0, state.top_offset}
	b.scroll_room = {}
	if list_position(state, rh) > 0 {b.scroll_room += {.Top}}
	if list_position(state, rh) + f64(viewport) < extent - 0.01 {b.scroll_room += {.Bottom}}
	return true
}

@(private)
_uniform_list_end :: proc(
	cx: ^Context,
	state: ^List_State,
	count: int,
	row_height: f32,
	style: Style,
	id: Id_Source,
	loc: runtime.Source_Code_Location,
	opened: bool,
) {
	if !opened {return}
	f := cx.curr
	rh := list_row_height(cx, row_height)
	at := cx.stack[len(cx.stack) - 1]
	for c := f.boxes[at].first; c != 0; c = f.boxes[c].next {
		if f.boxes[c].float == nil {f.boxes[c].style.h = px(rh)}
	}
	if pressed := cx.routed.pressed[.Left]; pressed != 0 {
		for i in int(at) + 1 ..< len(f.boxes) {
			if f.boxes[i].id != pressed {continue}
			if row_of(f, Box_Index(i), at) {request_focus(cx, f.boxes[at].id, .Explicit)}
			break
		}
	}
	list_scrollbar(cx, state, at, rh, f64(count) * f64(rh), loc)
	close_box(cx)
}

// Whether a press on box `i` focuses list `list`: `i` is inside the list, and
// neither it nor a box between it and the list is a tab stop of its own (a
// text field in a row, a nested list).
@(private = "file")
row_of :: proc(f: ^Frame, i, list: Box_Index) -> bool {
	for p := i; p != 0; p = f.boxes[p].parent {
		if p == list {return true}
		if .Focus in f.boxes[p].senses {return false}
	}
	return false
}

// A key of the List context and how many rows it moves the selection.
@(private = "file")
List_Key :: struct {
	action: Std,
	rows:   int,
}

@(private = "file")
list_row_height :: proc(cx: ^Context, row_height: f32) -> f32 {
	return row_height if row_height > 0 else cx.desc.theme.metrics.row_height
}

// The height the rows show in: the list's own when it is fixed, within its
// limits as layout gives it, else the one of the last layout.
@(private = "file")
list_viewport :: proc(b: ^Box) -> f32 {
	h: f32
	if b.style.h.kind == .Fixed {
		h = clamp_size(b.style.h.value, b.style.h)
	} else if b.slot != nil {
		h = b.slot.rect.max.y - b.slot.rect.min.y
	}
	return max(h - pad_sum(&b.style, 1), 0)
}

// The scroll position in px from the top of row 0. f64, which is exact for
// any row count a list can hold.
@(private = "file")
list_position :: proc(state: ^List_State, rh: f32) -> f64 {
	return f64(state.top_row) * f64(rh) + f64(state.top_offset)
}

@(private = "file")
list_scroll_to :: proc(state: ^List_State, pos: f64, rh: f32, max_pos: f64) {
	p := clamp(pos, 0, max(max_pos, 0))
	row := int(p / f64(rh))
	state.top_row = row
	state.top_offset = f32(p - f64(row) * f64(rh))
}

// The thumb over the right edge of list `at`, placed from the list's rect of
// the last layout. Dragging it scrolls the list in proportion.
@(private = "file")
list_scrollbar :: proc(cx: ^Context, state: ^List_State, at: Box_Index, rh: f32, extent: f64, loc: runtime.Source_Code_Location) {
	list := &cx.curr.boxes[at]
	viewport := list_viewport(list)
	if viewport <= 0 || extent <= f64(viewport) + 0.5 || list.slot == nil {return}
	th := cx.desc.theme
	rect := list.slot.rect
	width := th.metrics.scrollbar_width
	// In a list shorter than two minimum thumbs, the minimum gives way, so the
	// thumb keeps room to travel.
	thumb := clamp(f32(f64(viewport) * f64(viewport) / extent), min(th.metrics.scrollbar_min_thumb, viewport / 2), viewport)
	travel := viewport - thumb
	scrollable := extent - f64(viewport)
	pos := list_position(state, rh)
	corner := Logical{rect.max.x - list.style.pad[1] - width - 2, rect.min.y + list.style.pad[0] + f32(pos / scrollable) * travel}
	look := Style {
		w      = px(width),
		h      = px(thumb),
		radius = width / 2,
		bg     = th.colors.scrollbar_thumb_background,
		hover  = {bg = th.colors.scrollbar_thumb_hover},
		active = {bg = th.colors.scrollbar_thumb_hover},
	}
	bar := open_box(cx, look, .None, {}, "scrollbar", loc)
	if bar == nil {return}
	defer close_box(cx)
	bar.float = Float_At_Point{corner}
	s := interact(cx, {.Hover, .Drag})
	if s.drag_delta.y != 0 && travel > 0 {list_scroll_to(state, pos + f64(s.drag_delta.y) * scrollable / f64(travel), rh, scrollable)}
}

// Zed's ListItem: a full-width row that is transparent until hovered (ghost
// element colors), filled when selected, and outlined with border_focused when
// selected inside a focused list. Read its signal with ui.interact inside.
@(deferred_in_out = _list_item_end)
list_item :: proc(cx: ^Context, selected := false, disabled := false, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	th := cx.desc.theme
	list_focused := false
	#reverse for i in cx.stack {
		b := &cx.curr.boxes[i]
		if b.role != .List {continue}
		list_focused = cx.ix.focused == b.id
		break
	}
	st := style
	if st.w == {} {st.w = grow()}
	if st.h == {} {st.h = px(th.metrics.row_height)}
	if st.pad == {} {st.pad = pad_xy(8, 0)}
	if st.gap == 0 {st.gap = 6}
	if st.align == .Start {st.align = .Center}
	if st.radius == 0 {st.radius = th.metrics.radius_sm}
	if st.bg == {} && selected {st.bg = th.colors.ghost_element_selected}
	if st.border == {} && st.border_w == 0 {
		st.border_w = 1
		st.border = th.colors.border_focused if selected && list_focused else transparent(th.colors.border_focused)
	}
	if !disabled {
		if !paint_delta_set(st.hover) && !selected {st.hover = {bg = th.colors.ghost_element_hover}}
		if !paint_delta_set(st.active) {st.active = {bg = th.colors.ghost_element_active}}
	}
	flags: Box_Flags
	if selected {flags += {.Selected}}
	if disabled {flags += {.Disabled}}
	return open_box(cx, st, .List_Item, flags, id, loc) != nil
}

@(private)
_list_item_end :: proc(cx: ^Context, _: bool, _: bool, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Moves the selection by `delta` rows, clamped to [0, count), and asks the next
// build to reveal it. Pure.
list_move :: proc(state: ^List_State, delta: int, count: int) {
	state.selected = clamp(state.selected + delta, 0, max(count - 1, 0))
	state.reveal = true
}

// Back to the top with the first row selected. Pure.
list_reset :: proc(state: ^List_State) {
	state^ = {}
}

// ---------------------------------------------------------------------------
// Tabs.
// ---------------------------------------------------------------------------

Tab_Signal :: struct {
	using signal:  Signal,
	close_clicked: bool,
}

// A row of tabs (role Tab_List) at theme.metrics.tab_bar_height, scrolling
// sideways when the tabs overflow. A tab never shrinks below its title, so
// tabs that do not fit overflow, and the wheel scrolls them. The offset is a
// visual leftover in the bar's slot.
@(deferred_in_out = _tab_bar_end)
tab_bar :: proc(cx: ^Context, style := Style{}, loc := #caller_location) -> bool {
	th := cx.desc.theme
	st := style
	st.dir = .Row
	st.clip = true
	if st.w == {} {st.w = grow()}
	if st.h == {} {st.h = px(th.metrics.tab_bar_height)}
	if st.bg == {} {st.bg = th.colors.tab_bar_background}
	if st.border == {} && st.border_w == 0 {st.border, st.border_w, st.sides = th.colors.border, 1, {.Bottom}}
	b := open_box(cx, st, .Tab_List, {.Scroll_X}, nil, loc)
	if b == nil {return false}
	s := interact(cx, {.Scroll})
	slot := b.slot
	if slot == nil {return true}
	room := max(slot.content.x - (s.rect.max.x - s.rect.min.x), 0)
	delta := s.scroll.x if abs(s.scroll.x) > abs(s.scroll.y) else s.scroll.y
	slot.scroll_x = clamp(slot.scroll_x + delta, 0, room)
	b.scroll = {slot.scroll_x, 0}
	if slot.scroll_x > 0 {b.scroll_room += {.Left}}
	if slot.scroll_x < room {b.scroll_room += {.Right}}
	return true
}

@(private)
_tab_bar_end :: proc(cx: ^Context, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

@(private = "file")
TAB_PAD :: 12

@(private = "file")
TAB_GAP :: 6

@(private = "file")
TAB_CLOSE :: 16

// Zed's Tab: tab_active_background when active, tab_inactive_background
// otherwise, a close button that shows on hover or when active.
//
// The close button is a child of the tab, so it keeps its identity as long as
// the tab does: pass the same `id` for a tab from frame to frame (a document's
// id, not its position). Its name is "Close" and the title. A hidden close
// button takes no clicks.
tab :: proc(cx: ^Context, title: string, active: bool, closable := true, id: Id_Source = nil, loc := #caller_location) -> Tab_Signal {
	th := cx.desc.theme
	caption := strings.clone(title, cx.curr.allocator)
	width: f32 = TAB_PAD * 2
	if caption != "" {
		if run := text.shape_cached(cx.desc.text_system, caption, .Ui); run != nil {width += text.measure(run, th.metrics.text_base).x}
	}
	if closable {width += TAB_GAP + TAB_CLOSE}
	st := Style {
		w        = fit(min = width),
		h        = grow(),
		pad      = pad_xy(TAB_PAD, 0),
		gap      = TAB_GAP,
		align    = .Center,
		bg       = th.colors.tab_active_background if active else th.colors.tab_inactive_background,
		border   = th.colors.border,
		border_w = 1,
		sides    = {.Right},
	}
	if !active {st.hover = {bg = th.colors.ghost_element_hover}}
	b := open_box(cx, st, .Tab, {.Selected} if active else {}, id, loc)
	if b == nil {return {}}
	defer close_box(cx)
	s := Tab_Signal {
		signal = interact(cx, {.Hover, .Click}),
	}
	b.name = caption
	if l := add_box(cx, {text_color = th.colors.text if active else th.colors.text_muted}, .Label, 0, loc); l != nil {l.label = caption}
	if !closable {return s}

	shown := active || s.hovered
	look := Style {
		w      = px(TAB_CLOSE),
		h      = px(TAB_CLOSE),
		radius = th.metrics.radius_sm,
	}
	if shown {
		look.text_color = th.colors.icon_muted
		look.hover = {bg = th.colors.ghost_element_hover, text_color = th.colors.icon}
	}
	close := open_box(cx, look, .Button, {}, "close", loc)
	if close == nil {return s}
	defer close_box(cx)
	close.deco = Chrome_Glyph.Close
	close.name = strings.concatenate({"Close ", caption}, cx.curr.allocator)
	if shown {s.close_clicked = interact(cx, {.Hover, .Click}).clicked}
	return s
}

// ---------------------------------------------------------------------------
// The title bar.
// ---------------------------------------------------------------------------

// A custom title bar: a row at theme.metrics.title_bar_height with Window_Drag
// sense, so its empty space moves the window. Its children are ordinary boxes;
// interactive ones sit on top of the drag area, so they get the clicks.
//
// The end of the scope adds the window controls for the OS in cx.desc.os:
//   Windows  minimize, maximize or restore, close (46 px each, the close hover
//            red), with the Window_* senses, so the published hit regions give
//            the OS HTMINBUTTON, HTMAXBUTTON, HTCLOSE: snap layouts work
//   Linux    the same buttons; clicks become Window_Action values
//   macOS    nothing drawn: the native traffic lights, for which the bar
//            reserves a left inset
//
// On Windows the OS performs a press on a caption button itself, because the
// published region tells it the button is there; the button senses no Click,
// so the frame emits no Window_Action and the click cannot happen twice.
@(deferred_in_out = _title_bar_end)
title_bar :: proc(cx: ^Context, style := Style{}, loc := #caller_location) -> bool {
	th := cx.desc.theme
	st := style
	st.dir = .Row
	if st.w == {} {st.w = grow()}
	if st.h == {} {st.h = px(th.metrics.title_bar_height)}
	if st.align == .Start {st.align = .Center}
	if st.gap == 0 {st.gap = 8}
	if st.pad == {} {st.pad = {0, 0, 0, MAC_TRAFFIC_LIGHTS if cx.desc.os == .Mac else 8}}
	if st.bg == {} {st.bg = th.colors.title_bar_background if cx.input.active else th.colors.title_bar_inactive_background}
	if st.border == {} && st.border_w == 0 {st.border, st.border_w, st.sides = th.colors.border_variant, 1, {.Bottom}}
	if open_box(cx, st, .Title_Bar, {}, nil, loc) == nil {return false}
	interact(cx, {.Window_Drag})
	return true
}

@(private)
_title_bar_end :: proc(cx: ^Context, _: Style, loc: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	defer close_box(cx)
	if cx.desc.os == .Mac {return}
	if open_box(cx, {h = grow()}, .Group, {}, "window controls", loc) == nil {return}
	defer close_box(cx)
	th := cx.desc.theme
	controls := [3]Caption_Button {
		{"Minimize", .Minimize, .Window_Minimize, Minimize_Window{}},
		{"Restore", .Restore, .Window_Maximize, Toggle_Maximize{}} if cx.input.maximized else {"Maximize", .Maximize, .Window_Maximize, Toggle_Maximize{}},
		{"Close", .Close, .Window_Close, Close_Window{}},
	}
	for c in controls {
		look := Style {
			w          = px(CAPTION_BUTTON_WIDTH),
			h          = grow(),
			text_color = th.colors.icon,
			hover      = {bg = th.colors.ghost_element_hover},
			active     = {bg = th.colors.ghost_element_active},
		}
		if c.sense == .Window_Close {
			look.hover = {bg = th.colors.window_close_hover, text_color = CLOSE_HOVER_GLYPH}
			look.active = look.hover
		}
		b := open_box(cx, look, .Button, {}, c.name, loc)
		if b == nil {return}
		b.deco = c.glyph
		b.name = c.name
		senses := Senses{.Hover, c.sense}
		if cx.desc.os != .Windows {senses += {.Click}}
		if interact(cx, senses).clicked {append(&cx.actions_out, c.action)}
		close_box(cx)
	}
}

// Room for the native traffic lights at the left of a macOS title bar.
@(private = "file")
MAC_TRAFFIC_LIGHTS :: 80

// Windows 11's caption buttons are 46 px wide.
@(private = "file")
CAPTION_BUTTON_WIDTH :: 46

// The glyph on the close button's red hover, as Windows draws it.
@(private = "file")
CLOSE_HOVER_GLYPH :: Color{255, 255, 255, 255}

@(private = "file")
Caption_Button :: struct {
	name:   string,
	glyph:  Chrome_Glyph,
	sense:  Sense,
	action: Window_Action,
}
