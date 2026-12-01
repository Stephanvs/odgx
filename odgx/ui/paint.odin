package ui

import "core:math"
import "odgx:draw"
import "odgx:text"

// Animation and paint run once per frame, after the final build pass.

// Steps every registered box's fades with real elapsed time (cx.dt), not
// 1/refresh rate. In each frame a fade first moves toward the target it had
// in the previous frame, by the time since that frame, however long: that
// time passed under that target. If its target is different in this frame,
// it then starts toward the new one from where it now is, with no further
// step in this frame. So a fade that a long gap interrupts finishes, a fade
// that starts after an idle period starts at its beginning, a press released
// one frame later paints part of its active look, and a hover that turns on
// and off in successive frames still moves. With hover_fade_ms = 0 every look
// is instant.
//
//   hot target    = the box is in the post-layout hover stack, has Hover or
//                   Click, and modality is Pointer
//   active target = ix.held[.Left] == id
//   focus target  = ix.focused == id && ix.focus_visible
//   open target   = 1 while an overlay is open, from 0 in the frame it opens
//                   (see opens_overlay)
//   t += (previous target - t) * (1 - exp2(-cx.dt / tau)),  tau = theme.metrics.hover_fade_ms
//   snap to the targets once no box that reads the fades (the box, and the
//   boxes whose fade_from names it) paints differently at t than at the
//   targets: the fade has made its last visible change
//
// A box in its first frame starts settled (t = target), so a new box never
// requests frames; RAD marks every new box as animating. Returns true while
// any value is still moving. A blinking caret is a timer (Next_Frame.deadline_ns),
// not an animation, and stops after theme.metrics.caret_blink_timeout_ms of no input.
//
// Targets describe the owner's interaction even when only a child styles that state.
@(private)
animate :: proc(cx: ^Context) -> bool {
	ix := &cx.ix
	r := &cx.routed
	f := cx.curr
	th := cx.desc.theme
	tau := th.metrics.hover_fade_ms
	step := f32(1) if tau <= 0 else 1 - math.pow(f32(2), -cx.dt * 1000 / tau)
	// Per box that owns a slot: where its fades go, and whether a box that
	// reads them still paints differently there.
	targets := make([][3]f32, len(f.boxes), f.allocator)
	changing := make([]bool, len(f.boxes), f.allocator)
	for &b, i in f.boxes {
		// A container can call interact after building its children. Resolve
		// their owners in parent-first order once all senses are known.
		if parent := b.fade_from; parent != 0 {
			if b.senses != {} {
				b.fade_from = 0
			} else if owner := f.boxes[parent].fade_from; owner != 0 {
				b.fade_from = owner
			}
		}
		slot := b.slot
		if slot == nil {continue}
		hovered := false
		if ix.modality == .Pointer && b.senses & {.Hover, .Click} != {} {
			for id in r.hover[:r.hover_len] {
				if id == b.id {hovered = true}
			}
		}
		targets[i] = {
			1 if hovered else 0,
			1 if ix.held[.Left] == b.id else 0,
			1 if ix.focused == b.id && ix.focus_visible else 0,
		}
		for t, k in ([3]^f32{&slot.hot_t, &slot.active_t, &slot.focus_t}) {
			if slot.born_frame == cx.frame || tau <= 0 {
				t^ = targets[i][k]
			} else {
				t^ += (slot.fade_targets[k] - t^) * step
			}
		}
		slot.fade_targets = targets[i]
	}
	for &b, i in f.boxes {
		owner := Box_Index(i) if b.fade_from == 0 else b.fade_from
		slot := f.boxes[owner].slot
		if slot == nil || changing[owner] {continue}
		now := painted_colors(th, &b, {slot.hot_t, slot.active_t, slot.focus_t})
		end := painted_colors(th, &b, targets[owner])
		if b.style.border_w == 0 {now[1], end[1] = {}, {}}
		if b.role != .Label && b.role != .Icon && b.role != .Image {now[2], end[2] = {}, {}}
		changing[owner] = now != end
	}
	moving := false
	for &b, i in f.boxes {
		if b.slot == nil {continue}
		if changing[i] {
			moving = true
		} else {
			b.slot.hot_t, b.slot.active_t, b.slot.focus_t = targets[i][0], targets[i][1], targets[i][2]
		}
		if !opens_overlay(f, &b) {continue}
		slot := b.slot
		if slot.born_frame == cx.frame {
			slot.open_t = 1 if tau <= 0 else 0
		} else {
			slot.open_t += (1 - slot.open_t) * step
		}
		// Past this, the overlay's alpha is within one 8-bit step of opaque.
		if slot.open_t > 0.996 {slot.open_t = 1}
		if slot.open_t < 1 {moving = true}
	}
	return moving
}

