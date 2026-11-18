package ui

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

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
) -> Signal {
	th := cx.desc.theme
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

	b := open_box(cx, st, .Button, {.Disabled} if disabled else {}, id, loc)
	if b == nil {return {}}
	defer close_box(cx)
	owner := cx.stack[len(cx.stack) - 1]
	s := interact(cx, {.Hover} if disabled else {.Hover, .Click, .Focus})
	text := strings.clone(label, cx.curr.allocator)
	b.name = strings.clone(name, cx.curr.allocator) if name != "" else text

	if icon != ICON_NONE {
		bytes, n := utf8.encode_rune(rune(icon))
		if c := add_box(cx, {text_color = look.icon, hover = {text_color = look.icon_hover}, active = {text_color = look.icon_hover}}, .Icon, 0, loc); c != nil {
			c.label = strings.clone(string(bytes[:n]), cx.curr.allocator)
			c.fade_from = owner
		}
	}
	if text != "" {
		if c := add_box(cx, {text_color = look.text, hover = {text_color = look.text_hover}, active = {text_color = look.text_hover}}, .Label, 0, loc); c != nil {
			c.label = text
			c.fade_from = owner
		}
	}

	if disabled {
		s.pressed, s.clicked, s.double_clicked, s.right_clicked = false, false, false, false
		return s
	}
	if declare_action(cx, action_of(Std.Activate)) {s.clicked = true}
	if take_focus || s.pressed {request_focus(cx, s.id, .Explicit)}
	return s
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
		// The box paints no text; the look is here so the box's fades run for
		// the label and icon that borrow them.
		l.box = {hover = {text_color = c.text_muted}, active = {text_color = c.text_muted}}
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
	compose:       [64]u8, // IME composition, drawn at the caret, not yet in `bytes`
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

// A single-line text field (role Text_Field, accessible name = placeholder).
// While focused it declares the TextInput context, receives coalesced text and
// IME composition, and handles the editing actions, clipboard included:
// Copy and Cut emit Clipboard_Write; Paste emits Clipboard_Read and inserts
// when the Clipboard_Event arrives. It publishes its caret rect for the IME.
// take_focus = true moves focus here this frame, outranking a modal's autofocus
// and an overlay's focus restore.
text_field :: proc(
	cx: ^Context,
	f: ^Text_Field,
	placeholder := "",
	take_focus := false,
	style := Style{},
	id: Id_Source = nil,
	loc := #caller_location,
) -> Field_Signal {
	// b := open_box(...role = .Text_Field, senses {Hover, Click, Drag, Focus, Text_Input})
	// key context CTX_TEXT_INPUT; handlers for the editing actions via action()
	// if take_focus || s.pressed { request_focus(cx, b.id, .Explicit) }
	// if focused: apply cx.routed.text (text_field_insert), IME compose/commit,
	//             each editing action (text_field_edit), clipboard events
	//             click and drag: caret from text.hit_byte on the shaped string
	// b.deco = Edit_Decoration{caret, anchor, compose range, scroll_x, blink phase}
	// blink: visible = ((now - slot.blink_epoch_ns) / caret_blink_ms) % 2 == 0,
	//        deadline = next phase change, until caret_blink_timeout_ms of no input
	unimplemented()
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
// accent is one step. A word is a run of letters, digits, and underscores.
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
// the timeline is full the oldest state goes.
@(private = "file")
field_replace :: proc(f: ^Text_Field, lo, hi: int, with: []u8) -> bool {
	if lo == hi && len(with) == 0 {return false}
	if f.undo_len == 0 {
		f.undo[0] = field_snapshot(f)
		f.undo_len = 1
	}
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

@(private)
is_word_rune :: proc(c: rune) -> bool {
	return c == '_' || unicode.is_letter(c) || unicode.is_digit(c)
}

// The start of the word before `at`, past any spaces and punctuation.
@(private = "file")
prev_word :: proc(s: string, at: int) -> int {
	i := at
	for in_word in ([2]bool{false, true}) {
		for i > 0 {
			c, width := utf8.decode_last_rune_in_string(s[:i])
			if is_word_rune(c) != in_word {break}
			i -= width
		}
	}
	return i
}

// The end of the word after `at`, past any spaces and punctuation.
@(private = "file")
next_word :: proc(s: string, at: int) -> int {
	i := at
	for in_word in ([2]bool{false, true}) {
		for i < len(s) {
			c, width := utf8.decode_rune_in_string(s[i:])
			if is_word_rune(c) != in_word {break}
			i += width
		}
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
	// apply routed scroll and drag to state.top_row/top_offset; clamp to count
	// handle the List context's selection actions; set reveal
	// if reveal: adjust top_row so selected is inside the viewport
	// viewport := slot.rect height (last layout); b.assumed = that size
	// state.visible = {top_row, min(count, top_row + ceil((viewport + top_offset) / row_height) + 1)}
	// open the content box: children are placed at (row - top_row) * row_height - top_offset
	// b.scroll = {0, top_offset}; b.scroll_room = .Top while a row or part of one is above
	// the viewport, .Bottom while one is below. The list knows; layout sees only the built rows.
	unimplemented()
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
	// close the content box; attach Scrollbar_Decoration; close the list box
	unimplemented()
}

// Zed's ListItem: a full-width row that is transparent until hovered (ghost
// element colors), filled when selected, and outlined with border_focused when
// selected inside a focused list. Read its signal with ui.interact inside.
@(deferred_in_out = _list_item_end)
list_item :: proc(cx: ^Context, selected := false, disabled := false, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	unimplemented()
}

@(private)
_list_item_end :: proc(cx: ^Context, _: bool, _: bool, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	unimplemented()
}

// Moves the selection by `delta` rows, clamped to [0, count), and asks the next
// build to reveal it. Pure.
list_move :: proc(state: ^List_State, delta: int, count: int) {
	unimplemented()
}

// Back to the top with the first row selected. Pure.
list_reset :: proc(state: ^List_State) {
	unimplemented()
}

// ---------------------------------------------------------------------------
// Tabs.
// ---------------------------------------------------------------------------

Tab_Signal :: struct {
	using signal:  Signal,
	close_clicked: bool,
}

// A row of tabs (role Tab_List) at theme.metrics.tab_bar_height, scrolling
// sideways when the tabs overflow.
@(deferred_in_out = _tab_bar_end)
tab_bar :: proc(cx: ^Context, style := Style{}, loc := #caller_location) -> bool {
	unimplemented()
}

@(private)
_tab_bar_end :: proc(cx: ^Context, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	unimplemented()
}

// Zed's Tab: tab_active_background when active, tab_inactive_background
// otherwise, a close button that shows on hover or when active.
tab :: proc(cx: ^Context, title: string, active: bool, closable := true, id: Id_Source = nil, loc := #caller_location) -> Tab_Signal {
	unimplemented()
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
@(deferred_in_out = _title_bar_end)
title_bar :: proc(cx: ^Context, style := Style{}, loc := #caller_location) -> bool {
	unimplemented()
}

@(private)
_title_bar_end :: proc(cx: ^Context, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	unimplemented()
}
