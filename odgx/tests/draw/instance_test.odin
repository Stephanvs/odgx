// Run from trellis/:  odin test tests/draw -collection:trellis=. -out:build/test-draw.exe
package draw_test

import "core:testing"
import "trellis:draw"
import "trellis:text"

@(test)
instance_is_64_bytes_in_shader_field_order :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(draw.Instance), 64)
	testing.expect_value(t, align_of(draw.Instance), 16)
	testing.expect_value(t, offset_of(draw.Instance, rect), 0)
	testing.expect_value(t, offset_of(draw.Instance, data), 16)
	testing.expect_value(t, offset_of(draw.Instance, color), 32)
	testing.expect_value(t, offset_of(draw.Instance, color2), 36)
	testing.expect_value(t, offset_of(draw.Instance, param), 40)
	testing.expect_value(t, offset_of(draw.Instance, clip), 48)
	testing.expect_value(t, offset_of(draw.Instance, xform), 50)
	testing.expect_value(t, offset_of(draw.Instance, page), 52)
	testing.expect_value(t, offset_of(draw.Instance, kind), 54)
	testing.expect_value(t, offset_of(draw.Instance, flags), 55)
	testing.expect_value(t, offset_of(draw.Instance, _pad), 56)
}

@(test)
rect_instance_bytes_are_what_the_shader_reads :: proc(t: ^testing.T) {
	inst := draw.rect_instance({{1, 2}, {3, 4}}, draw.hex(0x11223344), radius = 5, border = draw.hex(0x55667788), border_w = 2)
	inst.clip, inst.xform = 7, 9
	inst.flags = {.Border_Top, .Pixel_Snap}

	expected := [64]u8 {
		0x00, 0x00, 0x80, 0x3F, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x40, 0x40, 0x00, 0x00, 0x80, 0x40, // rect 1, 2, 3, 4
		0x00, 0x00, 0xA0, 0x40, 0x00, 0x00, 0xA0, 0x40, 0x00, 0x00, 0xA0, 0x40, 0x00, 0x00, 0xA0, 0x40, // radii 5
		0x11, 0x22, 0x33, 0x44, // fill
		0x55, 0x66, 0x77, 0x88, // border color
		0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, // border width 2, softness 0
		0x07, 0x00, 0x09, 0x00, 0x00, 0x00, // clip 7, xform 9, page 0
		0x00, // kind Rect
		0x11, // flags Border_Top | Pixel_Snap
		0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	}
	testing.expect_value(t, transmute([64]u8)inst, expected)
}

@(test)
line_shadow_and_sprite_constructors_fill_their_fields :: proc(t: ^testing.T) {
	ink := draw.hex(0x80FF00FF)

	testing.expect_value(
		t,
		draw.line_instance({1, 2}, {30, 40}, 1.5, ink),
		draw.Instance{kind = .Line, rect = {1, 2, 30, 40}, color = ink, param = {1.5, 0}},
	)
	testing.expect_value(
		t,
		draw.shadow_instance({{0, 0}, {100, 50}}, radius = 6, sigma = 4, spread = 2, color = ink),
		draw.Instance{kind = .Shadow, rect = {0, 0, 100, 50}, data = {6, 6, 6, 6}, color = ink, param = {4, 2}},
	)
	testing.expect_value(
		t,
		draw.sprite_instance({{10, 10}, {18, 26}}, {0.25, 0.5, 0.375, 0.75}, 3, ink, .Glyph),
		draw.Instance{kind = .Glyph, rect = {10, 10, 18, 26}, data = {0.25, 0.5, 0.375, 0.75}, color = ink, page = 3},
	)
}

@(test)
a_distance_field_glyph_carries_the_range_its_field_was_written_with :: proc(t: ^testing.T) {
	ink := draw.hex(0x80FF00FF)
	// Without the range the shader reads every texel as the outline, and the
	// glyph draws as a translucent box.
	testing.expect_value(
		t,
		draw.sprite_instance({{10, 10}, {18, 26}}, {0.25, 0.5, 0.375, 0.75}, 3, ink, .Glyph_Sdf),
		draw.Instance{kind = .Glyph_Sdf, rect = {10, 10, 18, 26}, data = {0.25, 0.5, 0.375, 0.75}, color = ink, param = {4, 0}, page = 3},
	)
	// The rasterizer writes its fields with this range.
	testing.expect_value(t, draw.SDF_RANGE_TEXELS, text.SDF_RANGE_TEXELS)
}

@(test)
rect_and_color_helpers :: proc(t: ^testing.T) {
	r := draw.Rect{{10, 20}, {30, 60}}

	testing.expect_value(t, draw.rect_size(r), [2]f32{20, 40})
	testing.expect_value(t, draw.rect_contains(r, {10, 20}), true)
	testing.expect_value(t, draw.rect_contains(r, {29.5, 59.5}), true)
	testing.expect_value(t, draw.rect_contains(r, {30, 40}), false)
	testing.expect_value(t, draw.rect_contains(r, {20, 60}), false)
	testing.expect_value(t, draw.rect_intersect(r, {{25, 0}, {100, 30}}), draw.Rect{{25, 20}, {30, 30}})
	testing.expect_value(t, draw.rect_intersect(r, {{50, 50}, {60, 70}}), draw.Rect{{50, 50}, {30, 60}})
	testing.expect_value(t, draw.rect_offset(r, {1, -2}), draw.Rect{{11, 18}, {31, 58}})

	testing.expect_value(t, draw.hex(0x11223344), draw.Color{0x11, 0x22, 0x33, 0x44})

	black, tint := draw.Color{0, 0, 0, 255}, draw.Color{255, 100, 10, 0}
	testing.expect_value(t, draw.color_lerp(black, tint, 0.5), draw.Color{128, 50, 5, 128})
	testing.expect_value(t, draw.color_lerp(black, tint, 0), black)
	testing.expect_value(t, draw.color_lerp(black, tint, 1), tint)
	testing.expect_value(t, draw.color_lerp(black, tint, 2), tint)
	testing.expect_value(t, draw.color_lerp(black, tint, -1), black)
}