// The box an overlay opens with: the first box under its layer's root (a
// menu, a modal's scrim). It and everything inside it fade in by Slot.open_t,
// over hover_fade_ms like every other fade, from the frame it is first built.
// The preview of a drag is no such box: it shows at once, under the pointer.
@(private = "file")
opens_overlay :: proc(f: ^Frame, b: ^Box) -> bool {
	return b.layer > 0 && b.parent != 0 && f.boxes[b.parent].parent == 0 && b.slot != nil && .Drag_Preview not_in b.flags
}

// The fill, border, and text colors of `b` with its looks mixed in at fades
// `t` (hot, active, focus): what paint_box draws with.
@(private = "file")
painted_colors :: proc(th: ^Theme, b: ^Box, t: [3]f32) -> (c: [3]Color) {
	default_text: Color
	#partial switch b.role {
	case .Label: default_text = th.colors.text
	case .Icon:  default_text = th.colors.icon
	case .Image: default_text = {255, 255, 255, 255} // a picture's tint: white leaves it as it is
	}
	c = {b.style.bg, b.style.border.? or_else th.colors.border, b.style.text_color.? or_else default_text}
	for look, k in ([3]Paint_Delta{b.style.hover, b.style.active, b.style.focused}) {
		c[0] = mix(c[0], look.bg, t[k])
		c[1] = mix(c[1], look.border, t[k])
		c[2] = mix(c[2], look.text_color, t[k])
	}
	return
}

// What a built-in widget asks paint to draw beyond its box's style. A tagged
// union instead of a draw callback: paint switches on it, and adding a variant
// makes the compiler point at the switch. A list's scrollbar is no decoration:
// its thumb is a box, which can be hovered and dragged.
Decoration :: union {
	Edit_Decoration,
	Styled_Text,
	Picture_Decoration,
}

// The ranges of a styled_label that it kept, copied into the frame arena:
// what paint draws its text with, and where collect finds its links.
Styled_Text :: struct {
	ranges: []Text_Range,
}

Edit_Decoration :: struct {
	paint: Field_Paint,
	caret:         int, // byte offsets into the label
	anchor:        int,
	compose:       [2]int, // IME composition range, underlined
	scroll_x:      f32,
	caret_visible: bool, // blink phase, decided from time in the build
	placeholder:   bool, // the label is the placeholder: paint it muted
}

// Emits the frame's draw.List from the final pass, in paint order: layer by
// layer, each layer's tree in pre-order. Converts logical px to target px with
// draw.to_target and the window scale, and snaps rect edges to whole pixels so
// 1 px borders stay 1 px at 100%, 125%, and 150%. This procedure is where
// Logical values leave the ui package: nothing reaches the List unconverted,
// because the List does not accept the type.
//
// Per box:
//   clip    snap(draw.rect_to_target(b.clip, scale)), pushed with the first
//           instance that uses it; equal neighbors share an index
//   shadows from style.shadows, in caller order
//   fill    bg, mixed toward hover.bg by hot_t, toward active.bg by active_t,
//           toward focused.border by focus_t; one Rect instance with border,
//           radius, and Border_* flags from style.sides
//   label   text glyphs: text.glyph_key_for at the physical size and pen x, then
//           text.glyph; Deferred sets f.deferred_glyphs (the frame asks for
//           another, and the text completes there), Failed skips the glyph, asks
//           for no frame, and reports nothing. Truncate with "…" when the run
//           overflows and wrap is off; one line per Frame.lines entry when wrapped.
//           Each line sits across the box by style.text_align (visible_line),
//           and its underline and strikethrough follow its glyphs. A styled
//           label paints each line's range backgrounds first, then its glyphs
//           in their ranges' colors, then each range's rules
//           (paint_styled_line).
//   opacity style.opacity and an opening overlay's Slot.open_t, times the
//           parent's, scale the alpha of everything the box and its subtree
//           emit, by draw.fade: this frame's instances here, a retained draw
//           through Cmd_Retained.opacity. Each instance is faded once.
//   limits  at max_instances, or with the clip table full, record
//           Limit.Instances or Limit.Clips in f.over_limit and stop emitting;
//           the frame shows what fit.
//   decoration (caret, selection, composition underline)
//   picture one Image instance of a picture box's picture (picture_instance),
//           tinted by its painted text color; Deferred asks for another frame
//   canvas  splice the recording: each of its transforms composed with the
//           canvas origin and the scale and pushed once (a Canvas_Xform_Index
//           becomes a draw.Xform_Index here and nowhere else), its instances
//           given that index, its retained draws as Cmd_Retained, all clipped
//           to the canvas
//
// The hash that decides `present` covers everything emitted here.
@(private)
paint :: proc(cx: ^Context) {
	f := cx.curr
	scale := cx.input.scale
	size_px := [2]i32{i32(math.round(cx.input.size.x * scale)), i32(math.round(cx.input.size.y * scale))}
	draw.list_reset(&f.draw, size_px, cx.desc.theme.colors.background)
	opacity := make([]f32, len(f.boxes), f.allocator)
	for i in paint_order(f) {
		b := &f.boxes[i]
		opacity[i] = opacity[b.parent] if b.parent != 0 else 1
		if opens_overlay(f, b) {opacity[i] *= b.slot.open_t}
		if own, set := b.style.opacity.?; set {
			assert(!math.is_nan(own), "ui: Style.opacity is NaN", b.loc)
			opacity[i] *= 1 if math.is_nan(own) else clamp(own, 0, 1)
		}
		first := len(f.draw.instances)
		stopped := paint_box(cx, f, b)
		if stopped == nil && b.canvas != 0 {stopped = paint_canvas(cx, f, b, opacity[i])}
		// What a limit stopped is shown as far as it got, faded like the rest.
		if opacity[i] < 1 {
			for &inst in f.draw.instances[first:] {inst = draw.fade(inst, opacity[i])}
		}
		if limit, full := stopped.?; full {
			limit_hit(cx, limit)
			return
		}
	}
}

