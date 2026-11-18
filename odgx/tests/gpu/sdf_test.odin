package gpu_test

import "core:math/rand"
import "core:testing"
import "trellis:draw"
import "trellis:text"

// Pushes `run` as distance-field glyphs: `size` world units per em, the pen at
// `pen` (world units, y on the baseline), drawn through `xform`. Returns how
// many glyphs were not ready.
push_sdf_run :: proc(list: ^draw.List, sys: ^text.System, run: ^text.Shaped_Run, size: f32, pen: [2]f32, ink: draw.Color, xform: draw.Xform_Index) -> (missing: int) {
	for g in run.glyphs {
		key, x := text.glyph_key_for(g, size, pen.x + g.x_em * size, .Sdf)
		slot, status := text.glyph(sys, key)
		if status == .Empty {continue}
		if status != .Ready {
			missing += 1
			continue
		}
		at := [2]f32{x, pen.y + g.y_em * size} + slot.offset * size
		inst := draw.sprite_instance({at, at + slot.size * size}, slot.uv, slot.page, ink, .Glyph_Sdf)
		inst.param.x = text.SDF_RANGE_TEXELS
		inst.xform = xform
		draw.push(list, inst)
	}
	return
}

// The field of an edge at texel coordinate 4 with ink to its left: texel i
// holds 128 + 32 * (3.5 - i), which is 128 / 4 per texel for a range of 4
// texels. Three equal rows, so bilinear filtering never mixes in an unwritten row.
@(private = "file")
edge_field := [24]u8{240, 208, 176, 144, 112, 80, 48, 16, 240, 208, 176, 144, 112, 80, 48, 16, 240, 208, 176, 144, 112, 80, 48, 16}

// The field drawn at 1 and at 4 target pixels per texel, its edge 0.25 px
// right of a pixel center both times. Smoothstep over the one pixel around the
// edge gives 0.844 there: black ink leaves 40 of white. One pixel further in is
// solid and one further out is clear, at either zoom.
@(test)
sdf_edge_is_one_target_pixel_wide_at_every_zoom :: proc(t: ^testing.T) {
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {64, 64}, WHITE)
	append(&list.uploads, draw.Texture_Upload{atlas = .Mono, page = 1, rect = {0, 0, 8, 3}, pixels = edge_field[:], stride = 8})
	uv := [4]f32{0, 1.0 / MONO_PAGE, 8.0 / MONO_PAGE, 2.0 / MONO_PAGE}
	for zoom in ([2]draw.Xform{{scale = 1, offset = {7.75, 20}}, {scale = 4, offset = {7.75, 8}}}) {
		inst := draw.sprite_instance({{0, 0}, {8, 1}}, uv, 1, BLACK, .Glyph_Sdf)
		inst.param.x = text.SDF_RANGE_TEXELS
		inst.xform = draw.push_xform(&list, zoom)
		draw.push(&list, inst)
	}

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 10, 20, {0, 0, 0, 255})
		expect_pixel(t, p, 9, 20, {0, 0, 0, 255})
		expect_pixel(t, p, 11, 20, {40, 40, 40, 255})
		expect_pixel(t, p, 12, 20, {255, 255, 255, 255})
		expect_pixel(t, p, 22, 9, {0, 0, 0, 255})
		expect_pixel(t, p, 23, 9, {40, 40, 40, 255})
		expect_pixel(t, p, 24, 9, {255, 255, 255, 255})
	}
}

// The middle row of edge_field, uploaded to page 1.
@(private = "file")
EDGE_UV :: [4]f32{0, 1.0 / MONO_PAGE, 8.0 / MONO_PAGE, 2.0 / MONO_PAGE}

// Black distance-field sprites of edge_field, each over `rect` in target
// pixels, on a white 768 x 768 target.
@(private = "file")
edge_sprites_scene :: proc(rects: ..[4]f32) -> draw.List {
	list: draw.List
	draw.list_init(&list, len(rects))
	draw.list_reset(&list, {768, 768}, WHITE)
	append(&list.uploads, draw.Texture_Upload{atlas = .Mono, page = 1, rect = {0, 0, 8, 3}, pixels = edge_field[:], stride = 8})
	for rect in rects {
		inst := draw.sprite_instance({rect.xy, rect.zw}, EDGE_UV, 1, BLACK, .Glyph_Sdf)
		inst.param.x = text.SDF_RANGE_TEXELS
		draw.push(&list, inst)
	}
	return list
}

// Direct3D snaps a quad's corners to 1/256 pixel before it rasterizes: the
// bottom edge at 440.5009 lands on 440.5, so the row of pixel centers there is
// outside the sprite.
@(test)
renderers_agree_on_a_sprite_edge_that_direct3d_snaps :: proc(t: ^testing.T) {
	list := edge_sprites_scene({148.96408, 438.034, 168.69928, 440.5009})
	defer draw.list_destroy(&list)
	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 149, 440, {255, 255, 255, 255})
		expect_pixel(t, p, 149, 439, {0, 0, 0, 255})
	}
	expect_renderers_agree(t, "snapped sprite edge", &list)
}

