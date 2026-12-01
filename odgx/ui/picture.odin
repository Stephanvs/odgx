package ui

import "core:math"
import "core:strings"
import "odgx:draw"
import "odgx:text"

// Pictures in a layout. A picture is registered once with the text system
// (text.picture_pixels_from_png, then text.picture_create) and drawn by its
// handle in any number of frames and places:
//
//   ui.picture(cx, app.photo, {w = ui.px(160)}, name = "Harbor at dusk")
//   ui.picture(cx, app.avatar, {w = ui.px(32), h = ui.px(32)}, .Cover)
//
// A picture box is a leaf, like a label. Its intrinsic size is the picture's
// in logical px (texels over density), and layout keeps the picture's aspect
// ratio where it decides one axis from the other:
//   width Fit, height Fit            the intrinsic size
//   height Fit, any width            the height follows the final width
//   width Fit, height Fixed          the width follows the height
//   width Fit, height Grow, Percent  the width follows the height layout gave
//                                    the box last time; the frame settles
//                                    through its second pass (see `picture`)
// Padding lies outside the ratio. Where layout decides both axes, or
// stretches or shrinks the box, `fit` maps the picture into what it gives.

// How a picture fills its box's content rect, the rect less its padding. The
// picture never paints outside that rect: what a mode would put outside is
// cut off by choosing the part of the picture that shows, not by a clip.
Picture_Fit :: enum u8 {
	Contain, // the whole picture, as large as fits, centered; the rest shows the box's background
	Cover, // the whole rect, the picture cropped around its center
	Fill, // the whole rect, the picture stretched to it
	Scale_Down, // None when the picture fits the rect, else Contain
	None, // the picture at its intrinsic size, centered, cropped to the rect
}

// What paint needs of a picture box beyond its style. Plain data, so the
// settle check compares it.
Picture_Decoration :: struct {
	picture: text.Picture,
	fit:     Picture_Fit,
}

// Draws picture `p` in a box of its own, role Image. `name` is what a screen
// reader says and what uitest.find matches; leave it empty for a decorative
// picture. A handle that names no live picture (0, or destroyed) measures 0
// by 0 and draws nothing: the box shows its own background.
//
// The style is a box's: sizes, padding, margin, bg (shown behind the picture
// where Contain leaves room, and in a frame where the picture is not drawn
// yet), border (under the picture: padding as wide as the border shows it
// whole), opacity, and:
//   radius      rounds the background, the border, and the corners of the
//               picture as it is drawn, the rect its fit gives it. A rounded
//               picture is baked at the size it is drawn, once for each size,
//               part, and corners (see text.Picture_Request), so its edge is
//               that of a background with the same corners.
//   text_color  the tint the picture's texels are multiplied by, white when
//               nil, with the box's hover, active, and focused text colors
//               mixed in. Inside a control it follows that control's looks.
//
// A picture whose width is Fit and whose height is Grow or Percent takes its
// width from the height layout gave it last. Such a box keeps that height in
// a state slot, so it has an identity: `id` names it among its siblings, as a
// container's does, and one built in a loop needs one. Its first frame is
// built against its intrinsic width, and the frame earns its second pass,
// which builds it against the height of the first; the frame after settles.
// Every other picture box has no identity, as a label has none, and ignores
// `id`.
picture :: proc(cx: ^Context, p: text.Picture, style := Style{}, fit := Picture_Fit.Contain, name := "", id: Id_Source = nil, loc := #caller_location) {
	height_led := style.w.kind == .Fit && (style.h.kind == .Grow || style.h.kind == .Percent) && !(style.aspect > 0)
	box_id: Id
	if height_led {box_id = id_derive(current_box(cx).id, id, loc)}
	b := add_box(cx, style, .Image, box_id, loc)
	if b == nil {return}
	b.deco = Picture_Decoration{picture = p, fit = fit}
	if name != "" {b.name = strings.clone(name, cx.curr.allocator)}
	if height_led {
		register(cx, b)
		if b.slot != nil {b.assumed = Logical(draw.rect_size(b.slot.rect))}
	}
}

// The length of picture box `b` on `axis`, padding excluded: what measure
// takes as its content. The height follows the final width, which is known
// when heights are measured. A Fit width follows a Fixed height, or the
// height the build assumed for a Grow or Percent one.
@(private)
picture_content :: proc(cx: ^Context, b: ^Box, size: [2]f32, axis: int) -> f32 {
	deco, is_picture := b.deco.(Picture_Decoration)
	if !is_picture {return 0}
	intrinsic, ok := text.picture_size(cx.desc.text_system, deco.picture)
	if !ok || !(intrinsic.x > 0 && intrinsic.y > 0) {return 0}
	ratio := intrinsic.x / intrinsic.y
	if axis == 1 {return max(size.x - pad_sum(&b.style, 0), 0) / ratio}
	if b.style.w.kind != .Fit {return intrinsic.x}
	height: f32
	switch b.style.h.kind {
	case .Fixed:
		height = clamp_size(b.style.h.value, b.style.h)
	case .Grow, .Percent:
		height = b.assumed.y
	case .Fit:
	}
	if height <= 0 {return intrinsic.x}
	return max(height - pad_sum(&b.style, 1), 0) * ratio
}