// The limit that stopped it, if one did: the frame then shows what fit.
@(private = "file")
paint_box :: proc(cx: ^Context, f: ^Frame, b: ^Box) -> Maybe(Limit) {
	scale := cx.input.scale
	th := cx.desc.theme
	clip_px := snap(draw.rect_to_target(b.clip, scale))
	if clip_px.min.x >= clip_px.max.x || clip_px.min.y >= clip_px.max.y {return nil}
	rect := snap(draw.rect_to_target(b.rect, scale))
	// A caret can extend past the last glyph or occupy an empty label.
	bounds := rect
	if edit, ok := b.deco.(Edit_Decoration); ok && edit.caret_visible {
		bounds.max.x += max(1, math.round(edit.paint.caret_width * scale))
	}
	visible := draw.rect_intersect(bounds, clip_px)
	if len(b.style.shadows) == 0 && (visible.min.x >= visible.max.x || visible.min.y >= visible.max.y) {return nil}
	radius := b.style.radius * scale

	for shadow in b.style.shadows {
		r := snap(draw.rect_to_target(draw.rect_offset(b.rect, shadow.offset), scale))
		emit(f, draw.shadow_instance(r, radius, shadow.blur * scale, shadow.spread * scale, shadow.color), clip_px) or_return
	}

	fades: [3]f32
	if slot := b.slot if b.fade_from == 0 else f.boxes[b.fade_from].slot; slot != nil {fades = {slot.hot_t, slot.active_t, slot.focus_t}}
	colors := painted_colors(th, b, fades)
	bg, border, text_color := colors[0], colors[1], colors[2]
	border_px := max(1, math.floor(b.style.border_w * scale)) if b.style.border_w > 0 && border.a > 0 else 0
	if bg.a > 0 || (border_px > 0 && border.a > 0) {
		inst := draw.rect_instance(rect, bg, radius, border, border_px)
		for side in b.style.sides {inst.flags += {SIDE_FLAGS[side]}}
		emit(f, inst, clip_px) or_return
	}
	#partial switch b.role {
	case .Label:
		edit, editing := b.deco.(Edit_Decoration)
		if editing && edit.placeholder {text_color = edit.paint.placeholder}
		if editing {paint_selection(cx, f, b, edit, clip_px) or_return}
		paint_label(cx, f, b, clip_px, text_color) or_return
		if editing {paint_caret(cx, f, b, edit, clip_px) or_return}
		return nil
	case .Icon:
		return paint_icon(cx, f, b, clip_px, text_color)
	case .Image:
		if inst, drawn := picture_instance(cx, b, text_color); drawn {return emit(f, inst, clip_px)}
	}
	return nil
}

// Pushes `inst` clipped to `clip` (target px), or returns the limit that
// refuses it. A clip enters the list only with an instance that uses it, so a
// box that draws nothing changes nothing in the list, and its hash stays the
// same.
@(private = "file")
emit :: proc(f: ^Frame, inst: draw.Instance, clip: draw.Rect) -> Maybe(Limit) {
	clipped := inst
	clipped.clip = push_clip(f, clip) or_return
	if !draw.push(&f.draw, clipped) {return .Instances}
	return nil
}