// Pixel (595, 54) samples between texels 3 and 4. Direct3D interpolates the
// uv between the snapped corners, which moves the sample by 1/16 of a filter
// step: enough to cross a step of the 8-bit filter weight.
@(test)
renderers_agree_on_a_sample_between_texels_of_a_scaled_sprite :: proc(t: ^testing.T) {
	list := edge_sprites_scene({580.4383, 53.99654, 610.77045, 57.788055})
	defer draw.list_destroy(&list)
	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 595, 54, {88, 88, 88, 255})
	}
	expect_renderers_agree(t, "sample between texels", &list)
}

// Pixel (695, 316) samples 0.0002 of a filter weight step short of step 125,
// at 5.5 target pixels per texel, where one step is 8 of 255. Far from the
// target's origin, the rounding of WARP's uv plane carries it onto step 125.
@(test)
renderers_agree_on_a_sample_just_short_of_a_weight_step_far_from_the_origin :: proc(t: ^testing.T) {
	list := edge_sprites_scene({673.567139, 315.549438, 717.560913, 321.048676})
	defer draw.list_destroy(&list)
	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 695, 316, {103, 103, 103, 255})
	}
	expect_renderers_agree(t, "sample short of a weight step", &list)
}

// The right edge lies at 31903.498 / 256 px, which rounds down onto the
// subpixel grid. The vertex stage hands it over in clip space, and back in
// target pixels it is 31903.5 / 256, which rounds up to the even step.
@(test)
renderers_agree_on_an_edge_that_reaches_the_rasterizer_through_clip_space :: proc(t: ^testing.T) {
	list := edge_sprites_scene({104.478165, 104.259857, 124.623039, 106.777969})
	defer draw.list_destroy(&list)
	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 114, 104, {105, 105, 105, 255})
	}
	expect_renderers_agree(t, "edge through clip space", &list)
}

// 256 sprites, one per 48 px cell, at fractional positions and uniform scales
// from 0.75 to 5.5 target pixels per texel.
@(test)
renderers_agree_on_sprites_at_random_fractional_positions_and_scales :: proc(t: ^testing.T) {
	state := rand.create(0x5DF_0007)
	random := rand.default_random_generator(&state)
	rects: [256][4]f32
	for &rect, i in rects {
		scale := rand.float32_range(0.75, 5.5, random)
		cell := [2]f32{f32(i % 16), f32(i / 16)} * 48
		at := cell + {rand.float32_range(0, 48 - 8 * scale, random), rand.float32_range(0, 48 - scale, random)}
		rect = {at.x, at.y, at.x + 8 * scale, at.y + scale}
	}
	list := edge_sprites_scene(..rects[:])
	defer draw.list_destroy(&list)
	expect_renderers_agree(t, "random sprites", &list)
}

// Whether every channel of `got` is within 2 of `want`.
@(private = "file")
near :: proc(got: [4]u8, want: draw.Color) -> bool {
	for c in 0 ..< 4 {
		if abs(int(got[c]) - int(want[c])) > 2 {return false}
	}
	return true
}

// Lilex's full block fills its 0.6 em advance. Drawn at 10 world units per em
// with its pen at x = 2, it covers x = 2 to 8, so at zoom z both of its sides
// fall on pixel edges, 2z and 8z. The field is rasterized once, at the 48 px
// reference size, and every zoom draws its middle row as solid ink on exactly
// those pixels, with no partial pixel at either side.
@(test)
sdf_glyph_from_the_text_package_stays_sharp_at_every_zoom :: proc(t: ^testing.T) {
	fonts: text.Font_Set
	testing.expect_value(t, text.font_set_load_default(&fonts, false), text.Error.None)
	defer text.font_set_destroy(&fonts)
	sys: text.System
	testing.expect_value(t, text.system_init(&sys, &fonts), text.Error.None)
	defer text.system_destroy(&sys)
	text.begin_frame(&sys)
	defer text.end_frame(&sys)
	run := text.shape_cached(&sys, "█", .Mono)

	ink, background := draw.hex(0x1F6FEBFF), draw.hex(0xF6F8FAFF)
	for zoom in ([4]int{1, 2, 4, 8}) {
		list: draw.List
		draw.list_init(&list, 16)
		defer draw.list_destroy(&list)
		draw.list_reset(&list, {12, 20} * i32(zoom), background)
		xform := draw.push_xform(&list, {scale = f32(zoom)})
		testing.expect_value(t, push_sdf_run(&list, &sys, run, 10, {2, 14}, ink, xform), 0)
		// Each list carries every page it samples, as capture_list needs.
		text.atlas_mark_all_dirty(&sys)
		text.flush_uploads(&sys, &list)

		for renderer in Renderer {
			p := render(t, renderer, &list)
			defer delete(p.img.pixels)
			row := 10 * zoom
			first_ink, end_ink, partial := -1, -1, 0
			for x in 0 ..< p.img.width {
				got := pixel(p, x, row)
				if near(got, ink) {
					if first_ink < 0 {first_ink = x}
					end_ink = x + 1
				} else if !near(got, background) {
					partial += 1
				}
			}
			testing.expectf(t, [3]int{first_ink, end_ink, partial} == {2 * zoom, 8 * zoom, 0}, "%v at zoom %d: ink on [%d, %d) with %d partial pixels, expected [%d, %d) and none", renderer, zoom, first_ink, end_ink, partial, 2 * zoom, 8 * zoom)
		}
	}
}
