// The backend and the CPU reference implement one shader contract
// independently, so each checks the other: on a whole scene, every channel of
// every pixel must agree within GOLDEN_TOLERANCE.
package gpu_test

import "core:testing"
import "trellis:draw"
import rects "trellis:examples/rects"

@(test)
renderers_agree_on_the_rects_scene :: proc(t: ^testing.T) {
	list: draw.List
	draw.list_init(&list, 64)
	defer draw.list_destroy(&list)
	rects.scene(&list, {480, 320}, 1)
	expect_renderers_agree(t, "rects", &list)
}

// A 4 x 3 coverage ramp.
@(private = "file")
ramp := [12]u8{0, 90, 180, 255, 255, 200, 60, 0, 30, 255, 120, 10}

// Sprites magnified at fractional positions, so every pixel samples between
// texels: the bilinear weights, clamped addressing at a page's top left edge,
// and sprites drawn through a transform and cut by a clip.
@(private = "file")
filtered_sprites_scene :: proc() -> draw.List {
	list: draw.List
	draw.list_init(&list, 16)
	draw.list_reset(&list, {64, 64}, WHITE)
	append(&list.uploads, draw.Texture_Upload{atlas = .Mono, page = 3, rect = {100, 200, 4, 3}, pixels = ramp[:], stride = 4})
	append(&list.uploads, draw.Texture_Upload{atlas = .Color, page = 0, rect = {0, 0, 2, 2}, pixels = color_texels[:], stride = 8})
	glyph_uv := [4]f32{100.0 / MONO_PAGE, 200.0 / MONO_PAGE, 104.0 / MONO_PAGE, 203.0 / MONO_PAGE}
	image_uv := [4]f32{0, 0, 2.0 / COLOR_PAGE, 2.0 / COLOR_PAGE}
	zoom := draw.push_xform(&list, {scale = 1.75, offset = {30.3, 2.6}})
	cut := draw.push_clip(&list, {{0, 0}, {50, 12}})

	draw.push(&list, draw.sprite_instance({{4.25, 4.5}, {20.25, 16.5}}, glyph_uv, 3, {40, 40, 40, 255}, .Glyph))
	zoomed_glyph := draw.sprite_instance({{0, 0}, {8, 6}}, glyph_uv, 3, {20, 60, 200, 255}, .Glyph)
	zoomed_glyph.xform, zoomed_glyph.clip = zoom, cut
	draw.push(&list, zoomed_glyph)
	draw.push(&list, draw.sprite_instance({{8, 30}, {24.5, 46.5}}, image_uv, 0, WHITE, .Image))
	zoomed_image := draw.sprite_instance({{0, 18}, {10, 28}}, image_uv, 0, {255, 255, 255, 200}, .Image)
	zoomed_image.xform = zoom
	draw.push(&list, zoomed_image)
	return list
}

@(test)
renderers_agree_on_the_atlas_scenes :: proc(t: ^testing.T) {
	scenes := [?]struct {
		name:  string,
		build: proc() -> draw.List,
	}{{"dark glyph", dark_glyph_scene}, {"light glyph", light_glyph_scene}, {"image", image_scene}, {"filtered sprites", filtered_sprites_scene}}
	for scene in scenes {
		list := scene.build()
		defer draw.list_destroy(&list)
		expect_renderers_agree(t, scene.name, &list)
	}
}