// draw.push_clip, with a full table reported instead of stopping the program.
// The table holds as many entries as a Clip_Index counts, and a clip equal to
// the last one shares its entry.
@(private = "file")
push_clip :: proc(f: ^Frame, clip: draw.Rect) -> (draw.Clip_Index, Maybe(Limit)) {
	clips := f.draw.clips[:]
	if clips[len(clips) - 1] != clip && len(clips) >= int(max(draw.Clip_Index)) {return 0, .Clips}
	return draw.push_clip(&f.draw, clip), nil
}

// draw.push_xform, with a full table reported the same way.
@(private = "file")
push_xform :: proc(f: ^Frame, xf: draw.Xform) -> (draw.Xform_Index, Maybe(Limit)) {
	xforms := f.draw.xforms[:]
	if xforms[len(xforms) - 1] != xf && len(xforms) >= int(max(draw.Xform_Index)) {return 0, .Transforms}
	return draw.push_xform(&f.draw, xf), nil
}

@(private = "file", rodata)
SIDE_FLAGS := [Side]draw.Instance_Flag {
	.Top    = .Border_Top,
	.Right  = .Border_Right,
	.Bottom = .Border_Bottom,
	.Left   = .Border_Left,
}

// Single-line text truncates with an ellipsis when it is wider than the box;
// wrapped text draws one line per Frame.lines entry. Each line's underline and
// strikethrough follow its glyphs. Text is clipped to its own box only when it
// overflows it, so neighbors keep sharing one clip. A styled label draws each
// line with paint_styled_line, from the looks of its ranges; when the frame
// arena cannot hold those, it draws as a plain label.
@(private = "file")
paint_label :: proc(cx: ^Context, f: ^Frame, b: ^Box, clip_px: draw.Rect, color: Color) -> Maybe(Limit) {
	lines, has_text := label_lines(cx, f, b)
	if !has_text {return nil}
	px := lines.size * lines.scale
	clip := clip_px
	if lines.overflows {clip = draw.rect_intersect(clip_px, snap(draw.rect_to_target(b.rect, lines.scale)))}
	if styled, ok := b.deco.(Styled_Text); ok {
		base := Text_Look{color = color, underline = b.style.underline, strikethrough = b.style.strikethrough}
		if looks := look_runs(styled.ranges, base, f.allocator); looks != nil {
			for k in 0 ..< lines.count {paint_styled_line(cx, f, &lines, k, looks, base, clip) or_return}
			return nil
		}
	}
	for k in 0 ..< lines.count {
		line := visible_line(&lines, k)
		for g in line.glyphs {glyph_instance(cx, f, g, line.pen, line.baseline, px, color, clip) or_return}
		if at, truncated := line.ellipsis.?; truncated && lines.ellipsis != nil {
			for g in lines.ellipsis.glyphs {glyph_instance(cx, f, g, at, line.baseline, px, color, clip) or_return}
		}
		paint_rules(f, b.style.underline, b.style.strikethrough, line.left, line.right, line.baseline, lines.metrics, px, color, clip) or_return
	}
	return nil
}

// Line k of a styled label. First the backgrounds of its ranges, a line box
// tall, behind everything else on the line; then its glyphs, each in the color
// of the range its cluster starts in, and a truncated line's ellipsis in the
// label's own; then the underline and strikethrough of each range, in its
// color. Neighboring cells that share a background, or share their rules and
// color, take one rect, so a range across several clusters draws one.
@(private = "file")
paint_styled_line :: proc(cx: ^Context, f: ^Frame, lines: ^Label_Lines, k: int, looks: []Look_Run, base: Text_Look, clip: draw.Rect) -> Maybe(Limit) {
	line := visible_line(lines, k)
	px := lines.size * lines.scale
	cells := shown_cells(lines, k, line, looks, base, f.allocator)
	for at := 0; at < len(cells); {
		left, right, look := next_run(cells, &at, same_background)
		if look.background.a == 0 {continue}
		rect := snap({{left, line.top}, {right, line.bottom}})
		if rect.max.x > rect.min.x {emit(f, draw.rect_instance(rect, look.background), clip) or_return}
	}
	for g in line.glyphs {
		glyph_instance(cx, f, g, line.pen, line.baseline, px, look_at(looks, text.Byte_Offset(g.cluster)).color, clip) or_return
	}
	if at, truncated := line.ellipsis.?; truncated && lines.ellipsis != nil {
		for g in lines.ellipsis.glyphs {glyph_instance(cx, f, g, at, line.baseline, px, base.color, clip) or_return}
	}
	for at := 0; at < len(cells); {
		left, right, look := next_run(cells, &at, same_rules)
		paint_rules(f, look.underline, look.strikethrough, left, right, line.baseline, lines.metrics, px, look.color, clip) or_return
	}
	return nil
}

