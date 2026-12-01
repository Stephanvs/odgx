package ui

import "core:math"
import "odgx:draw"
import "odgx:text"

// Layout: Clay-style sizing (Fit, Fixed, Grow, Percent, each with min and max)
// on two axes, solved width first, so wrapped text knows its width before it
// reports its height. (RAD measures TextContent on Y with the X dimension; that
// cannot happen here.)
//
// Passes over each layer's tree. The base layer goes first, then overlay layers
// in order, so a menu can anchor to a rect the base layer produced this frame:
//
//   1. Widths, bottom-up. Fit = intrinsic width: a label's shaped width, or the
//      children's sum (main axis) or maximum (cross axis), including their
//      margins, plus the parent's padding and gaps.
//      Clamp to [min, max]. A wrapping row (dir = .Row_Wrap) measures as one
//      line that holds every child.
//   2. Widths, top-down. Percent takes a share of the parent's content box. Grow
//      children split the leftover space by weight. On overflow, Fit children
//      shrink toward their min, widest first; a label that shrinks truncates
//      with an ellipsis at paint time. A box that layout scrolls along this
//      axis (Box.scrolls) leaves its children at their measured sizes instead.
//      A floating box shares with nobody: it takes Percent and Grow of its
//      parent's rect when it is pinned in it (Float_Pin), else of the window.
//      A wrapping row has its final width here, so this is where it breaks its
//      children into lines (Box.line_start), once their Percent widths are
//      taken, and shares out the space of each line on its own.
//   3. Text. Labels with style.wrap are wrapped at their final width
//      (text.wrap); their lines go into Frame.lines.
//   4. Heights, bottom-up: pass 1 on Y, with wrapped heights. A wrapping row is
//      as tall as its lines.
//   5. Heights, top-down: pass 2 on Y. In a wrapping row a child fills its
//      line, not the row.
//   6. Positions, top-down. Flow along `dir` with `gap`, `justify`, and `align`
//      or the child's own `align_self`, line by line in a wrapping row.
//      A box shifts its children by Box.scroll, which the widget that scrolls
//      copied in during the build (a uniform_list writes the offset inside its
//      top row; layout never reaches back into the caller's List_State). A box
//      pinned in its parent goes by its insets from the parent's rect, which
//      the offset does not move. The other floating boxes are placed by their
//      point or anchor, then flipped to the other side or clamped to stay in
//      the window. Clip rects are intersected down the tree.
//      Rects stay fractional; paint snaps them to physical pixels.
//
// A box with an aspect ratio (Style.aspect) has one axis that follows the
// other (following_axis). The width follows in pass 1, from a Fixed height,
// which is known before any layout. The height follows in pass 4, from the
// final width. Passes 2 and 5 leave the axis that follows as it is.
//
// A picture (ui.picture) measures its content by its picture's ratio the same
// way: a Fit height from the final width, a Fit width from a Fixed height, or
// from the height of the last layout (Box.assumed) when its height is Grow or
// Percent. Unlike `aspect`, the parent may still stretch or shrink it, and its
// fit mode maps the picture into what it gets.
//
// A box that layout scrolls (Box.scrolls: scroll_view, tab_bar) cannot be
// placed in one go: how far it shifts its children depends on where they end
// up. So for such a box and every box inside it, pass 6 comes in three steps,
// and the boxes outside take only the last:
//
//   6a. Flow, top-down. The box places its children measured from its own top
//       left corner, and not scrolled. Every size is final by now.
//   6b. Scrolling, bottom-up. A box that layout scrolls gets the extent of
//       what it shows (Box.content). Its offset is brought inside that extent
//       and moved the least amount that shows a box that asked for it
//       (Box.reveal), views inside other views first. Its Scroll_Room and its
//       thumbs follow. All of this reads the positions of 6a, so no box is
//       placed twice.
//   6c. Rects in the window, top-down, for every box of the frame in one pass:
//       a box of 6a moves its children by its own corner less the offset 6b
//       resolved, and any other box flows them from its corner there.
//
// Each pass is a loop over a pre-order index list built once per frame, read
// forwards or backwards: no recursion, no allocation per box. About seven visits
// per box per pass, and three more for a box inside one that layout scrolls;
// the workbench has about 3,000 boxes.
//
// After the passes: any box whose `assumed` size (what a widget built against,
// such as a list's viewport height) differs from its final size by more than
// half a pixel sets Frame.size_mismatch, which earns the frame its second build
// pass. Final rects are copied into the boxes' slots, where the next pass's or
// frame's signals read them; a slot whose rect changes sets Frame.moved, which
// earns the second pass too (see Signal). A box that layout scrolls leaves what
// layout did with its offset in its slot (Scroll_Record), and sets
// Frame.scroll_adjusted when that is not what the build sent and read, which
// earns the second pass as well.
@(private)
layout :: proc(cx: ^Context, f: ^Frame) {
	order := paint_order(f)
	size := make([][2]f32, len(f.boxes), f.allocator)
	window := cx.input.size

	#reverse for i in order {measure(cx, f, size, i, 0)}
	for i in order {distribute(f, size, i, 0, window)}
	for i in order {
		if b := &f.boxes[i]; b.role == .Label && b.style.wrap && b.run != nil {
			first := len(f.lines)
			text.wrap(b.run, text_px(cx, b), size[i].x - pad_sum(&b.style, 0), &f.lines)
			b.lines = {u32(first), u32(len(f.lines))}
		}
	}
	#reverse for i in order {measure(cx, f, size, i, 1)}
	// The boxes that layout scrolls, and every box inside one: their children
	// are measured from their corner before any rect goes into the window.
	local := make([]bool, len(f.boxes), f.allocator)
	scrolling := false
	for i in order {
		distribute(f, size, i, 1, window)
		b := &f.boxes[i]
		local[i] = b.scrolls != {} || local[b.parent]
		scrolling ||= local[i]
	}
	if scrolling {
		for i in order {
			if local[i] {flow(f, size, i, {})}
		}
		// How far each of those boxes' subtrees reaches from the box's corner.
		reach := make([][2]f32, len(f.boxes), f.allocator)
		#reverse for i in order {
			if local[i] {resolve_scrolling(f, size, reach, i)}
		}
	}
	for i in order {place(f, size, i, window, local[i])}

	for i in order {
		b := &f.boxes[i]
		assumed := b.assumed
		if assumed != {} && (abs(assumed.x - size[i].x) > 0.5 || abs(assumed.y - size[i].y) > 0.5) {f.size_mismatch = true}
		if b.slot != nil {
			if b.slot.rect != b.rect {f.moved = true}
			b.slot.rect = b.rect
			if b.scrolls != {} {scroll_record(f, b, size[i])}
		}
	}
}

