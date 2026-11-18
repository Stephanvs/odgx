package gpu_test

import "core:testing"
import "trellis:draw"

// The default page sizes of gpu.Device_Desc, which capture_list and
// reference_render use.
MONO_PAGE :: 2048
COLOR_PAGE :: 1024

// A 64 x 64 list whose atlas pixels arrive through list.uploads, the way a
// self-contained list from uitest carries them.
@(private = "file")
atlas_list :: proc(clear: draw.Color, upload: draw.Texture_Upload, instances: ..draw.Instance) -> draw.List {
	list: draw.List
	draw.list_init(&list, 16)
	draw.list_reset(&list, {64, 64}, clear)
	append(&list.uploads, upload)
	for inst in instances {draw.push(&list, inst)}
	return list
}

// A strip of coverage 255, 128, 0, drawn one texel per pixel so each pixel
// samples one texel center exactly.
@(private = "file")
coverage_strip := [3]u8{255, 128, 0}

// 2 x 2 premultiplied texels: red, half green, transparent, blue.
@(private = "file")
color_texels := [16]u8{255, 0, 0, 255, 0, 128, 0, 128, 0, 0, 0, 0, 0, 0, 255, 255}

// Black ink over white, from mono page 2.
dark_glyph_scene :: proc() -> draw.List {
	upload := draw.Texture_Upload {
		atlas  = .Mono,
		page   = 2,
		rect   = {0, 0, 3, 1},
		pixels = coverage_strip[:],
		stride = 3,
	}
	uv := [4]f32{0, 0, 3.0 / MONO_PAGE, 1.0 / MONO_PAGE}
	return atlas_list(WHITE, upload, draw.sprite_instance({{8, 8}, {11, 9}}, uv, 2, BLACK, .Glyph))
}

// White ink over black, from the middle of mono page 0.
light_glyph_scene :: proc() -> draw.List {
	upload := draw.Texture_Upload {
		atlas  = .Mono,
		page   = 0,
		rect   = {16, 32, 3, 1},
		pixels = coverage_strip[:],
		stride = 3,
	}
	uv := [4]f32{16.0 / MONO_PAGE, 32.0 / MONO_PAGE, 19.0 / MONO_PAGE, 33.0 / MONO_PAGE}
	return atlas_list(BLACK, upload, draw.sprite_instance({{8, 8}, {11, 9}}, uv, 0, WHITE, .Glyph))
}

// The color texels over white, once untinted and once at tint alpha 128.
image_scene :: proc() -> draw.List {
	upload := draw.Texture_Upload {
		atlas  = .Color,
		page   = 1,
		rect   = {4, 6, 2, 2},
		pixels = color_texels[:],
		stride = 8,
	}
	uv := [4]f32{4.0 / COLOR_PAGE, 6.0 / COLOR_PAGE, 6.0 / COLOR_PAGE, 8.0 / COLOR_PAGE}
	plain := draw.sprite_instance({{20, 20}, {22, 22}}, uv, 1, WHITE, .Image)
	faded := draw.sprite_instance({{30, 20}, {32, 22}}, uv, 1, {255, 255, 255, 128}, .Image)
	return atlas_list(WHITE, upload, plain, faded)
}

@(test)
glyph_draws_mono_coverage_with_the_directwrite_curve :: proc(t: ^testing.T) {
	list := dark_glyph_scene()
	defer draw.list_destroy(&list)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		// Black ink, so enhanced contrast 1: coverage 128 becomes alpha 0.464 after
		// contrast (0.668) and the gamma 1.8 correction, leaving 255 * 0.536 of white.
		expect_pixel(t, p, 8, 8, {0, 0, 0, 255})
		expect_pixel(t, p, 9, 8, {137, 137, 137, 255})
		expect_pixel(t, p, 10, 8, {255, 255, 255, 255})
		expect_pixel(t, p, 11, 8, {255, 255, 255, 255})
	}
}

@(test)
light_glyph_on_dark_gets_no_enhanced_contrast :: proc(t: ^testing.T) {
	list := light_glyph_scene()
	defer draw.list_destroy(&list)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		// White ink: contrast 0, and the gamma correction lifts coverage 128 to alpha 0.696.
		expect_pixel(t, p, 8, 8, {255, 255, 255, 255})
		expect_pixel(t, p, 9, 8, {178, 178, 178, 255})
		expect_pixel(t, p, 10, 8, {0, 0, 0, 255})
	}
}

@(test)
image_draws_premultiplied_color_texels_times_tint :: proc(t: ^testing.T) {
	list := image_scene()
	defer draw.list_destroy(&list)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 20, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 21, 20, {127, 255, 127, 255}) // half green over white
		expect_pixel(t, p, 20, 21, {255, 255, 255, 255})
		expect_pixel(t, p, 21, 21, {0, 0, 255, 255})
		expect_pixel(t, p, 30, 20, {255, 127, 127, 255}) // red at tint alpha 128 over white
		expect_pixel(t, p, 22, 20, {255, 255, 255, 255})
	}
}
