package gpu_test

import "core:image"
import "core:testing"
import "trellis:draw"
import "trellis:gpu"

// The default page sizes of gpu.Device_Desc, which capture_list uses.
MONO_PAGE :: 2048
COLOR_PAGE :: 1024

// Renders a 64 x 64 scene whose atlas pixels arrive through list.uploads, the
// way a self-contained list from uitest carries them.
@(private = "file")
render_with_uploads :: proc(t: ^testing.T, clear: draw.Color, uploads: []draw.Texture_Upload, instances: []draw.Instance) -> image.Image {
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {64, 64}, clear)
	append(&list.uploads, ..uploads)
	for inst in instances {draw.push(&list, inst)}
	img, err := gpu.capture_list(&list, nil)
	testing.expect_value(t, err, gpu.Error.None)
	return img
}

@(private = "file")
pixel_at :: proc(img: image.Image, x, y: int) -> [4]u8 {
	i := (y * img.width + x) * 4
	return {img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
}

@(private = "file")
expect_near :: proc(t: ^testing.T, img: image.Image, x, y: int, expected: [4]u8, loc := #caller_location) {
	got := pixel_at(img, x, y)
	close := true
	for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(expected[c])) <= 1}
	testing.expectf(t, close, "pixel (%d, %d) is %v, expected %v", x, y, got, expected, loc = loc)
}

// A strip of coverage 255, 128, 0 on mono page 2, drawn one texel per pixel so
// each pixel samples one texel center exactly.
@(private = "file")
coverage_strip := [3]u8{255, 128, 0}

@(test)
glyph_draws_mono_coverage_with_the_directwrite_curve :: proc(t: ^testing.T) {
	upload := draw.Texture_Upload {
		atlas  = .Mono,
		page   = 2,
		rect   = {0, 0, 3, 1},
		pixels = coverage_strip[:],
		stride = 3,
	}
	uv := [4]f32{0, 0, 3.0 / MONO_PAGE, 1.0 / MONO_PAGE}
	dark := draw.sprite_instance({{8, 8}, {11, 9}}, uv, 2, {0, 0, 0, 255}, .Glyph)
	img := render_with_uploads(t, {255, 255, 255, 255}, {upload}, {dark})
	defer delete(img.pixels)

	// Black ink, so enhanced contrast 1: coverage 128 becomes alpha 0.464 after
	// contrast (0.668) and the gamma 1.8 correction, leaving 255 * 0.536 of white.
	expect_near(t, img, 8, 8, {0, 0, 0, 255})
	expect_near(t, img, 9, 8, {137, 137, 137, 255})
	expect_near(t, img, 10, 8, {255, 255, 255, 255})
	expect_near(t, img, 11, 8, {255, 255, 255, 255})
}

@(test)
light_glyph_on_dark_gets_no_enhanced_contrast :: proc(t: ^testing.T) {
	upload := draw.Texture_Upload {
		atlas  = .Mono,
		page   = 0,
		rect   = {16, 32, 3, 1},
		pixels = coverage_strip[:],
		stride = 3,
	}
	uv := [4]f32{16.0 / MONO_PAGE, 32.0 / MONO_PAGE, 19.0 / MONO_PAGE, 33.0 / MONO_PAGE}
	light := draw.sprite_instance({{8, 8}, {11, 9}}, uv, 0, {255, 255, 255, 255}, .Glyph)
	img := render_with_uploads(t, {0, 0, 0, 255}, {upload}, {light})
	defer delete(img.pixels)

	// White ink: contrast 0, and the gamma correction lifts coverage 128 to alpha 0.696.
	expect_near(t, img, 8, 8, {255, 255, 255, 255})
	expect_near(t, img, 9, 8, {178, 178, 178, 255})
	expect_near(t, img, 10, 8, {0, 0, 0, 255})
}

@(test)
image_draws_premultiplied_color_texels_times_tint :: proc(t: ^testing.T) {
	// 2 x 2 premultiplied texels: red, half green, transparent, blue.
	texels := [16]u8{255, 0, 0, 255, 0, 128, 0, 128, 0, 0, 0, 0, 0, 0, 255, 255}
	upload := draw.Texture_Upload {
		atlas  = .Color,
		page   = 1,
		rect   = {4, 6, 2, 2},
		pixels = texels[:],
		stride = 8,
	}
	uv := [4]f32{4.0 / COLOR_PAGE, 6.0 / COLOR_PAGE, 6.0 / COLOR_PAGE, 8.0 / COLOR_PAGE}
	plain := draw.sprite_instance({{20, 20}, {22, 22}}, uv, 1, {255, 255, 255, 255}, .Image)
	faded := draw.sprite_instance({{30, 20}, {32, 22}}, uv, 1, {255, 255, 255, 128}, .Image)
	img := render_with_uploads(t, {255, 255, 255, 255}, {upload}, {plain, faded})
	defer delete(img.pixels)

	expect_near(t, img, 20, 20, {255, 0, 0, 255})
	expect_near(t, img, 21, 20, {127, 255, 127, 255}) // half green over white
	expect_near(t, img, 20, 21, {255, 255, 255, 255})
	expect_near(t, img, 21, 21, {0, 0, 255, 255})
	expect_near(t, img, 30, 20, {255, 127, 127, 255}) // red at tint alpha 128 over white
	expect_near(t, img, 22, 20, {255, 255, 255, 255})
}
