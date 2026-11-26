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
//      Clamp to [min, max].
//   2. Widths, top-down. Percent takes a share of the parent's content box. Grow
//      children split the leftover space by weight. On overflow, Fit children
//      shrink toward their min, widest first; a label that shrinks truncates
//      with an ellipsis at paint time.
//   3. Text. Labels with style.wrap are wrapped at their final width
//      (text.wrap); their lines go into Frame.lines.
//   4. Heights, bottom-up: pass 1 on Y, with wrapped heights.
//   5. Heights, top-down: pass 2 on Y.
//   6. Positions, top-down. Flow along `dir` with `gap`, `justify`, and `align`.
//      A scrolling box offsets its children by Box.scroll, which the scrolling
//      widget copied in during the build (a uniform_list writes the offset
//      inside its top row; layout never reaches back into the caller's
//      List_State). Float boxes are placed by their anchor, then flipped to the
//      other side or clamped to stay in the window.
//      Rects stay fractional; paint snaps them to physical pixels.
//   7. Clips: intersect clip rects down the tree; record content extents.
//
// Each pass is a loop over a pre-order index list built once per frame, read
// forwards or backwards: no recursion, no allocation per box. About seven visits
// per box per pass; the workbench has about 3,000 boxes.
//
// After the passes: any box whose `assumed` size (what a widget built against,
// such as a list's viewport height) differs from its final size by more than
// half a pixel sets Frame.size_mismatch, which earns the frame its second build
// pass. Final rects and content extents are copied into the boxes' slots, where
// the next pass's or frame's signals read them; a slot whose rect changes sets
// Frame.moved, which earns the second pass too (see Signal).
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
	for i in order {distribute(f, size, i, 1, window)}
	for i in order {place(f, size, i, window)}

	for i in order {
		b := &f.boxes[i]
		assumed := b.assumed
		if assumed != {} && (abs(assumed.x - size[i].x) > 0.5 || abs(assumed.y - size[i].y) > 0.5) {f.size_mismatch = true}
		if b.slot != nil {
			if b.slot.rect != b.rect {f.moved = true}
			b.slot.rect = b.rect
			b.slot.content = b.content
		}
	}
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
	case:
		main := axis == main_axis(&b.style)
		count := 0
		for c := b.first; c != 0; c = f.boxes[c].next {
			if f.boxes[c].float != nil {continue}
			outer := size[c][axis] + edge_sum(f.boxes[c].style.margin, axis)
			content = content + outer if main else max(content, outer)
			count += 1
		}
		if main && count > 1 {content += b.style.gap * f32(count - 1)}
	}
	content += pad_sum(&b.style, axis)
	b.content[axis] = content
	s := axis_size(&b.style, axis)
	switch s.kind {
	case .Fit, .Grow:
		size[i][axis] = clamp_size(content, s)
	case .Fixed:
		size[i][axis] = clamp_size(s.value, s)
	case .Percent:
		size[i][axis] = clamp_size(0, s)
	}
}