// Leaves what this layout did with the offset of `b`, a box that layout
// scrolls, in the box's slot, and sets Frame.scroll_adjusted when that is not
// what the pass was built with (see Scroll_Record). Every comparison is
// exact: a correction of a hundredth of a pixel is still one the build has
// not seen.
//
// An offset that only differs from the one in the last record is no reason
// for another pass. The build sent it and layout kept it, so a build that
// reads this record sends the same offset again: a scroll view adopts
// `applied` only where it equals what it sent, and a tab bar sends `applied`
// on.
@(private = "file")
scroll_record :: proc(f: ^Frame, b: ^Box, size: [2]f32) {
	now := Scroll_Record {
		measured  = true,
		requested = b.scroll,
		applied   = b.scrolled,
		max       = Logical(scroll_limit(b, size)),
		viewport  = Logical(size),
	}
	was := &b.slot.scroll
	if !was.measured || was.max != now.max || was.viewport != now.viewport || now.requested != now.applied {
		f.scroll_adjusted = true
	}
	was^ = now
}

// The largest offset of `b`, a box that layout scrolls and that is `size`
// large, on each axis: how far its content passes it. Zero on an axis whose
// content fits, and on one the box does not scroll.
@(private = "file")
scroll_limit :: proc(b: ^Box, size: [2]f32) -> (limit: [2]f32) {
	for axis in b.scrolls {limit[int(axis)] = max(b.content[int(axis)] - size[int(axis)], 0)}
	return
}

// Every box of the frame in paint order: layer by layer, and in pre-order
// within a layer. Boxes are appended in the order they open, which is pre-order
// for each layer's tree, so a stable sort by layer is all it takes.
@(private)
paint_order :: proc(f: ^Frame) -> []Box_Index {
	starts: [MAX_LAYERS + 1]int
	for b in f.boxes[1:] {starts[b.layer + 1] += 1}
	for l in 1 ..= MAX_LAYERS {starts[l] += starts[l - 1]}
	order := make([]Box_Index, len(f.boxes) - 1, f.allocator)
	for b, i in f.boxes[1:] {
		order[starts[b.layer]] = Box_Index(i + 1)
		starts[b.layer] += 1
	}
	return order
}

// Bottom-up on one axis: the box's own size from its content (a label's text,
// or its children, gaps, and padding), its Size, and its limits.
//
// A wrapping row is as wide as one line that holds every child, and as tall
// as its lines, which `wrap_lines` has marked by the time heights are
// measured. An axis that follows the other through `aspect` (following_axis)
// takes its length from that one in place of its content, within its own
// limits.
@(private = "file")
measure :: proc(cx: ^Context, f: ^Frame, size: [][2]f32, i: Box_Index, axis: int) {
	b := &f.boxes[i]
	content: f32
	#partial switch b.role {
	case .Label:
		if axis == 0 {
			// text.shape_cached asserts on an empty string, and an empty label has no width.
			if b.label != "" {b.run = text.shape_cached(cx.desc.text_system, b.label, b.style.font)}
			if b.run != nil {content = text.measure(b.run, text_px(cx, b)).x}
		} else {
			lines := max(int(b.lines[1] - b.lines[0]), 1)
			content = f32(lines) * text.line_metrics(cx.desc.text_system, b.style.font, text_px(cx, b)).line_height
		}
	case .Icon:
		content = text_px(cx, b)
	case .Image:
		content = picture_content(cx, b, size[i], axis)
	case:
		if axis == 1 && b.style.dir == .Row_Wrap {
			content = lines_height(f, size, i)
			break
		}
		main := axis == main_axis(&b.style)
		count := 0
		for c := b.first; c != 0; c = f.boxes[c].next {
			if f.boxes[c].style.float != nil {continue}
			outer := size[c][axis] + edge_sum(f.boxes[c].style.margin, axis)
			content = content + outer if main else max(content, outer)
			count += 1
		}
		if main && count > 1 {content += b.style.gap * f32(count - 1)}
	}
	content += pad_sum(&b.style, axis)
	s := axis_size(&b.style, axis)
	switch s.kind {
	case .Fit, .Grow:
		size[i][axis] = clamp_size(content, s)
	case .Fixed:
		size[i][axis] = clamp_size(s.value, s)
	case .Percent:
		size[i][axis] = clamp_size(0, s)
	}
	if following_axis(&b.style) == axis {
		if axis == 0 {
			size[i].x = clamp_size(clamp_size(b.style.h.value, b.style.h) * b.style.aspect, s)
		} else {
			size[i].y = clamp_size(size[i].x / b.style.aspect, s)
		}
	}
}

// The axis of a box with an aspect ratio (Style.aspect) that takes its length
// from the other one, or -1 for a box with no ratio and for one whose two
// lengths are both decided without it. The height follows unless it is Fixed.
// Beside a Fixed height a Fit width follows, and any other width is decided.
//
// `measure` gives that axis its length. `distribute` then leaves it alone: the
// axis is no Percent of the parent, it neither grows nor shrinks along the
// flow, and across the flow it is neither stretched nor cut to the space. The
// same holds for a floating box (float_size).
@(private = "file")
following_axis :: #force_inline proc(s: ^Style) -> int {
	if !(s.aspect > 0) {return -1}
	if s.h.kind != .Fixed {return 1}
	return 0 if s.w.kind == .Fit else -1
}

// How `child` sits across the flow of its parent `b`: by its own align_self,
// and with none by the parent's align.
@(private = "file")
cross_align :: #force_inline proc(b, child: ^Box) -> Align {
	return child.style.align_self.? or_else b.style.align
}

