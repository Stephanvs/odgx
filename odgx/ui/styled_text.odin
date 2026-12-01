package ui

import "base:runtime"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "odgx:draw"
import "odgx:text"

// Styled text: a label whose byte ranges paint in their own colors, with their
// own background and rules, and whose tagged ranges are links.
//
// A range changes paint and never metrics. The label is shaped, measured, and
// wrapped from its string and its style alone, as a plain label is, so a range
// never moves a glyph and a hover look on a range never moves a line.

// The most ranges one styled_label keeps. Limits.max_text_ranges bounds all
// of a build pass's together.
MAX_TEXT_RANGES_PER_LABEL :: 256

// The application's name for a link: any value it maps to an action. 0 = no
// link.
Text_Tag :: distinct u64

// What a range changes. nil leaves a field to the ranges before it and to the
// label: its text color, no background, and its style's underline and
// strikethrough. A set field wins over the label and over every range before
// it, so an explicit transparent background clears one that an earlier range
// set, and `underline = false` takes one away.
Text_Paint :: struct {
	text_color:    Maybe(Color),
	background:    Maybe(Color), // one rect per line, a line height tall, across the clusters the range paints
	underline:     Maybe(bool),
	strikethrough: Maybe(bool),
}

// Paint for the clusters of a styled_label that start in `bytes`. A cluster is
// painted whole: a ligature takes the look of the range its first byte is in.
// With a tag other than 0 those clusters are a link: they take the pointer,
// and a click on them reports the tag (Text_Signal).
//
// Ranges may overlap, in any order. Field by field, the last range in the
// slice that covers a cluster and sets the field decides it, and a field that
// no covering range sets comes from the label. A tag counts as set when it is
// not 0. So a search highlight that sets only a background layers over
// syntax colors that set only text colors.
Text_Range :: struct {
	bytes: text.Byte_Range,
	paint: Text_Paint,
	tag:   Text_Tag,
}

// A link of one styled label: the label's Id and the link's tag. Zero = none.
Text_Hit :: struct {
	label: Id,
	tag:   Text_Tag,
}

// What happened to the links of a styled label. 0 = nothing.
Text_Signal :: struct {
	// The link under the pointer. State, the same in every pass, and found
	// again against each pass's layout. While a button is held, only the link
	// it pressed is hovered, and only while the pointer is on it.
	hovered: Text_Tag,
	// The link a left press and its release both landed on. Input, reported
	// in the first pass only, so a handler runs once.
	clicked: Text_Tag,
}