// How a label's text sits in its box. paint_label draws from it and
// visible_line; anything else that needs to know where a label's glyphs are
// must place them the same way, so the two agree to the pixel. Logical px
// unless a field says otherwise.
@(private)
Label_Lines :: struct {
	run:         ^text.Shaped_Run,
	wrapped:     []text.Line, // Frame.lines of a wrapped label; empty when the run is one line, `single`
	single:      text.Line,
	count:       int,
	origin:      [2]f32, // the top left corner of the text block, centered down the content box
	room:        f32, // the content box's width
	size:        f32, // the text size
	scale:       f32,
	line_height: f32,
	metrics:     text.Line_Metrics, // of the primary face, at the size in target px
	align:       Text_Align,
	truncate:    bool, // one line too wide for its box, with wrap off: it keeps its start and an ellipsis
	ellipsis:    ^text.Shaped_Run, // "…" in the label's font when it truncates; nil when the font has none
	overflows:   bool, // wider or taller than the content box: a truncated line's ellipsis can be wider too
}

// The lines of label `b` as the last layout left them, or false when it has no
// text.
@(private)
label_lines :: proc(cx: ^Context, f: ^Frame, b: ^Box) -> (lines: Label_Lines, has_text: bool) {
	run := b.run
	if run == nil || len(run.glyphs) == 0 {return}
	ts := cx.desc.text_system
	size := text_px(cx, b)
	lines = {
		run         = run,
		wrapped     = f.lines[b.lines[0]:b.lines[1]],
		single      = {end_glyph = len(run.glyphs), width = run.width_em * size},
		origin      = cast([2]f32)b.rect.min + {b.style.pad[3], b.style.pad[0]},
		size        = size,
		scale       = cx.input.scale,
		line_height = text.line_metrics(ts, b.style.font, size).line_height,
		metrics     = text.line_metrics(ts, b.style.font, size * cx.input.scale),
		align       = b.style.text_align,
	}
	lines.count = max(len(lines.wrapped), 1)
	inner := draw.rect_size(b.rect) - {pad_sum(&b.style, 0), pad_sum(&b.style, 1)}
	lines.room = inner.x
	text_height := f32(lines.count) * lines.line_height
	if text_height < inner.y {lines.origin.y += (inner.y - text_height) / 2}
	widest := lines.single.width
	if len(lines.wrapped) > 0 {
		widest = 0
		for line in lines.wrapped {widest = max(widest, line.width)}
	}
	lines.truncate = !b.style.wrap && widest > inner.x + 0.01
	if lines.truncate {lines.ellipsis = text.shape_cached(ts, "…", b.style.font)}
	lines.overflows = widest > inner.x + 0.01 || text_height > inner.y + 0.01
	return lines, true
}

// Line k of a label as paint shows it, in target px: `glyphs` drawn from `pen`
// (a glyph's x is pen + x_em times the size), the ellipsis of a truncated line
// drawn from `ellipsis`, and the advance they show, from `left` to `right`:
// the whole line less the whitespace that hangs at the end of a wrapped line,
// or a truncated line's kept glyphs and its ellipsis.
//
// That advance sits across the content box by `align`, in the line's own
// reading direction: a line whose clusters fall reads right to left, so Start
// puts its right edge at the box's right edge. A line wider than the box
// keeps its start edge at the box's.
@(private)
Visible_Line :: struct {
	glyphs:      []text.Glyph,
	pen:         f32,
	ellipsis:    Maybe(f32), // nil unless the line is truncated
	left, right: f32,
	// The part of left to right that the line's own glyphs take: all of it,
	// or a truncated line's less its ellipsis.
	text_left, text_right: f32,
	top, bottom: f32, // the line's box, one line height tall; not snapped
	baseline:    f32, // a whole pixel
}