// Top-down on one axis: box `i` hands its content box to its children. Along
// its main axis Percent children take their share first, Grow children split
// what is left by weight, and on overflow Fit and Grow children shrink toward
// their minimum, widest first. Percent sizes use the parent's content box on
// both axes. Across the flow, Grow and stretched Fit children fill the space
// between their margins, and other Fit children shrink to that space. A child
// is stretched by its own align_self, or with none by the parent's align.
//
// A box that layout scrolls along `axis` (Box.scrolls) shrinks nothing there:
// what does not fit scrolls. Along its flow the children keep the sizes they
// have once Percent is taken, and Grow children still split space that is
// left over. Across its flow a Fit child keeps its own size and a Grow or
// stretched child is at least as long as the space.
//
// A wrapping row does both per line: see wrap_lines for its widths and
// stretch_lines for its heights. An axis that follows the other through
// `aspect` is left as `measure` made it (following_axis).
@(private = "file")
distribute :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, axis: int, window: Logical) {
	b := &f.boxes[i]
	if b.style.float != nil || b.parent == 0 {float_size(f, size, i, axis, window)}
	if b.first == 0 {return}
	inner := size[i][axis] - pad_sum(&b.style, axis)
	scrolls := Axis(axis) in b.scrolls

	if b.style.dir == .Row_Wrap {
		if axis == 0 {wrap_lines(f, size, i, inner, scrolls)} else {stretch_lines(f, size, i, inner)}
		return
	}

	if axis != main_axis(&b.style) {
		for c := b.first; c != 0; c = f.boxes[c].next {
			child := &f.boxes[c]
			if child.style.float != nil || following_axis(&child.style) == axis {continue}
			s := axis_size(&child.style, axis)
			available := inner - edge_sum(child.style.margin, axis)
			if scrolls {available = max(available, size[c][axis])}
			switch s.kind {
			case .Percent:
				size[c][axis] = clamp_size(s.value * inner, s)
			case .Grow:
				size[c][axis] = clamp_size(available, s)
			case .Fit:
				v := available if cross_align(b, child) == .Stretch else min(size[c][axis], available)
				size[c][axis] = clamp_size(v, s)
			case .Fixed:
			}
		}
		return
	}

	used: f32
	count := 0
	for c := b.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.style.float != nil {continue}
		if s := axis_size(&child.style, axis); s.kind == .Percent && following_axis(&child.style) != axis {size[c][axis] = clamp_size(s.value * inner, s)}
		used += size[c][axis] + edge_sum(child.style.margin, axis)
		count += 1
	}
	if count > 1 {used += b.style.gap * f32(count - 1)}
	fill_line(f, size, b.first, 0, axis, inner - used, count, scrolls)
}

// Shares out `space`, what one line has left along `axis`, among its `count`
// children in the flow: the siblings from `first` up to `stop`, where 0 runs
// to the last one. Grow children split space that is left over by weight, and
// one that reaches its maximum hands the rest of its share to the others. On
// overflow Fit and Grow children shrink toward their minimum, widest first,
// unless the line `keeps` its sizes, as that of a box that layout scrolls
// along `axis` does. The line of a box that does not wrap is all its children.
@(private = "file")
fill_line :: proc(f: ^Frame, size: [][2]f32, first, stop: Box_Index, axis: int, space: f32, count: int, keeps: bool) {
	free := space
	if free < 0 && keeps {return}

	// A growing round places all of `free` or pins a child at its maximum. A
	// shrinking round fits the row, pins a child at its minimum, or brings the
	// widest children down to the next width, which joins them with the
	// children there. So two rounds per child are enough.
	for _ in 0 ..= 2 * count {
		if abs(free) < 0.001 {break}
		if free > 0 {
			weight: f32
			for c := first; c != stop; c = f.boxes[c].next {
				if s := axis_size(&f.boxes[c].style, axis); can_grow(&f.boxes[c], axis, s, size[c][axis]) {weight += s.value}
			}
			if weight <= 0 {break}
			share := free
			for c := first; c != stop; c = f.boxes[c].next {
				s := axis_size(&f.boxes[c].style, axis)
				if !can_grow(&f.boxes[c], axis, s, size[c][axis]) {continue}
				grown := clamp_size(size[c][axis] + share * s.value / weight, s)
				free -= grown - size[c][axis]
				size[c][axis] = grown
			}
		} else {
			widest, second: f32 = 0, 0
			ties := 0
			for c := first; c != stop; c = f.boxes[c].next {
				if !can_shrink(&f.boxes[c], axis, size[c][axis]) {continue}
				switch v := size[c][axis]; {
				case v > widest:
					widest, second, ties = v, widest, 1
				case v == widest:
					ties += 1
				case v > second:
					second = v
				}
			}
			if ties == 0 {break}
			// Exactly `second` when the step reaches it, so the children there tie.
			level := max(widest + free / f32(ties), second)
			for c := first; c != stop; c = f.boxes[c].next {
				if size[c][axis] != widest || !can_shrink(&f.boxes[c], axis, widest) {continue}
				shrunk := max(level, axis_size(&f.boxes[c].style, axis).min)
				free += widest - shrunk
				size[c][axis] = shrunk
			}
		}
	}
}

// A child may pass the end of its line by this many logical px and still be
// in it: three children of a third each make one line, though their widths
// add up to a hair more than the row's.
@(private = "file")
LINE_SLACK :: 0.001

// Widths, top-down, for wrapping row `i`, whose own width is final: breaks its
// children into lines and shares out each line's space.
//
// A Percent child first takes its share of `inner`, the row's inner width, so
// lines break on the widths the children end up with and not on the nothing
// that a Percent child measures bottom-up. A line then takes each next child,
// at the width it has within its limits and with its margins and the gap,
// while that fits in `inner`. The first child that does not fit starts the
// next line, and gets Box.line_start. A child that is wider than `inner` has
// a line to itself.
//
// Each line is then filled on its own, as the one line of a Row is
// (fill_line): its Grow children split what the line has left, and a child
// alone on a line that is wider than `inner` shrinks toward its minimum. In a
// row that layout scrolls sideways (`scrolls`) such a child keeps its width.
// Filling a line never moves a child to another line.
//
// Nothing is allocated: a line is the run of siblings from one line start up
// to the next. A floating child is in no line.
@(private = "file")
wrap_lines :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, inner: f32, scrolls: bool) {
	b := &f.boxes[i]
	gap := b.style.gap
	line: Box_Index
	used: f32
	count := 0
	for c := b.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.style.float != nil {continue}
		if s := child.style.w; s.kind == .Percent {size[c].x = clamp_size(s.value * inner, s)}
		outer := size[c].x + edge_sum(child.style.margin, 0)
		if count > 0 && used + gap + outer > inner + LINE_SLACK {
			fill_line(f, size, line, c, 0, inner - used, count, scrolls)
			used, count = 0, 0
		}
		if count == 0 {
			child.line_start = true
			line = c
		} else {
			used += gap
		}
		used += outer
		count += 1
	}
	if count > 0 {fill_line(f, size, line, 0, 0, inner - used, count, scrolls)}
}