// A label whose byte ranges paint differently. It lays out and is named
// exactly as ui.label(cx, s, style) is: its accessible name is all of `s`.
//
// The string and the ranges are copied into the frame, so both may be
// temporaries. A range must be in order (first <= end), end inside `s`, and
// start and end on UTF-8 boundaries; any other range is a programmer error,
// which asserts, and a build without asserts leaves it out. An empty range
// does nothing. The label keeps at most MAX_TEXT_RANGES_PER_LABEL ranges, and
// a build pass at most Limits.max_text_ranges; past either, the policy on
// Limits applies with Limit.Text_Ranges, and the label keeps the ranges
// before the one that did not fit, and all of its text.
//
// Paint: see Text_Range. A truncated label shows only the ranges of the
// clusters it keeps. Its ellipsis takes the label's own look, never a range's,
// and is no link. A wrapped line, like a truncated one, gives a range no
// background, rule, or link over the whitespace that hangs at its end.
//
// Links. A label with a tagged range has an Id, from `id` and the call site as
// a container's has, and a state slot: give a label built in a loop an `id`.
// Each run of a line's clusters that one tag covers takes the pointer, a line
// height tall; the rest of the label takes none, so a press there reaches
// what lies under it. A click needs the press and the release on the same
// link. The style's `cursor` shows over the links, and its hover and active
// looks follow them as a button's follow the button. A label with no tagged
// range has no Id and no slot, as a plain label has.
//
// A link's own hover look is the caller's: ranges that depend on `hovered`
// from the call before. A pass whose labels report another link under the
// pointer than the pass before is built again, so the look is drawn in the
// frame the pointer reaches the link.
//
// A link is reached by the pointer only. It is no tab stop and is not named
// on its own: give a link that leads somewhere a button too.
styled_label :: proc(cx: ^Context, s: string, ranges: []Text_Range, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> (signal: Text_Signal) {
	parent := current_box(cx).id
	b := add_box(cx, style, .Label, 0, loc)
	if b == nil {return}
	f := cx.curr
	b.label = strings.clone(s, f.allocator)
	kept := keep_ranges(cx, s, ranges, loc)
	if len(kept) == 0 {return}
	b.deco = Styled_Text{kept}
	for r in kept {
		if r.tag == 0 {continue}
		b.id = id_derive(parent, id, loc)
		b.senses = {.Hover, .Click}
		register(cx, b)
		break
	}
	if b.id == 0 {return}
	if cx.routed.hover_text.label == b.id {signal.hovered = cx.routed.hover_text.tag}
	if cx.routed.clicked_text.label == b.id {signal.clicked = cx.routed.clicked_text.tag}
	if signal.clicked != 0 {f.consumed_input = true}
	return
}

// The ranges a styled label keeps, copied into the frame arena (see
// styled_label).
@(private = "file")
keep_ranges :: proc(cx: ^Context, s: string, ranges: []Text_Range, loc: runtime.Source_Code_Location) -> []Text_Range {
	if len(ranges) == 0 {return nil}
	f := cx.curr
	kept, err := make([]Text_Range, min(len(ranges), MAX_TEXT_RANGES_PER_LABEL), f.allocator)
	if err != nil {return nil}
	n := 0
	for r in ranges {
		first, end := int(r.bytes.first), int(r.bytes.end)
		valid := first <= end && end <= len(s) && on_boundary(s, first) && on_boundary(s, end)
		assert(valid, "ui.styled_label: a range is reversed, ends past its text, or splits a UTF-8 sequence", loc)
		if !valid || first == end {continue}
		if n == len(kept) || f.text_ranges >= cx.limits.max_text_ranges {
			limit_hit(cx, .Text_Ranges)
			break
		}
		// Field by field into zeroed memory: the settle check compares the
		// copies byte for byte, so neither padding nor what an unset field
		// held may come from the caller's memory.
		copied := &kept[n]
		copied.bytes, copied.tag = r.bytes, r.tag
		if c, set := r.paint.text_color.?; set {copied.paint.text_color = c}
		if c, set := r.paint.background.?; set {copied.paint.background = c}
		if on, set := r.paint.underline.?; set {copied.paint.underline = on}
		if on, set := r.paint.strikethrough.?; set {copied.paint.strikethrough = on}
		n += 1
		f.text_ranges += 1
	}
	return kept[:n]
}

@(private = "file")
on_boundary :: proc(s: string, at: int) -> bool {
	return at == len(s) || utf8.rune_start(s[at])
}

// What the ranges of a styled label make of the clusters that start at one
// byte: paint draws with it, and collect takes the tag.
@(private)
Text_Look :: struct {
	color:         Color,
	background:    Color, // alpha 0 = none
	underline:     bool,
	strikethrough: bool,
	tag:           Text_Tag,
}

// The look of a styled label's bytes from `first` up to the next run's first.
@(private)
Look_Run :: struct {
	first: text.Byte_Offset,
	look:  Text_Look,
}

// The looks of a styled label's bytes, in byte order: the first run starts at
// byte 0, and each lasts up to the next one's first byte. The ranges' ends are
// the runs' edges, so each range covers a run whole or not at all. Each field
// of a run's look comes from the last range that covers it and sets the
// field, and from `base` when none does (see Text_Range). In `allocator`; nil
// when it cannot hold them.
@(private)
look_runs :: proc(ranges: []Text_Range, base: Text_Look, allocator: mem.Allocator) -> []Look_Run {
	edges, err := make([]text.Byte_Offset, 2 * len(ranges) + 1, allocator)
	if err != nil {return nil}
	for r, i in ranges {edges[2 * i + 1], edges[2 * i + 2] = r.bytes.first, r.bytes.end}
	slice.sort(edges)
	edges = slice.unique(edges)
	runs, runs_err := make([]Look_Run, len(edges), allocator)
	if runs_err != nil {return nil}
	for first, i in edges {
		look := base
		for r in ranges {
			if first < r.bytes.first || first >= r.bytes.end {continue}
			look.color = r.paint.text_color.? or_else look.color
			look.background = r.paint.background.? or_else look.background
			look.underline = r.paint.underline.? or_else look.underline
			look.strikethrough = r.paint.strikethrough.? or_else look.strikethrough
			if r.tag != 0 {look.tag = r.tag}
		}
		runs[i] = {first, look}
	}
	return runs
}

// The look of the cluster that starts at byte `at`: that of the last run that
// starts at or before it. A binary search, because the clusters of a line that
// reads right to left come in falling byte order.
@(private)
look_at :: proc(runs: []Look_Run, at: text.Byte_Offset) -> Text_Look {
	lo, hi := 1, len(runs)
	for lo < hi {
		mid := (lo + hi) / 2
		if runs[mid].first <= at {lo = mid + 1} else {hi = mid}
	}
	return runs[lo - 1].look
}

// A stretch of a line as paint shows it, in target px, with its look.
@(private)
Shown_Cell :: struct {
	left, right: f32,
	look:        Text_Look,
}

// The cells that line k of a styled label shows, left to right: each of its
// clusters (text.cluster_cells) where visible_line puts its glyphs, with the
// look of the run it starts in, less the whitespace that hangs at the end of a
// wrapped line and the clusters that truncation leaves out; and a truncated
// line's ellipsis, with `base`. In `allocator`; empty when it cannot hold
// them.
@(private)
shown_cells :: proc(lines: ^Label_Lines, k: int, v: Visible_Line, looks: []Look_Run, base: Text_Look, allocator: mem.Allocator) -> []Shown_Cell {
	line := lines.wrapped[k] if len(lines.wrapped) > 0 else lines.single
	if line.first_glyph == line.end_glyph {return nil}
	px := lines.size * lines.scale
	cells, err := text.cluster_cells(lines.run, line, px, allocator)
	if err != nil {return nil}
	shown, shown_err := make([dynamic]Shown_Cell, 0, len(cells) + 2, allocator)
	if shown_err != nil {return nil}
	// Where a truncated line's ellipsis is: before its text when it reads
	// right to left, after it otherwise. The other one is empty.
	before, after := Shown_Cell{v.left, v.text_left, base}, Shown_Cell{v.text_right, v.right, base}
	if before.right - before.left > 0.001 {append(&shown, before)}
	origin := v.pen + lines.run.glyphs[line.first_glyph].x_em * px
	for cell in cells {
		left, right := origin + cell.x0, origin + cell.x1
		if right <= left || left < v.text_left - 0.01 || right > v.text_right + 0.01 {continue}
		append(&shown, Shown_Cell{left, right, look_at(looks, cell.bytes.first)})
	}
	if after.right - after.left > 0.001 {append(&shown, after)}
	return shown[:]
}

// The run of cells from cells[at^] whose looks `same` finds equal to the
// first's: where it starts and ends, and the first's look. Moves `at` past it.
@(private)
next_run :: proc(cells: []Shown_Cell, at: ^int, same: proc(a, b: Text_Look) -> bool) -> (left, right: f32, look: Text_Look) {
	left, right, look = cells[at^].left, cells[at^].right, cells[at^].look
	at^ += 1
	for at^ < len(cells) && same(cells[at^].look, look) {
		right = cells[at^].right
		at^ += 1
	}
	return
}

@(private)
same_background :: proc(a, b: Text_Look) -> bool {
	return a.background == b.background
}

@(private)
same_rules :: proc(a, b: Text_Look) -> bool {
	return a.underline == b.underline && a.strikethrough == b.strikethrough && a.color == b.color
}

@(private)
same_tag :: proc(a, b: Text_Look) -> bool {
	return a.tag == b.tag
}

// The hit boxes of a styled label's links, in place of one for the label: one
// per run of a line's shown cells that one tag covers, a line box tall, with
// the label's Id, its senses, and the tag (Routing_Snapshot.text_tags). Edges
// on the pixels paint snaps them to, clipped to the label's rect and its
// ancestors' clip. Untagged text, the ellipsis, and hanging whitespace get
// none.
@(private)
collect_text_cells :: proc(cx: ^Context, f: ^Frame, i: Box_Index, ranges: []Text_Range, overlay: Id) {
	b := &f.boxes[i]
	lines, has_text := label_lines(cx, f, b)
	if !has_text {return}
	looks := look_runs(ranges, {}, f.allocator)
	if looks == nil {return}
	r := &f.routing
	scale := cx.input.scale
	bounds := draw.rect_intersect(b.rect, b.clip)
	for k in 0 ..< lines.count {
		line := visible_line(&lines, k)
		cells := shown_cells(&lines, k, line, looks, {}, f.allocator)
		for at := 0; at < len(cells); {
			left, right, look := next_run(cells, &at, same_tag)
			if look.tag == 0 {continue}
			top_left := draw.to_logical({math.round(left), math.round(line.top)}, scale)
			bottom_right := draw.to_logical({math.round(right), math.round(line.bottom)}, scale)
			rect := draw.rect_intersect(Rect{top_left, bottom_right}, bounds)
			if rect.min.x >= rect.max.x || rect.min.y >= rect.max.y {continue}
			if len(r.text_tags) == 0 {append(&r.text_tags, 0)}
			append(&r.text_tags, look.tag)
			append(&r.hitboxes, Hitbox{id = b.id, box = i, rect = rect, senses = b.senses, layer = b.layer, overlay = overlay, text_tag = Text_Tag_Index(len(r.text_tags) - 1)})
		}
	}
}