// Top-down on one axis: box `i` hands its content box to its children. Along
// its main axis Percent children take their share first, Grow children split
// what is left by weight, and on overflow Fit and Grow children shrink toward
// their minimum, widest first. Percent sizes use the parent's content box on
// both axes. Across the flow, Grow and stretched Fit children fill the space
// between their margins, and other Fit children shrink to that space.
@(private = "file")
distribute :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, axis: int, window: Logical) {
	b := &f.boxes[i]
	if b.float != nil || b.parent == 0 {float_size(b, size, i, axis, window)}
	if b.first == 0 {return}
	inner := size[i][axis] - pad_sum(&b.style, axis)

	if axis != main_axis(&b.style) {
		for c := b.first; c != 0; c = f.boxes[c].next {
			child := &f.boxes[c]
			if child.float != nil {continue}
			s := axis_size(&child.style, axis)
			available := inner - edge_sum(child.style.margin, axis)
			switch s.kind {
			case .Percent:
				size[c][axis] = clamp_size(s.value * inner, s)
			case .Grow:
				size[c][axis] = clamp_size(available, s)
			case .Fit:
				v := available if b.style.align == .Stretch else min(size[c][axis], available)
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
		if child.float != nil {continue}
		if s := axis_size(&child.style, axis); s.kind == .Percent {size[c][axis] = clamp_size(s.value * inner, s)}
		used += size[c][axis] + edge_sum(child.style.margin, axis)
		count += 1
	}
	if count > 1 {used += b.style.gap * f32(count - 1)}
	free := inner - used
	if free < 0 && b.role == .Tab_List {return} // overflow scrolls at the measured sizes

	// A growing round places all of `free` or pins a child at its maximum. A
	// shrinking round fits the row, pins a child at its minimum, or brings the
	// widest children down to the next width, which joins them with the
	// children there. So two rounds per child are enough.
	for _ in 0 ..= 2 * count {
		if abs(free) < 0.001 {break}
		if free > 0 {
			weight: f32
			for c := b.first; c != 0; c = f.boxes[c].next {
				if s := axis_size(&f.boxes[c].style, axis); can_grow(&f.boxes[c], s, size[c][axis]) {weight += s.value}
			}
			if weight <= 0 {break}
			share := free
			for c := b.first; c != 0; c = f.boxes[c].next {
				s := axis_size(&f.boxes[c].style, axis)
				if !can_grow(&f.boxes[c], s, size[c][axis]) {continue}
				grown := clamp_size(size[c][axis] + share * s.value / weight, s)
				free -= grown - size[c][axis]
				size[c][axis] = grown
			}
		} else {
			widest, second: f32 = 0, 0
			ties := 0
			for c := b.first; c != 0; c = f.boxes[c].next {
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
			for c := b.first; c != 0; c = f.boxes[c].next {
				if size[c][axis] != widest || !can_shrink(&f.boxes[c], axis, widest) {continue}
				shrunk := max(level, axis_size(&f.boxes[c].style, axis).min)
				free += widest - shrunk
				size[c][axis] = shrunk
			}
		}
	}
}

// A root or a floating box has no parent to share space with: Grow and Percent
// are taken of the window, and Float_Fill_Window is the window.
@(private = "file")
float_size :: proc(b: ^Box, size: [][2]f32, i: Box_Index, axis: int, window: Logical) {
	if _, fill := b.float.(Float_Fill_Window); fill {
		size[i][axis] = window[axis]
		return
	}
	s := axis_size(&b.style, axis)
	#partial switch s.kind {
	case .Grow:
		size[i][axis] = clamp_size(window[axis], s)
	case .Percent:
		size[i][axis] = clamp_size(s.value * window[axis], s)
	}
}

@(private = "file")
can_grow :: proc(b: ^Box, s: Size, v: f32) -> bool {
	return b.float == nil && s.kind == .Grow && s.value > 0 && (s.max <= 0 || v < s.max)
}

@(private = "file")
can_shrink :: proc(b: ^Box, axis: int, v: f32) -> bool {
	s := axis_size(&b.style, axis)
	return b.float == nil && (s.kind == .Fit || s.kind == .Grow) && v > s.min
}

// Top-down: the children of box `i` flow along its main axis from its padded,
// scrolled origin, spread by `justify` and placed across by `align`. Also sets
// each child's clip from the clip it inherits. A floating child inherits it
// too: an overlay's parent is its layer's root, whose clip is the window, and
// a list's thumb stays inside the containers that clip the list.
@(private = "file")
place :: proc(f: ^Frame, size: [][2]f32, i: Box_Index, window: Logical) {
	b := &f.boxes[i]
	if b.parent == 0 {
		b.rect = {{}, Logical(size[i])}
		b.clip = {{}, window}
	} else if b.float != nil {
		b.rect = float_rect(f, b, Logical(size[i]), window)
	}
	child_clip := draw.rect_intersect(b.clip, b.rect) if b.style.clip else b.clip
	if b.first == 0 && b.role != .Tab_List {return}

	main := main_axis(&b.style)
	cross := 1 - main
	inner := size[i] - {pad_sum(&b.style, 0), pad_sum(&b.style, 1)}

	used: f32
	count := 0
	for c := b.first; c != 0; c = f.boxes[c].next {
		if f.boxes[c].float != nil {continue}
		used += size[c][main] + edge_sum(f.boxes[c].style.margin, main)
		count += 1
	}
	if count > 1 {used += b.style.gap * f32(count - 1)}
	free := inner[main] - used
	if b.role == .Tab_List {
		place_tab_scroll(f, b, size, main, inner[main], max(-free, 0))
		free = max(free, 0) // justify only the space left over in a scrolling strip
	}
	origin := cast([2]f32)(b.rect.min - b.scroll) + {b.style.pad[3], b.style.pad[0]}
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
	}

	for c := b.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		child.clip = child_clip
		if child.float != nil {continue}
		margin := child.style.margin
		pos := [2]f32{margin[3], margin[0]}
		pos[main] += cursor
		pos[cross] += origin[cross]
		cross_free := inner[cross] - size[c][cross] - edge_sum(margin, cross)
		switch b.style.align {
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

// Where a floating box goes, flipped to the other side of its anchor point or
// clamped so that it stays inside the window.
@(private = "file")
float_rect :: proc(f: ^Frame, b: ^Box, size: Logical, window: Logical) -> Rect {
	at: Logical
	switch v in b.float {
	case Float_At_Point:
		at = v.point
		for axis in 0 ..< 2 {
			if at[axis] + size[axis] > window[axis] {at[axis] = v.point[axis] - size[axis]}
		}
	case Float_Below:
		for &other in f.boxes[1:] {
			if other.id == v.anchor {
				at = {other.rect.min.x, other.rect.max.y}
				if at.y + size.y > window.y {at.y = other.rect.min.y - size.y}
				break
			}
		}
	case Float_Window_Top_Center:
		at = {(window.x - size.x) / 2, (window.y - size.y) / 5}
	case Float_Fill_Window:
	}
	for axis in 0 ..< 2 {at[axis] = clamp(at[axis], 0, max(window[axis] - size[axis], 0))}
	return {at, at + size}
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

@(private)
main_axis :: proc(s: ^Style) -> int {
	return 0 if s.dir == .Row else 1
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
// (rect, senses, Scroll_Room, key context), so that `route` never reads a box.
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
		room := b.scroll_room
		if .Scroll in b.senses && b.flags & {.Scroll_X, .Scroll_Y} == {} {room = ~Scroll_Room{}}
		append(&r.hitboxes, Hitbox{id = b.id, box = i, rect = draw.rect_intersect(b.rect, b.clip), senses = b.senses, room = room, layer = b.layer, overlay = f.boxes[f.layer_roots[b.layer]].id if b.layer > 0 else 0, disabled = .Disabled in b.flags})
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