// One line of a wrapping row, from child `first` on: how tall the line is,
// which is its tallest child with its margins, and the child that starts the
// line after it, or 0 after the last line. Reads the line starts that
// wrap_lines marked and the heights as they are when it is called. `first`
// starts a line, or is the row's first child, which may float.
@(private = "file")
line_extent :: proc(f: ^Frame, size: [][2]f32, first: Box_Index) -> (height: f32, next: Box_Index) {
	open := false
	for c := first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.style.float != nil {continue}
		if open && child.line_start {return height, c}
		open = true
		height = max(height, size[c].y + edge_sum(child.style.margin, 1))
	}
	return height, 0
}

// How tall the lines of wrapping row `i` are together, with `line_gap`
// between two lines and without the row's padding. Bottom-up, after text is
// wrapped, so a line holds a wrapped label at its full height.
@(private = "file")
lines_height :: proc(f: ^Frame, size: [][2]f32, i: Box_Index) -> (height: f32) {
	b := &f.boxes[i]
	for line := b.first; line != 0; {
		tallest, next := line_extent(f, size, line)
		height += tallest
		if next != 0 {height += b.style.line_gap}
		line = next
	}
	return
}

// Heights, top-down, for wrapping row `i`. A Percent child takes its share of
// `inner`, the row's inner height, and counts at that height in its line.
// Then the Grow children and the stretched Fit children of each line fill
// that line between their margins, not the row. A line is as tall as its
// tallest child, so nothing in it is cut to fit, and filling it leaves it as
// tall as it was: `flow` finds the same lines.
@(private = "file")
stretch_lines :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, inner: f32) {
	b := &f.boxes[i]
	for c := b.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if s := child.style.h; s.kind == .Percent && child.style.float == nil && following_axis(&child.style) != 1 {
			size[c].y = clamp_size(s.value * inner, s)
		}
	}
	for line := b.first; line != 0; {
		height, next := line_extent(f, size, line)
		for c := line; c != next; c = f.boxes[c].next {
			child := &f.boxes[c]
			if child.style.float != nil || following_axis(&child.style) == 1 {continue}
			s := child.style.h
			if s.kind == .Grow || (s.kind == .Fit && cross_align(b, child) == .Stretch) {
				size[c].y = clamp_size(height - edge_sum(child.style.margin, 1), s)
			}
		}
		line = next
	}
}

// A root or a floating box has no siblings to share space with. A box pinned
// in its parent takes its length from the parent's, which is final by now:
// layout walks parents first. Every other one takes Grow and Percent of the
// window. Float_Fill_Window is the window, and a Float_Beside that stretches
// is as long as its anchor's side.
//
// An axis that follows the other through `aspect` (following_axis) keeps the
// length `measure` gave it, in every placement but Float_Fill_Window: two
// pinned edges do not span it and a Float_Beside does not stretch it.
@(private = "file")
float_size :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, axis: int, window: Logical) {
	b := &f.boxes[i]
	s := axis_size(&b.style, axis)
	if _, fills := b.style.float.(Float_Fill_Window); fills {
		size[i][axis] = window[axis]
		return
	}
	if following_axis(&b.style) == axis {return}
	#partial switch v in b.style.float {
	case Float_Pin:
		size[i][axis] = pin_size(v, &b.style, axis, size[b.parent][axis], size[i][axis])
		return
	case Float_Beside:
		if v.align == .Stretch && axis != side_axis(v.side) {
			if anchor, unusable := anchor_box(f, i, v.anchor); unusable == nil {
				size[i][axis] = clamp_size(size[anchor][axis], s)
				return
			}
		}
	}
	#partial switch s.kind {
	case .Grow:
		size[i][axis] = clamp_size(window[axis], s)
	case .Percent:
		size[i][axis] = clamp_size(s.value * window[axis], s)
	}
}

// The length on `axis` of a box pinned in a parent that is `parent` long there
// (see Float_Pin). `measured` is the length its content and its Size gave it.
@(private = "file")
pin_size :: proc(pin: Float_Pin, style: ^Style, axis: int, parent, measured: f32) -> f32 {
	s := axis_size(style, axis)
	start, end := pin_insets(pin, axis)
	// What the insets and the margins leave of the parent. A free edge leaves all of it.
	room := parent - edge_sum(style.margin, axis) - (start.? or_else 0) - (end.? or_else 0)
	if start != nil && end != nil {return clamp_size(room, s)}
	#partial switch s.kind {
	case .Percent:
		return clamp_size(s.value * parent, s)
	case .Grow:
		return clamp_size(room, s)
	}
	return measured
}

// The insets of a pinned box's leading and trailing edge on `axis`.
@(private = "file")
pin_insets :: proc(pin: Float_Pin, axis: int) -> (start, end: Maybe(f32)) {
	if axis == 0 {return pin.left, pin.right}
	return pin.top, pin.bottom
}

// Whether box `b`, `v` long on `axis` with Size `s` there, takes a share of
// the space its line has left: a Grow child in the flow that is below its
// maximum. Not on an axis that follows the other through `aspect`.
@(private = "file")
can_grow :: proc(b: ^Box, axis: int, s: Size, v: f32) -> bool {
	return b.style.float == nil && s.kind == .Grow && s.value > 0 && (s.max <= 0 || v < s.max) && following_axis(&b.style) != axis
}