// Places line k of a label's lines, 0 ..< lines.count.
@(private)
visible_line :: proc(lines: ^Label_Lines, k: int) -> (v: Visible_Line) {
	line := lines.wrapped[k] if len(lines.wrapped) > 0 else lines.single
	px := lines.size * lines.scale
	v.top = (lines.origin.y + f32(k) * lines.line_height) * lines.scale
	v.bottom = v.top + lines.line_height * lines.scale
	v.baseline = math.round(v.top + lines.metrics.ascent)
	glyphs := lines.run.glyphs[line.first_glyph:line.end_glyph]
	n := len(glyphs)
	right_to_left := n > 1 && glyphs[0].cluster > glyphs[n - 1].cluster
	start := lines.origin.x * lines.scale
	if !lines.truncate {
		// The whitespace that hangs at the end of a right-to-left line is at
		// its left.
		hang: f32
		if right_to_left {hang = (glyphs[n - 1].x_em + glyphs[n - 1].advance_em - glyphs[0].x_em) * lines.size - line.width}
		v.glyphs = glyphs
		v.left = start + align_offset(lines.align, right_to_left, (lines.room - line.width) * lines.scale)
		v.right = v.left + line.width * lines.scale
		v.text_left, v.text_right = v.left, v.right
		v.pen = v.left - hang * lines.scale - glyphs[0].x_em * px
		return
	}
	ellipsis_em := lines.ellipsis.width_em if lines.ellipsis != nil else 0
	v.glyphs = kept_glyphs(glyphs, right_to_left, lines.size, lines.room - ellipsis_em * lines.size)
	kept: f32
	if len(v.glyphs) > 0 {
		kept = (v.glyphs[len(v.glyphs) - 1].x_em + v.glyphs[len(v.glyphs) - 1].advance_em - v.glyphs[0].x_em) * lines.size
	}
	shown := ellipsis_em * lines.size + kept
	v.left = start + align_offset(lines.align, right_to_left, (lines.room - shown) * lines.scale)
	v.right = v.left + shown * lines.scale
	if right_to_left {
		v.text_left, v.text_right = v.right - kept * lines.scale, v.right
	} else {
		v.text_left, v.text_right = v.left, v.left + kept * lines.scale
	}
	// The ellipsis goes where the text would go on: after the kept glyphs, or
	// before them in a right-to-left line.
	if right_to_left {
		v.ellipsis = v.left
		v.pen = v.left + ellipsis_em * px - (v.glyphs[0].x_em * px if len(v.glyphs) > 0 else 0)
	} else {
		v.pen = v.left - glyphs[0].x_em * px
		v.ellipsis = v.pen
		if len(v.glyphs) > 0 {v.ellipsis = v.pen + (v.glyphs[len(v.glyphs) - 1].x_em + v.glyphs[len(v.glyphs) - 1].advance_em) * px}
	}
	return
}

// How far right of the content box's left edge a line `free` target px
// narrower than the box starts. A line wider than the box (free below zero)
// keeps its start edge at the box's.
@(private = "file")
align_offset :: proc(align: Text_Align, right_to_left: bool, free: f32) -> f32 {
	if free < 0 {return free if right_to_left else 0}
	switch align {
	case .Start:  return free if right_to_left else 0
	case .Center: return free / 2
	case .End:    return 0 if right_to_left else free
	}
	return 0
}

// The underline and the strikethrough, either or both, of the stretch of a
// line from x = left to right, in `color`: from round(left) to round(right),
// in rows that Style.underline gives.
@(private = "file")
paint_rules :: proc(f: ^Frame, underline, strikethrough: bool, left, right, baseline: f32, metrics: text.Line_Metrics, px: f32, color: Color, clip: draw.Rect) -> Maybe(Limit) {
	if !underline && !strikethrough {return nil}
	x0, x1 := math.round(left), math.round(right)
	if x1 <= x0 {return nil}
	thickness := max(1, math.round(px / 14))
	if underline {
		top := baseline + max(1, math.round(metrics.descent / 3))
		emit(f, draw.rect_instance({{x0, top}, {x1, top + thickness}}, color), clip) or_return
	}
	if strikethrough {
		top := math.round(baseline - metrics.ascent / 3 - thickness / 2)
		emit(f, draw.rect_instance({{x0, top}, {x1, top + thickness}}, color), clip) or_return
	}
	return nil
}

// The glyphs of a line too wide for its box that a truncated label keeps: the
// start of its text, as much of it as fits in `room` px at `size`. A line
// that reads right to left starts at the right.
@(private = "file")
kept_glyphs :: proc(glyphs: []text.Glyph, right_to_left: bool, size, room: f32) -> []text.Glyph {
	n := len(glyphs)
	if right_to_left {
		right := glyphs[n - 1].x_em + glyphs[n - 1].advance_em
		start := 0
		for start < n && (right - glyphs[start].x_em) * size > room + 0.001 {start += 1}
		return glyphs[start:]
	}
	end := n
	for end > 0 && (glyphs[end - 1].x_em + glyphs[end - 1].advance_em) * size > room + 0.001 {end -= 1}
	return glyphs[:end]
}

