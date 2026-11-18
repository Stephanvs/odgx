package rects

import "trellis:draw"

// The scene's size in logical pixels.
SCENE_SIZE :: draw.Logical{480, 320}

BACKGROUND :: 0x1E1F22FF
PANEL :: 0x2B2D30FF
PANEL_RAISED :: 0x313338FF
OUTLINE :: 0x4E5157FF
ACCENT :: 0x3574F0FF

// Fills `list` with the fixed scene for a target of size_px, drawn at `scale`
// physical pixels per logical pixel and anchored at the top left. The golden
// test in tests/gpu draws it at scale 1 on a 480 x 320 target.
//
// It shows rounded rectangles with per-corner radii, borders on all sides and
// on chosen sides, shadows, a group cut by a clip, and a group drawn through a
// transform at half size.
scene :: proc(list: ^draw.List, size_px: [2]i32, scale: f32) {
	draw.list_reset(list, size_px, draw.hex(BACKGROUND))
	px :: proc(x0, y0, x1, y1, scale: f32) -> draw.Rect {
		return {{x0, y0} * scale, {x1, y1} * scale}
	}
	chrome :: proc(list: ^draw.List, inst: draw.Instance) {
		snapped := inst
		snapped.flags += {.Pixel_Snap}
		draw.push(list, snapped)
	}
	corners :: proc(inst: draw.Instance, radii: [4]f32, scale: f32) -> draw.Instance {
		out := inst
		out.data = radii * scale
		return out
	}
	sides :: proc(inst: draw.Instance, flags: draw.Instance_Flags) -> draw.Instance {
		out := inst
		out.flags = flags
		return out
	}
	s := scale

	// A card: soft shadow, rounded body with a hairline border, a title strip
	// whose bottom border separates it from the body.
	draw.push(list, draw.shadow_instance(px(24, 28, 224, 148, s), 12 * s, 10 * s, 0, draw.hex(0x00000099)))
	chrome(list, draw.rect_instance(px(24, 24, 224, 144, s), draw.hex(PANEL), 12 * s, draw.hex(OUTLINE), 1 * s))
	title := draw.rect_instance(px(25, 25, 223, 56, s), draw.hex(PANEL_RAISED), 0, draw.hex(OUTLINE), 1 * s)
	chrome(list, sides(corners(title, {11, 11, 0, 0}, s), {.Border_Bottom}))
	chrome(list, draw.rect_instance(px(40, 72, 100, 96, s), draw.hex(ACCENT), 12 * s))
	chrome(list, corners(draw.rect_instance(px(110, 72, 170, 96, s), draw.hex(0x5FB865FF)), {12, 0, 12, 0}, s))
	chrome(list, corners(draw.rect_instance(px(180, 72, 208, 96, s), draw.hex(0xE5A50AFF)), {0, 12, 0, 12}, s))
	chrome(list, draw.rect_instance(px(40, 110, 208, 126, s), draw.hex(BACKGROUND), 4 * s, draw.hex(OUTLINE), 1 * s))
	chrome(list, corners(draw.rect_instance(px(41, 111, 150, 125, s), draw.hex(ACCENT)), {3, 0, 0, 3}, s))

	// A note with an accent border on its left side only, over a tight shadow.
	draw.push(list, draw.shadow_instance(px(248, 24, 456, 144, s), 6 * s, 3 * s, 1 * s, draw.hex(0x000000B0)))
	note := draw.rect_instance(px(248, 24, 456, 144, s), draw.hex(PANEL), 6 * s, draw.hex(0xC94F4FFF), 4 * s)
	chrome(list, sides(note, {.Border_Left}))
	line_widths := [3]f32{168, 128, 148}
	for width, row in line_widths {
		y := 48 + f32(row) * 28
		chrome(list, draw.rect_instance(px(268, y, 268 + width, y + 10, s), draw.hex(0x6F737AFF), 5 * s))
	}

	// A list cut by its clip: the bottom row and a bar that runs past the right
	// edge are both cut off.
	chrome(list, draw.rect_instance(px(24, 168, 224, 296, s), draw.hex(0x26282BFF), 0, draw.hex(OUTLINE), 1 * s))
	clip := draw.push_clip(list, px(25, 169, 223, 295, s))
	for row in 0 ..< 5 {
		y := 176 + f32(row) * 28
		item := draw.rect_instance(px(32, y, 216, y + 22, s), draw.hex(PANEL_RAISED), 6 * s)
		if row == 1 {item = draw.rect_instance(px(32, y, 216, y + 22, s), draw.hex(0x3574F040), 6 * s, draw.hex(ACCENT), 1 * s)}
		item.clip = clip
		chrome(list, item)
	}
	bar := draw.rect_instance(px(150, 260, 280, 270, s), draw.hex(0xE5A50AFF), 5 * s)
	bar.clip = clip
	chrome(list, bar)

	// A small node graph in world units, drawn at half size through a transform:
	// radii, borders, and shadow blur all shrink with it.
	graph := draw.push_xform(list, {scale = 0.5 * s, offset = {248, 168} * s})
	nodes := [3]draw.Rect{{{16, 24}, {176, 104}}, {{232, 24}, {392, 104}}, {{124, 152}, {284, 232}}}
	for node, i in nodes {
		shadow := draw.shadow_instance(node, 16, 12, 0, draw.hex(0x000000A0))
		shadow.xform = graph
		draw.push(list, shadow)
		body := draw.rect_instance(node, draw.hex(PANEL_RAISED), 16, draw.hex(ACCENT if i == 2 else OUTLINE), 2)
		body.xform = graph
		draw.push(list, body)
		header := draw.rect_instance({node.min + 2, {node.max.x - 2, node.min.y + 26}}, draw.hex(0x3D4046FF))
		header.data = {14, 14, 0, 0}
		header.xform = graph
		draw.push(list, header)
	}
}