// Whether box `b`, `v` long on `axis`, gives way when its line overflows: a
// Fit or Grow child in the flow that is above its minimum. Not on an axis
// that follows the other through `aspect`.
@(private = "file")
can_shrink :: proc(b: ^Box, axis: int, v: f32) -> bool {
	s := axis_size(&b.style, axis)
	return b.style.float == nil && (s.kind == .Fit || s.kind == .Grow) && v > s.min && following_axis(&b.style) != axis
}

// The children of box `i` flow along its main axis, spread by `justify` and
// placed across by `align` or their own `align_self`, from the box's padded
// origin. `corner` is what their rects are measured from: the box's top left
// corner in the window less the offset its children are scrolled by, which
// gives rects in the window, or zero, which gives rects measured from the
// box's own corner and not scrolled (see `place` for which box takes which).
// A floating child gets no rect here.
//
// A wrapping row flows line by line (flow_line). The lines stack from the
// top of its padded origin with `line_gap` between them, each as tall as its
// tallest child with its margins, and whatever height the row has beyond
// its lines stays free under the last one.
//
// Along an axis that layout scrolls, only space that is left over is spread:
// content that overflows starts at the padded origin, where an offset of zero
// shows its start.
@(private = "file")
flow :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, corner: Logical) {
	b := &f.boxes[i]
	b.scrolled = b.scroll
	if b.first == 0 {return}

	inner := size[i] - {pad_sum(&b.style, 0), pad_sum(&b.style, 1)}
	origin := cast([2]f32)corner + {b.style.pad[3], b.style.pad[0]}
	if b.style.dir != .Row_Wrap {
		flow_line(f, size, b, b.first, 0, origin, inner)
		return
	}
	for line := b.first; line != 0; {
		height, next := line_extent(f, size, line)
		flow_line(f, size, b, line, next, origin, {inner.x, height})
		origin.y += height + b.style.line_gap
		line = next
	}
}

// Gives one line of box `b` its rects: the children in the flow from `first`
// up to `stop`, where 0 runs to the last one. The line starts at `origin` and
// has `room`: along the flow that is the space `justify` spreads once the
// children, their margins, and the gaps are taken, and across it the space
// each child is aligned in. For a box that does not wrap, the line is all its
// children and the room is its content box. For a wrapping row, the room is
// the row's inner width and the height of that line.
//
// Space_Around and Space_Evenly add their shares to the gap, and place the
// first child half a share or a whole one in. All three Space modes spread
// only space that is left over, and place like Start when there is none.
@(private = "file")
flow_line :: proc(f: ^Frame, size: [][2]f32, b: ^Box, first, stop: Box_Index, origin, room: [2]f32) {
	main := main_axis(&b.style)
	cross := 1 - main

	used: f32
	count := 0
	for c := first; c != stop; c = f.boxes[c].next {
		if f.boxes[c].style.float != nil {continue}
		used += size[c][main] + edge_sum(f.boxes[c].style.margin, main)
		count += 1
	}
	if count > 1 {used += b.style.gap * f32(count - 1)}
	free := room[main] - used
	if Axis(main) in b.scrolls {free = max(free, 0)}
	gap := b.style.gap
	cursor := origin[main]
	switch b.style.justify {
	case .Start:
	case .Center:
		cursor += free / 2
	case .End:
		cursor += free
	case .Space_Between:
		if count > 1 && free > 0 {gap += free / f32(count - 1)}
	case .Space_Around:
		if count > 0 && free > 0 {
			gap += free / f32(count)
			cursor += free / f32(count) / 2
		}
	case .Space_Evenly:
		if count > 0 && free > 0 {
			gap += free / f32(count + 1)
			cursor += free / f32(count + 1)
		}
	}

	for c := first; c != stop; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.style.float != nil {continue}
		margin := child.style.margin
		pos := [2]f32{margin[3], margin[0]}
		pos[main] += cursor
		pos[cross] += origin[cross]
		cross_free := room[cross] - size[c][cross] - edge_sum(margin, cross)
		if Axis(cross) in b.scrolls {cross_free = max(cross_free, 0)}
		switch cross_align(b, child) {
		case .Start, .Stretch:
		case .Center:
			pos[cross] += cross_free / 2
		case .End:
			pos[cross] += cross_free
		}
		child.rect = {Logical(pos), Logical(pos + size[c])}
		cursor += size[c][main] + edge_sum(margin, main) + gap
	}
}

// Bottom-up, for a box that layout scrolls and every box inside one:
// `reach[i]`, how far the subtree of box `i` reaches from the box's top left
// corner, and for a box that layout scrolls, everything that follows from it.
// Reads the rects `flow` left in those boxes, which are measured from each
// parent's corner and not scrolled.
//
// A box reaches as far as its own size, and as far as its children in the
// flow do, unless it clips. So a child that overflows its own fixed size still
// counts in the view around it, and a clipping child counts as its rect. A
// floating child is not part of the flow and counts nowhere.
//
// A box that layout scrolls then gets, in this order:
//   content   what it shows: its children with their margins and its own
//             padding after them, or what a child shows past that
//   scrolled  Box.scroll brought into [0, content - size] on the axes it
//             scrolls and zero on the other, then moved to show Box.reveal
//   room      the sides on which content is still out of view
//   thumbs    the length and the place of each thumb it was built with
// Views inside a view come first, so the view around them reads where they
// ended up.
@(private = "file")
resolve_scrolling :: proc(f: ^Frame, size: [][2]f32, reach: [][2]f32, i: Box_Index) {
	b := &f.boxes[i]
	pad := b.style.pad
	// How far the children's boxes reach, and where the flow ends: the
	// children with their margins. Both from this box's corner, unscrolled.
	shown: [2]f32
	flow_end := [2]f32{pad[3], pad[0]}
	for c := b.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.style.float != nil {continue}
		after := [2]f32{child.style.margin[1], child.style.margin[2]}
		for axis in 0 ..< 2 {
			shown[axis] = max(shown[axis], child.rect.min[axis] + reach[c][axis])
			flow_end[axis] = max(flow_end[axis], child.rect.max[axis] + after[axis])
		}
	}
	reach[i] = size[i]
	if !b.style.clip {
		for axis in 0 ..< 2 {reach[i][axis] = max(size[i][axis], shown[axis] - b.scroll[axis])}
	}
	if b.scrolls == {} {return}

	b.content = {max(flow_end.x + pad[1], shown.x), max(flow_end.y + pad[2], shown.y)}
	limit := scroll_limit(b, size[i])
	for axis in 0 ..< 2 {
		// Written so that an offset that is not a number comes out as zero.
		b.scrolled[axis] = min(b.scroll[axis], limit[axis]) if b.scroll[axis] > 0 else 0
	}
	if b.reveal != 0 {reveal(f, size, i, limit)}

	room: Scroll_Room
	for axis in b.scrolls {
		a := int(axis)
		before, after := Side.Left, Side.Right
		if axis == .Y {before, after = .Top, .Bottom}
		if b.scrolled[a] > 0 {room += {before}}
		if b.scrolled[a] < limit[a] - 0.01 {room += {after}}
	}
	// A row of tabs moves sideways by the vertical wheel too.
	if b.scrolls == {.X} && .Scroll_Y in b.flags {
		if .Left in room {room += {.Top}}
		if .Right in room {room += {.Bottom}}
	}
	b.scroll_room = room

	place_thumbs(f, size, i, limit)
}