// The x of byte `at` of a label's single line, in target px.
@(private = "file")
label_x :: proc(cx: ^Context, b: ^Box, at: int) -> f32 {
	x := b.rect.min.x + b.style.pad[3]
	if b.run != nil {x += text.caret_x(b.run, text_px(cx, b), at)}
	return x * cx.input.scale
}

// The span between the carets of bytes `from` and `to` of a label's single
// line, in target px, left to right. In a right-to-left line the earlier byte
// is the one further right.
@(private = "file")
label_span :: proc(cx: ^Context, b: ^Box, from, to: int) -> (left, right: f32) {
	x0, x1 := label_x(cx, b, from), label_x(cx, b, to)
	return min(x0, x1), max(x0, x1)
}

// A text field's selection, behind its text, over the label's full height.
@(private = "file")
paint_selection :: proc(cx: ^Context, f: ^Frame, b: ^Box, edit: Edit_Decoration, clip_px: draw.Rect) -> Maybe(Limit) {
	if edit.caret == edit.anchor || edit.paint.selection.a == 0 {return nil}
	scale := cx.input.scale
	left, right := label_span(cx, b, edit.caret, edit.anchor)
	inst := draw.rect_instance(snap({{left, b.rect.min.y * scale}, {right, b.rect.max.y * scale}}), edit.paint.selection)
	return emit(f, inst, clip_px)
}

// A composition's underline, one physical pixel under the baseline, and the
// caret in text_accent, over the text.
@(private = "file")
paint_caret :: proc(cx: ^Context, f: ^Frame, b: ^Box, edit: Edit_Decoration, clip_px: draw.Rect) -> Maybe(Limit) {
	scale := cx.input.scale
	if edit.compose[0] != edit.compose[1] && edit.paint.underline_width > 0 && edit.paint.composition.a > 0 {
		thickness := max(1, math.round(edit.paint.underline_width * scale))
		ascent := text.line_metrics(cx.desc.text_system, b.style.font, text_px(cx, b) * scale).ascent
		y := math.round(b.rect.min.y * scale + ascent) + thickness
		left, right := label_span(cx, b, edit.compose[0], edit.compose[1])
		emit(f, draw.rect_instance(snap({{left, y}, {right, y + thickness}}), edit.paint.composition), clip_px) or_return
	}
	if edit.caret_visible {
		x := math.round(label_x(cx, b, edit.caret))
		inst := draw.rect_instance({{x, math.round(b.rect.min.y * scale)}, {x + max(1, math.round(edit.paint.caret_width * scale)), math.round(b.rect.max.y * scale)}}, edit.paint.caret)
		emit(f, inst, clip_px) or_return
	}
	return nil
}

// The icon's advance and its face's line box are centered in the box, so an
// icon sits where its designer drew it inside the em square.
@(private = "file")
paint_icon :: proc(cx: ^Context, f: ^Frame, b: ^Box, clip: draw.Rect, color: Color) -> Maybe(Limit) {
	ts := cx.desc.text_system
	run := text.shape_cached(ts, b.label, .Icons)
	if run == nil || len(run.glyphs) == 0 {return nil}
	scale := cx.input.scale
	px := text_px(cx, b) * scale
	metrics := text.line_metrics(ts, .Icons, px)
	center := draw.to_target((b.rect.min + b.rect.max) / 2, scale)
	g := run.glyphs[0]
	pen := center.x - g.advance_em * px / 2 - g.x_em * px
	baseline := math.round(center.y + (metrics.ascent - metrics.descent) / 2)
	return glyph_instance(cx, f, g, pen, baseline, px, color, clip)
}

