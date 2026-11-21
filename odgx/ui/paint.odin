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
		_, glyph := b.deco.(Chrome_Glyph)
		if b.role != .Label && b.role != .Icon && !glyph {now[2], end[2] = {}, {}}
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
@(private = "file")
opens_overlay :: proc(f: ^Frame, b: ^Box) -> bool {
	return b.layer > 0 && b.parent != 0 && f.boxes[b.parent].parent == 0 && b.slot != nil
}

// The fill, border, and text colors of `b` with its looks mixed in at fades
// `t` (hot, active, focus): what paint_box draws with.
@(private = "file")
painted_colors :: proc(th: ^Theme, b: ^Box, t: [3]f32) -> (c: [3]Color) {
	c = {b.style.bg, b.style.border, b.style.text_color}
	if b.style.border_w > 0 && c[1] == {} {c[1] = th.colors.border}
	if c[2] == {} {
		#partial switch b.role {
		case .Label: c[2] = th.colors.text
		case .Icon:  c[2] = th.colors.icon
		}
	}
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
	Chrome_Glyph,
}

// The glyphs the framework's own widgets need, drawn from Line and Rect
// instances at the box's center in the box's text color, one physical pixel
// wide. They need no font, so a window's controls render even when an
// application ships no icon font.
Chrome_Glyph :: enum u8 {
	Close, // two diagonals: tab close, the window's close button
	Minimize, // one horizontal line
	Maximize, // a square outline
	Restore, // two offset square outlines
	Chevron_Right,
	Chevron_Down,
	Check,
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
//   shadows from style.elevation: theme.metrics.raised_shadows or modal_shadows
//   fill    bg, mixed toward hover.bg by hot_t, toward active.bg by active_t,
//           toward focused.border by focus_t; one Rect instance with border,
//           radius, and Border_* flags from style.sides
//   label   text glyphs: text.glyph_key_for at the physical size and pen x, then
//           text.glyph; Deferred sets f.deferred_glyphs (the frame asks for
//           another, and the text completes there), Failed skips the glyph, asks
//           for no frame, and reports nothing. Truncate with "…" when the run
//           overflows and wrap is off; one line per Frame.lines entry when wrapped.
//   opacity an opening overlay's Slot.open_t scales the alpha of everything it
//           and its subtree emit, by draw.fade: this frame's instances here,
//           a retained draw through Cmd_Retained.opacity
//   limits  at max_instances, or with the clip table full, record
//           Limit.Instances or Limit.Clips in f.over_limit and stop emitting;
//           the frame shows what fit.
//   decoration (caret, selection, composition underline, chrome
//           glyphs)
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
	// A shadow reaches past its box, so only a flat box is skipped this way.
	visible := draw.rect_intersect(rect, clip_px)
	if b.style.elevation == .Flat && (visible.min.x >= visible.max.x || visible.min.y >= visible.max.y) {return nil}
	radius := b.style.radius * scale

	shadows: []Shadow
	switch b.style.elevation {
	case .Flat:
	case .Raised:
		shadows = th.metrics.raised_shadows[:]
	case .Modal:
		shadows = th.metrics.modal_shadows[:]
	}
	for shadow in shadows {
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
	if glyph, is_glyph := b.deco.(Chrome_Glyph); is_glyph && text_color.a > 0 {
		paint_chrome_glyph(f, glyph, rect, text_color, scale, clip_px) or_return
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
// wrapped text draws one line per Frame.lines entry. Text is clipped to its own
// box only when it overflows it, so neighbors keep sharing one clip.
@(private = "file")
paint_label :: proc(cx: ^Context, f: ^Frame, b: ^Box, clip_px: draw.Rect, color: Color) -> Maybe(Limit) {
	run := b.run
	if run == nil || len(run.glyphs) == 0 {return nil}
	ts := cx.desc.text_system
	scale := cx.input.scale
	size := text_px(cx, b)
	px := size * scale
	line_height := text.line_metrics(ts, b.style.font, size).line_height
	ascent := text.line_metrics(ts, b.style.font, px).ascent
	pad := b.style.pad
	inner := draw.rect_size(b.rect) - {pad_sum(&b.style, 0), pad_sum(&b.style, 1)}
	origin := cast([2]f32)b.rect.min + {pad[3], pad[0]}

	lines := f.lines[b.lines[0]:b.lines[1]]
	single := text.Line{end_glyph = len(run.glyphs), width = run.width_em * size}
	if len(lines) == 0 {lines = ([^]text.Line)(&single)[:1]}
	text_height := f32(len(lines)) * line_height
	if text_height < inner.y {origin.y += (inner.y - text_height) / 2}

	widest: f32
	for line in lines {widest = max(widest, line.width)}
	truncate := !b.style.wrap && widest > inner.x + 0.01
	clip := clip_px
	// A truncated line overflows too: its ellipsis can be wider than the box.
	if widest > inner.x + 0.01 || text_height > inner.y + 0.01 {
		clip = draw.rect_intersect(clip_px, snap(draw.rect_to_target(b.rect, scale)))
	}

	for line, k in lines {
		baseline := math.round((origin.y + f32(k) * line_height) * scale + ascent)
		glyphs := run.glyphs[line.first_glyph:line.end_glyph]
		pen := origin.x * scale - glyphs[0].x_em * px
		if !truncate {
			for g in glyphs {glyph_instance(cx, f, g, pen, baseline, px, color, clip) or_return}
			continue
		}
		ellipsis := text.shape_cached(ts, "…", b.style.font)
		ellipsis_em := ellipsis.width_em if ellipsis != nil else 0
		kept, right_to_left := kept_glyphs(glyphs, size, inner.x - ellipsis_em * size)
		// The ellipsis goes where the text would go on: after the kept glyphs,
		// or before them in a right-to-left line.
		at := pen
		if right_to_left {
			at = origin.x * scale
			if len(kept) > 0 {pen = at + ellipsis_em * px - kept[0].x_em * px}
		} else if len(kept) > 0 {
			at = pen + (kept[len(kept) - 1].x_em + kept[len(kept) - 1].advance_em) * px
		}
		for g in kept {glyph_instance(cx, f, g, pen, baseline, px, color, clip) or_return}
		if ellipsis != nil {
			for g in ellipsis.glyphs {glyph_instance(cx, f, g, at, baseline, px, color, clip) or_return}
		}
	}
	return nil
}

// The glyphs of a line too wide for its box that a truncated label keeps: the
// start of its text, as much of it as fits in `room` px at `size`. A line
// whose clusters fall reads right to left, so its start is at the right.
@(private = "file")
kept_glyphs :: proc(glyphs: []text.Glyph, size, room: f32) -> (kept: []text.Glyph, right_to_left: bool) {
	n := len(glyphs)
	if n > 1 && glyphs[0].cluster > glyphs[n - 1].cluster {
		right := glyphs[n - 1].x_em + glyphs[n - 1].advance_em
		start := 0
		for start < n && (right - glyphs[start].x_em) * size > room + 0.001 {start += 1}
		return glyphs[start:], true
	}
	end := n
	for end > 0 && (glyphs[end - 1].x_em + glyphs[end - 1].advance_em) * size > room + 0.001 {end -= 1}
	return glyphs[:end], false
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

// A Chrome_Glyph centered in `rect` (target px): 10 logical px across in a box
// as large as a window's caption button, smaller in a small box. The strokes
// are whole physical pixels on pixel centers, so they stay crisp at any scale.
@(private = "file")
paint_chrome_glyph :: proc(f: ^Frame, glyph: Chrome_Glyph, rect: draw.Rect, color: Color, scale: f32, clip: draw.Rect) -> Maybe(Limit) {
	size := rect.max - rect.min
	half := math.round(clamp(min(size.x, size.y) / 4, 3 * scale, 5 * scale))
	width := max(1, math.floor(scale))
	c := [2]f32{math.floor((rect.min.x + rect.max.x) / 2), math.floor((rect.min.y + rect.max.y) / 2)} + width / 2
	gap := math.round(2 * scale)
	Stroke :: [2][2]f32
	strokes: [4]Stroke
	n := 0
	switch glyph {
	case .Close:
		strokes[0] = {c - half, c + half}
		strokes[1] = {{c.x - half, c.y + half}, {c.x + half, c.y - half}}
		n = 2
	case .Minimize:
		strokes[0] = {{c.x - half, c.y}, {c.x + half, c.y}}
		n = 1
	case .Maximize:
		return emit(f, draw.rect_instance({c - half - width / 2, c + half + width / 2}, {}, 0, color, width), clip)
	case .Restore:
		front := draw.Rect{{c.x - half, c.y - half + gap}, {c.x + half - gap, c.y + half}}
		emit(f, draw.rect_instance({front.min - width / 2, front.max + width / 2}, {}, 0, color, width), clip) or_return
		strokes[0] = {{front.min.x + gap, front.min.y - gap}, {front.max.x + gap, front.min.y - gap}}
		strokes[1] = {{front.max.x + gap, front.min.y - gap}, {front.max.x + gap, front.max.y - gap}}
		n = 2
	case .Chevron_Right:
		strokes[0] = {{c.x - half / 2, c.y - half}, {c.x + half / 2, c.y}}
		strokes[1] = {{c.x + half / 2, c.y}, {c.x - half / 2, c.y + half}}
		n = 2
	case .Chevron_Down:
		strokes[0] = {{c.x - half, c.y - half / 2}, {c.x, c.y + half / 2}}
		strokes[1] = {{c.x, c.y + half / 2}, {c.x + half, c.y - half / 2}}
		n = 2
	case .Check:
		strokes[0] = {{c.x - half, c.y}, {c.x - half / 3, c.y + half * 2 / 3}}
		strokes[1] = {{c.x - half / 3, c.y + half * 2 / 3}, {c.x + half, c.y - half * 2 / 3}}
		n = 2
	}
	for s in strokes[:n] {emit(f, draw.line_instance(s[0], s[1], width, color), clip) or_return}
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