// Moves the offset of scrolling box `i` the least amount that brings its
// Box.reveal inside its padding, on the axes it scrolls: nothing when the
// box is in view already, and to the box's start when the box is longer than
// the view. The target must be in the flow of `i`: reached through no
// floating box, which the scrolling does not move.
//
// The target's rect is followed up through its parents, which are measured
// from each parent's corner and shifted by each parent's own offset. Those
// offsets are final: a view between the two was resolved before this one.
@(private = "file")
reveal :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, limit: [2]f32) {
	b := &f.boxes[i]
	target := &f.boxes[b.reveal]
	if target.style.float != nil {return}
	rect := target.rect
	p := target.parent
	for ; p != i && p != 0; p = f.boxes[p].parent {
		through := &f.boxes[p]
		if through.style.float != nil {return}
		rect = draw.rect_offset(rect, through.rect.min - through.scrolled)
	}
	if p != i {return}
	pad := b.style.pad
	for axis in b.scrolls {
		a := int(axis)
		before, after := pad[3], pad[1]
		if axis == .Y {before, after = pad[0], pad[2]}
		// The offsets that put the target's start at the view's start and its end at the view's end.
		at_start := rect.min[a] - before
		at_end := rect.max[a] - (size[i][a] - after)
		v := b.scrolled[a]
		if at_start < v {
			v = at_start
		} else if at_end > v {
			v = min(at_end, at_start)
		}
		b.scrolled[a] = clamp(v, 0, limit[a])
	}
}

// Gives each thumb of scrolling box `i` (Box_Flag.Thumb, built by
// scroll_view) its length and its place along its track, from this layout:
// the box's size, its content, and the offset just resolved. A thumb on an
// axis where nothing overflows gets no size, and `place` hides it.
//
// A thumb is a box pinned in its view (see thumb_style). What is written here
// is its length along its axis and the inset of its leading edge, and `place`
// then puts it where any pinned box goes.
@(private = "file")
place_thumbs :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, limit: [2]f32) {
	b := &f.boxes[i]
	thumbs: [2]Box_Index
	for c := b.first; c != 0; c = f.boxes[c].next {
		if .Thumb in f.boxes[c].flags {thumbs[thumb_axis(&f.boxes[c].style)] = c}
	}
	shows := [2]bool{thumbs[0] != 0 && limit[0] > THUMB_MIN_OVERFLOW, thumbs[1] != 0 && limit[1] > THUMB_MIN_OVERFLOW}
	for axis in 0 ..< 2 {
		c := thumbs[axis]
		if c == 0 {continue}
		if !shows[axis] {
			size[c] = {}
			continue
		}
		thumb := &f.boxes[c]
		track := thumb_track(b.style.pad, size[i][axis], axis, &f.boxes[thumbs[1 - axis]].style if shows[1 - axis] else nil)
		start, length := thumb_span(axis_size(&thumb.style, axis).min, track, f64(size[i][axis]), f64(b.content[axis]), f64(b.scrolled[axis]))
		size[c][axis] = length
		pin, _ := thumb.style.float.(Float_Pin)
		if axis == 0 {pin.left = b.style.pad[3] + start} else {pin.top = b.style.pad[0] + start}
		thumb.style.float = pin
	}
}

// Top-down, in paint order: box `i` gets its clip from its parent and, when it
// is a root or floats, its rect in the window. Then its children in the flow
// get theirs. A floating box inherits its parent's clip too: an overlay's
// parent is its layer's root, whose clip is the window, and a thumb stays
// inside the containers that clip the box it scrolls.
//
// `flowed` says that `flow` has been here: the box is one that layout scrolls
// or is inside one, its children's rects are measured from its corner, and the
// offset it shifts them by is resolved (Box.scrolled). They move by its corner
// less that offset. Any other box shifts its children by Box.scroll as its
// widget wrote it, so it flows them here, straight into the window.
//
// Either way a box in the flow has its rect in the window once its parent was
// visited, and a root or a floating box once it was visited itself. anchor_box
// states that rule for a box that is placed by another.
@(private = "file")
place :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, window: Logical, flowed: bool) {
	b := &f.boxes[i]
	if b.parent == 0 {
		b.rect = {{}, Logical(size[i])}
		b.clip = {{}, window}
	} else {
		parent := &f.boxes[b.parent]
		b.clip = draw.rect_intersect(parent.clip, parent.rect) if parent.style.clip else parent.clip
		if b.style.float != nil {
			b.rect = float_rect(f, i, Logical(size[i]), window)
			// A thumb of an axis on which nothing overflows: no rect, and no
			// clip to paint anything in.
			if .Thumb in b.flags && size[i] == {} {b.rect, b.clip = {}, {}}
		}
	}
	if !flowed {
		flow(f, size, i, b.rect.min - b.scroll)
		return
	}
	origin := b.rect.min - b.scrolled
	for c := b.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.style.float == nil {child.rect = draw.rect_offset(child.rect, origin)}
	}
}