// Splices a canvas's recording into the list, after the canvas's own fill and
// before its children. Each canvas transform is composed with the canvas
// origin and the window scale and pushed the first time an item uses it; that
// is where a Canvas_Xform_Index becomes a draw.Xform_Index. Everything is
// clipped to the canvas. A retained draw carries `opacity`, the opacity of the
// overlay the canvas is in, and the GPU fades the layer's instances by it; the
// caller fades the instances this frame recorded. Returns the limit that
// stopped it, if one did.
@(private = "file")
paint_canvas :: proc(cx: ^Context, f: ^Frame, b: ^Box, opacity: f32) -> Maybe(Limit) {
	rec := &f.canvases[b.canvas]
	if len(rec.items) == 0 {return nil}
	scale := cx.input.scale
	clip := snap(draw.rect_to_target(draw.rect_intersect(b.clip, b.rect), scale))
	if clip.min.x >= clip.max.x || clip.min.y >= clip.max.y {return nil}
	origin := cast([2]f32)b.rect.min
	pushed := make([]Maybe(draw.Xform_Index), len(rec.xforms), f.allocator)
	list_xform := proc(f: ^Frame, rec: ^Canvas_Rec, pushed: []Maybe(draw.Xform_Index), i: Canvas_Xform_Index, origin: [2]f32, scale: f32) -> (draw.Xform_Index, Maybe(Limit)) {
		if index, ok := pushed[i].?; ok {return index, nil}
		index, full := push_xform(f, canvas_to_target(rec.xforms[i], origin, scale))
		if full != nil {return 0, full}
		pushed[i] = index
		return index, nil
	}

	ts := cx.desc.text_system
	for &item in rec.items {
		switch v in item {
		case Canvas_Instance:
			inst := v.instance
			inst.xform = list_xform(f, rec, pushed, v.xform, origin, scale) or_return
			emit(f, inst, clip) or_return
		case Canvas_Retained:
			xform := push_xform(f, canvas_to_target(v.xform, origin, scale)) or_return
			index := push_clip(f, clip) or_return
			if !draw.push_retained(&f.draw, cx.desc.store, v.layer, xform, index, opacity) {return .Commands}
		case Canvas_Text:
			if v.run == nil {continue}
			if v.xform == 0 {
				// Coverage glyphs at their exact physical size and pixel phase,
				// placed in target pixels like a label's.
				px := v.size * scale
				pen := (origin.x + v.origin.x) * scale
				baseline := math.round((origin.y + v.origin.y) * scale)
				for g in v.run.glyphs {
					glyph_instance(cx, f, g, pen, baseline, px, v.color, clip) or_return
				}
				continue
			}
			xform := list_xform(f, rec, pushed, v.xform, origin, scale) or_return
			for g in v.run.glyphs {
				if .Line_Break in g.flags {continue}
				key, _ := text.glyph_key_for(g, 0, 0, .Sdf)
				slot, status := text.glyph(ts, key)
				switch status {
				case .Ready:
				case .Deferred:
					f.deferred_glyphs = true
					continue
				case .Empty, .Failed:
					continue
				}
				// A distance-field slot measures in em, so the run's size scales it.
				at := v.origin + ([2]f32{g.x_em, g.y_em} + slot.offset) * v.size
				inst := draw.sprite_instance({at, at + slot.size * v.size}, slot.uv, slot.page, v.color, .Glyph_Sdf)
				inst.xform = xform
				emit(f, inst, clip) or_return
			}
		case Canvas_Picture:
			inst, drawn := canvas_picture_instance(cx, v, rec.xforms[v.xform].scale * scale)
			if !drawn {continue}
			inst.xform = list_xform(f, rec, pushed, v.xform, origin, scale) or_return
			emit(f, inst, clip) or_return
		}
	}
	return nil
}

// A canvas transform (world units or canvas pixels to canvas pixels) followed
// by the canvas origin and the window scale: what the List draws it with.
@(private = "file")
canvas_to_target :: proc(xf: draw.Xform, origin: [2]f32, scale: f32) -> draw.Xform {
	return {scale = xf.scale * scale, offset = (xf.offset + origin) * scale}
}

// One coverage glyph at physical size `px`, its pen at `pen` (target px, the
// start of the run). A glyph that is not ready is no failure: Deferred asks for
// another frame, and Empty and Failed draw nothing.
@(private = "file")
glyph_instance :: proc(cx: ^Context, f: ^Frame, g: text.Glyph, pen, baseline, px: f32, color: Color, clip: draw.Rect) -> Maybe(Limit) {
	if .Line_Break in g.flags {return nil}
	key, x := text.glyph_key_for(g, px, pen + g.x_em * px, .Coverage)
	slot, status := text.glyph(cx.desc.text_system, key)
	switch status {
	case .Ready:
	case .Deferred:
		f.deferred_glyphs = true
		return nil
	case .Empty, .Failed:
		return nil
	}
	at := [2]f32{x + slot.offset.x, baseline + math.round(g.y_em * px) + slot.offset.y}
	return emit(f, draw.sprite_instance({at, at + slot.size}, slot.uv, slot.page, color, .Glyph), clip)
}

// Rounds every edge to a whole target pixel. Edges, not sizes: two boxes that
// share an edge in logical px still share it on screen.
@(private = "file")
snap :: proc(r: draw.Rect) -> draw.Rect {
	return {{math.round(r.min.x), math.round(r.min.y)}, {math.round(r.max.x), math.round(r.max.y)}}
}

@(private = "file")
mix :: proc(base: Color, toward: Maybe(Color), t: f32) -> Color {
	target, ok := toward.?
	if !ok || t <= 0 {return base}
	return draw.color_lerp(base, target, t)
}