// Where a picture of `intrinsic` target px goes inside `content` (target px,
// already on whole pixels) by `fit`, and which part of it shows. `dest` has
// whole-pixel edges and never leaves `content`. `crop` is the part of the
// picture that `dest` shows, u0, v0, u1, v1, taken from the rect on whole
// pixels, so rounding moves edges and does not stretch the picture. An empty
// `dest` draws nothing.
@(private)
picture_fit_rect :: proc(fit: Picture_Fit, content: draw.Rect, intrinsic: [2]f32) -> (dest: draw.Rect, crop: [4]f32) {
	room := content.max - content.min
	if room.x <= 0 || room.y <= 0 || intrinsic.x <= 0 || intrinsic.y <= 0 {return}
	mode := fit
	if mode == .Scale_Down {mode = .None if intrinsic.x <= room.x && intrinsic.y <= room.y else .Contain}
	size := intrinsic
	switch mode {
	case .Fill:
		size = room
	case .Contain:
		size = intrinsic * min(room.x / intrinsic.x, room.y / intrinsic.y)
	case .Cover:
		size = intrinsic * max(room.x / intrinsic.x, room.y / intrinsic.y)
	case .None, .Scale_Down:
	}
	center := (content.min + content.max) / 2
	placed := draw.Rect{center - size / 2, center + size / 2}
	shown := draw.rect_intersect(placed, content)
	dest = {{math.round(shown.min.x), math.round(shown.min.y)}, {math.round(shown.max.x), math.round(shown.max.y)}}
	if dest.min.x >= dest.max.x || dest.min.y >= dest.max.y {return {}, {}}
	crop = {
		clamp((dest.min.x - placed.min.x) / size.x, 0, 1),
		clamp((dest.min.y - placed.min.y) / size.y, 0, 1),
		clamp((dest.max.x - placed.min.x) / size.x, 0, 1),
		clamp((dest.max.y - placed.min.y) / size.y, 0, 1),
	}
	return
}

// The Image instance of picture box `b`, tinted `tint`, in target px, or
// false when it draws nothing this frame. A picture that is not packed yet
// (Deferred) asks for another frame, as a glyph does.
@(private)
picture_instance :: proc(cx: ^Context, b: ^Box, tint: Color) -> (inst: draw.Instance, drawn: bool) {
	deco, is_picture := b.deco.(Picture_Decoration)
	if !is_picture {return}
	ts := cx.desc.text_system
	intrinsic, ok := text.picture_size(ts, deco.picture)
	if !ok {return}
	scale := cx.input.scale
	pad := b.style.pad
	inner := draw.rect_to_target({b.rect.min + {pad[3], pad[0]}, b.rect.max - {pad[1], pad[2]}}, scale)
	content := draw.Rect{{math.round(inner.min.x), math.round(inner.min.y)}, {math.round(inner.max.x), math.round(inner.max.y)}}
	dest, crop := picture_fit_rect(deco.fit, content, intrinsic * scale)
	if dest.min.x >= dest.max.x {return}
	sprite, status := text.picture_sprite(ts, deco.picture, {target = dest.max - dest.min, crop = crop, radii = b.style.radius * scale})
	if status == .Deferred {cx.curr.deferred_glyphs = true}
	if status != .Ready {return}
	return draw.sprite_instance(dest, sprite.uv, sprite.page, tint, .Image), true
}

// The Image instance of a picture recorded on a canvas, in the units of its
// transform, whose scale composed with the window's is `scale_px`: the size
// the picture lands at on screen, which picks its level. False when it draws
// nothing this frame.
@(private)
canvas_picture_instance :: proc(cx: ^Context, v: Canvas_Picture, scale_px: f32) -> (inst: draw.Instance, drawn: bool) {
	target := (v.rect.max - v.rect.min) * scale_px
	sprite, status := text.picture_sprite(cx.desc.text_system, v.picture, {target = target, crop = v.crop})
	if status == .Deferred {cx.curr.deferred_glyphs = true}
	if status != .Ready {return}
	return draw.sprite_instance(v.rect, sprite.uv, sprite.page, v.tint, .Image), true
}