// Where floating box `i` goes: by its insets inside its parent's rect when it
// is pinned there, else by its point or anchor, flipped to the other side of
// it or clamped so that it stays inside the window. A box whose anchor cannot
// be used (anchor_box) goes to the window's top left corner. Such an anchor's
// rect is not read: until `place` reaches a box, its rect is not one in the
// window.
@(private = "file")
float_rect :: proc(f: ^Frame, i: Box_Index, size: Logical, window: Logical) -> Rect {
	b := &f.boxes[i]
	at: Logical
	switch v in b.style.float {
	case Float_At_Point:
		at = v.point
		for axis in 0 ..< 2 {
			if at[axis] + size[axis] > window[axis] {at[axis] = v.point[axis] - size[axis]}
		}
	case Float_Below:
		if anchor, unusable := anchor_box(f, i, v.anchor); unusable == nil {
			other := &f.boxes[anchor]
			at = {other.rect.min.x, other.rect.max.y}
			if at.y + size.y > window.y {at.y = other.rect.min.y - size.y}
		}
	case Float_Window_Top_Center:
		at = {(window.x - size.x) / 2, (window.y - size.y) / 5}
	case Float_Fill_Window:
	case Float_Pin:
		return pin_rect(v, b.style.margin, f.boxes[b.parent].rect, size)
	case Float_Beside:
		if anchor, unusable := anchor_box(f, i, v.anchor); unusable == nil {at = beside_point(v, f.boxes[anchor].rect, size, window)}
	}
	for axis in 0 ..< 2 {at[axis] = clamp(at[axis], 0, max(window[axis] - size[axis], 0))}
	return {at, at + size}
}

// Where a pinned box of `size` goes inside `parent`, its parent's rect (see
// Float_Pin).
@(private = "file")
pin_rect :: proc(pin: Float_Pin, margin: Edges, parent: Rect, size: Logical) -> Rect {
	at: Logical
	for axis in 0 ..< 2 {
		start, end := pin_insets(pin, axis)
		before, after := margin[3], margin[1]
		if axis == 1 {before, after = margin[0], margin[2]}
		if leading, pinned := start.?; pinned {
			at[axis] = parent.min[axis] + leading + before
		} else if trailing, held := end.?; held {
			at[axis] = parent.max[axis] - trailing - after - size[axis]
		} else {
			at[axis] = (parent.min[axis] + before + parent.max[axis] - after - size[axis]) / 2
		}
	}
	return {at, at + size}
}

// The top left corner of a box of `size` beside `anchor` (see Float_Beside),
// before it is moved back inside the window.
@(private = "file")
beside_point :: proc(v: Float_Beside, anchor: Rect, size, window: Logical) -> (at: Logical) {
	across := side_axis(v.side)
	along := 1 - across
	switch v.align {
	case .Start, .Stretch:
		at[along] = anchor.min[along]
	case .Center:
		at[along] = (anchor.min[along] + anchor.max[along] - size[along]) / 2
	case .End:
		at[along] = anchor.max[along] - size[along]
	}
	before := anchor.min[across] - v.gap - size[across]
	after := anchor.max[across] + v.gap
	// The gap is the same on both sides, so the window's room there decides.
	room_before := anchor.min[across]
	room_after := window[across] - anchor.max[across]
	if v.side == .Top || v.side == .Left {
		at[across] = after if before < 0 && room_after > room_before else before
	} else {
		at[across] = before if after + size[across] > window[across] && room_before > room_after else after
	}
	return
}

// The axis along which `side` lies off its box: 0 for Left and Right, 1 for
// Top and Bottom.
@(private = "file")
side_axis :: proc(side: Side) -> int {
	return 0 if side == .Left || side == .Right else 1
}

// The anchor a floating box is placed by, when its placement names one.
@(private)
float_anchor :: proc(float: Float) -> (anchor: Id, anchored: bool) {
	#partial switch v in float {
	case Float_Below:
		return v.anchor, true
	case Float_Beside:
		return v.anchor, true
	}
	return 0, false
}

// The box that `anchor` names for floating box `i` to be placed by, or why
// there is none to use: no box of the frame has that Id, or layout reaches it
// after `i`. Layout walks the boxes in paint order, parents first, both when
// it hands out sizes (`distribute`) and when it puts rects in the window
// (`place`), and a box in the flow gets each when its parent is visited. So
// the anchor has both once the box that lays it out came before `i`: its
// parent, or itself when it floats or is a root. Before that its size is not
// final and its rect is none in the window: it is zero, or, inside a box that
// layout scrolls, still the one `flow` measured from its parent's corner.
// Scrolling does not change the rule: every offset is resolved before the
// first rect goes into the window.
@(private)
anchor_box :: proc(f: ^Frame, i: Box_Index, anchor: Id) -> (at: Box_Index, unusable: Maybe(Unanchored_Reason)) {
	if anchor == 0 {return 0, .Not_Built}
	for &other, k in f.boxes[1:] {
		if other.id != anchor {continue}
		at = Box_Index(k + 1)
		by := at if other.style.float != nil || other.parent == 0 else other.parent
		if f.boxes[by].layer < f.boxes[i].layer || (f.boxes[by].layer == f.boxes[i].layer && by < i) {return at, nil}
		return 0, .Laid_Out_Later
	}
	return 0, .Not_Built
}

// The text size of a label or an icon in logical px, with the theme's default
// for a zero style.text_size.
@(private)
text_px :: proc(cx: ^Context, b: ^Box) -> f32 {
	if b.style.text_size > 0 {return b.style.text_size}
	return cx.desc.theme.metrics.icon_size if b.role == .Icon else cx.desc.theme.metrics.text_base
}

@(private = "file")
axis_size :: proc(s: ^Style, axis: int) -> Size {
	return s.w if axis == 0 else s.h
}

// The axis the children of a box with style `s` flow along: 1 for a column,
// and 0 for a row, whether it wraps or not.
@(private)
main_axis :: proc(s: ^Style) -> int {
	return 1 if s.dir == .Column else 0
}

// Edges are top, right, bottom, left.
@(private = "file")
edge_sum :: proc(edges: Edges, axis: int) -> f32 {
	return edges[3] + edges[1] if axis == 0 else edges[0] + edges[2]
}

@(private)
pad_sum :: proc(s: ^Style, axis: int) -> f32 {
	return edge_sum(s.pad, axis)
}

// The minimum wins over the maximum when they disagree.
@(private)
clamp_size :: proc(v: f32, s: Size) -> f32 {
	r := v
	if s.max > 0 {r = min(r, s.max)}
	return max(r, s.min, 0)
}

// Fills f.routing, the Routing_Snapshot the next frame's input is routed
// against: hit boxes and focus stops in paint order (layer, then pre-order),
// clipped by their ancestors, and the Dispatch boxes with their parent links.
// It copies what routing will need out of each box while the box is valid
// (rect, senses, Scroll_Room, the axes it scrolls on, key context), so that
// `route` never reads a box. A styled label with links records a hit box per
// link cell in place of its own (collect_text_cells). What the build declared
// about drags is in the snapshot already (Drag_Box). Each record gets its
// box's top left corner here, not clipped, which a press on a drag source is
// measured from.
// Also fills Window_Out.regions from boxes with window
// senses and the interactive boxes on top of them. A title bar with more than
// MAX_HIT_REGIONS such boxes is a programmer error (assert): dropping one
// would turn a button into a place that drags the window. A window with no
// window senses publishes no regions: every point of it is Client.
@(private)
collect :: proc(cx: ^Context, f: ^Frame) {
	r := &f.routing
	node_of := make([]u32, len(f.boxes), f.allocator)
	for i in paint_order(f) {
		b := &f.boxes[i]
		if b.layer == TOOLTIP_LAYER {break}
		parent_node := node_of[b.parent]
		if .Dispatch in b.flags {
			node_of[i] = u32(len(r.dispatch))
			append(&r.dispatch, Dispatch_Node{id = b.id, box = i, parent = parent_node, key_context = b.key_context})
		} else {
			node_of[i] = parent_node
		}
		if b.role == .Dialog && .Focus_Scope in b.flags {r.modal, r.modal_layer = b.id, b.layer}
		// A disabled control takes a press whether or not it senses anything.
		if b.senses == {} && .Disabled not_in b.flags {continue}
		// A thumb that layout hid: nothing overflows on its axis.
		if .Thumb in b.flags && b.rect == {} {continue}
		overlay := f.boxes[f.layer_roots[b.layer]].id if b.layer > 0 else 0
		// A styled label senses only through its links: their cells are its hit boxes.
		if styled, ok := b.deco.(Styled_Text); ok {
			collect_text_cells(cx, f, i, styled.ranges, overlay)
			continue
		}
		room := b.scroll_room
		if .Scroll in b.senses && b.flags & {.Scroll_X, .Scroll_Y} == {} && b.scrolls == {} {room = ~Scroll_Room{}}
		// The Scroll flags add the vertical axis for a row of tabs, which moves
		// sideways by the vertical wheel, and name the axis of a uniform_list.
		axes := b.scrolls
		if .Scroll_X in b.flags {axes += {.X}}
		if .Scroll_Y in b.flags {axes += {.Y}}
		append(&r.hitboxes, Hitbox{id = b.id, box = i, rect = draw.rect_intersect(b.rect, b.clip), senses = b.senses, room = room, axes = axes, layer = b.layer, overlay = overlay, disabled = .Disabled in b.flags})
		if .Focus in b.senses {
			scope: Id
			for p := i; p != 0; p = f.boxes[p].parent {
				if .Focus_Scope in f.boxes[p].flags {
					scope = f.boxes[p].id
					break
				}
			}
			append(&r.focus_order, Focus_Stop{id = b.id, box = i, scope = scope, layer = b.layer})
		}
	}
	for root, layer in f.layer_roots[1:] {
		if root != 0 && .Dismiss_Outside in f.boxes[root].flags {r.dismiss_outside[layer + 1] = f.boxes[root].id}
	}
	for &declared in r.drag_boxes {declared.origin = f.boxes[declared.box].rect.min}
	collect_regions(cx, r)
}

@(private = "file")
WINDOW_SENSES :: Senses{.Window_Drag, .Window_Minimize, .Window_Maximize, .Window_Close}

// Window_Out.regions, topmost first: every box with a window sense, and every
// box that takes or blocks the pointer over one of them, as Client. Hit boxes
// are in paint order, so walking them backwards puts a button before the title
// bar it sits on, and a modal's scrim before both.
@(private = "file")
collect_regions :: proc(cx: ^Context, r: ^Routing_Snapshot) {
	out := &cx.out
	out.region_count = 0
	windowed := false
	for &h in r.hitboxes {
		if h.senses & WINDOW_SENSES != {} {
			windowed = true
			break
		}
	}
	if !windowed {return}
	#reverse for &h in r.hitboxes {
		zone: Hit_Zone
		switch {
		case .Window_Close in h.senses:
			zone = .Close
		case .Window_Maximize in h.senses:
			zone = .Maximize
		case .Window_Minimize in h.senses:
			zone = .Minimize
		case .Window_Drag in h.senses:
			zone = .Caption
		case h.senses & {.Click, .Drag, .Block, .Focus} == {} || !over_window_box(r, h.rect):
			continue
		}
		assert(out.region_count < MAX_HIT_REGIONS, "ui: more boxes on the title bar than Window_Out holds hit regions")
		out.regions[out.region_count] = {painted_rect(h.rect, cx.input.scale), zone}
		out.region_count += 1
	}
}

// `r` as paint draws it: each edge snapped to a whole physical pixel, in
// logical px. The OS asks about physical pixels, so a region covers exactly
// the pixels its box is painted on, at any scale.
@(private = "file")
painted_rect :: proc(r: Rect, scale: f32) -> Rect {
	t := draw.rect_to_target(r, scale)
	return {draw.to_logical({math.round(t.min.x), math.round(t.min.y)}, scale), draw.to_logical({math.round(t.max.x), math.round(t.max.y)}, scale)}
}

@(private = "file")
over_window_box :: proc(r: ^Routing_Snapshot, rect: Rect) -> bool {
	for &h in r.hitboxes {
		if h.senses & WINDOW_SENSES == {} {continue}
		overlap := draw.rect_intersect(rect, h.rect)
		if overlap.min.x < overlap.max.x && overlap.min.y < overlap.max.y {return true}
	}
	return false
}
