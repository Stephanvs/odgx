package text_render_test

import "core:image"
import "core:math"
import "core:testing"
import "trellis:draw"
import specimen "trellis:examples/text"
import "trellis:gpu"
import "trellis:text"

DARK :: specimen.EDITOR
LIGHT :: specimen.TEXT

// Inclusive min, exclusive max, in target pixels.
Bounds :: struct {
	min, max: [2]int,
}

@(test)
solid_glyph_draws_the_exact_text_color_on_either_background :: proc(t: ^testing.T) {
	light_on_dark := capture_line(t, "█", .Mono, 13, 1, LIGHT, DARK, {32, 32})
	defer delete(light_on_dark.pixels)
	dark_on_light := capture_line(t, "█", .Mono, 13, 1, DARK, LIGHT, {32, 32})
	defer delete(dark_on_light.pixels)

	testing.expect_value(t, ink_bounds(light_on_dark, DARK), Bounds{{8, 11}, {16, 29}})
	testing.expect_value(t, pixel_at(light_on_dark, 12, 18), [4]u8{0xDC, 0xE0, 0xE5, 0xFF})
	testing.expect_value(t, pixel_at(light_on_dark, 1, 1), [4]u8{0x28, 0x2C, 0x33, 0xFF})
	testing.expect_value(t, pixel_at(light_on_dark, 30, 30), [4]u8{0x28, 0x2C, 0x33, 0xFF})
	testing.expect_value(t, pixel_at(dark_on_light, 12, 18), [4]u8{0x28, 0x2C, 0x33, 0xFF})
	testing.expect_value(t, pixel_at(dark_on_light, 1, 1), [4]u8{0xDC, 0xE0, 0xE5, 0xFF})
}

@(test)
ink_bounds_at_200_percent_are_twice_those_at_100_percent :: proc(t: ^testing.T) {
	at_100 := capture_line(t, specimen.PANGRAM, .Ui, 14, 1, LIGHT, DARK, {400, 32})
	defer delete(at_100.pixels)
	at_200 := capture_line(t, specimen.PANGRAM, .Ui, 14, 2, LIGHT, DARK, {400, 32})
	defer delete(at_200.pixels)

	single := ink_bounds(at_100, DARK)
	double := ink_bounds(at_200, DARK)
	testing.expect_value(t, single, Bounds{{8, 13}, {376, 27}})
	for axis in 0 ..< 2 {
		testing.expectf(t, abs(double.min[axis] - 2 * single.min[axis]) <= 1, "min %d at 200%% is %d, at 100%% %d", axis, double.min[axis], single.min[axis])
		testing.expectf(t, abs(double.max[axis] - 2 * single.max[axis]) <= 1, "max %d at 200%% is %d, at 100%% %d", axis, double.max[axis], single.max[axis])
	}
}

@(test)
drawing_the_same_text_twice_uploads_nothing_the_second_time :: proc(t: ^testing.T) {
	fonts: text.Font_Set
	load_fonts(t, &fonts)
	defer text.font_set_destroy(&fonts)
	sys: text.System
	// A budget that rasterizes the whole specimen in the first frame.
	testing.expect_value(t, text.system_init(&sys, &fonts, {raster_budget = 4096}), text.Error.None)
	defer text.system_destroy(&sys)
	list: draw.List
	testing.expect_value(t, draw.list_init(&list, specimen.MAX_INSTANCES), nil)
	defer draw.list_destroy(&list)

	uploads: [2]int
	hashes: [2]u64
	tallies: [2]specimen.Tally
	for frame in 0 ..< 2 {
		text.begin_frame(&sys)
		tallies[frame] = specimen.specimen(&list, &sys, specimen.specimen_size_px(1), 1, false)
		text.flush_uploads(&sys, &list)
		uploads[frame] = len(list.uploads)
		hashes[frame] = draw.list_hash(&list)
		text.end_frame(&sys)
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, uploads, [2]int{1, 0})
	testing.expect_value(t, tallies[0].deferred, 0)
	testing.expect_value(t, tallies[1], tallies[0])
	testing.expect_value(t, hashes[1], hashes[0])
}

// The pen of a probe line in logical px, y on the baseline. Whole logical
// pixels land on whole target pixels at every scale, so a line's position
// scales exactly and only its glyphs' own pixels differ between scales.
LINE_ORIGIN :: [2]f32{8, 24}

// Draws `str` as one line on a `target` (logical px) filled with `background`,
// with its pen at LINE_ORIGIN, and captures it on the software adapter.
capture_line :: proc(t: ^testing.T, str: string, font: text.Font, size: f32, scale: f32, ink, background: draw.Color, target: [2]f32, loc := #caller_location) -> image.Image {
	fonts: text.Font_Set
	load_fonts(t, &fonts, loc)
	defer text.font_set_destroy(&fonts)
	sys: text.System
	testing.expect_value(t, text.system_init(&sys, &fonts), text.Error.None, loc = loc)
	defer text.system_destroy(&sys)
	list: draw.List
	testing.expect_value(t, draw.list_init(&list, 256), nil, loc = loc)
	defer draw.list_destroy(&list)

	text.begin_frame(&sys)
	defer text.end_frame(&sys)
	size_px := size * scale
	draw.list_reset(&list, {i32(math.ceil(target.x * scale)), i32(math.ceil(target.y * scale))}, background)
	run := text.shape_cached(&sys, str, font)
	origin := LINE_ORIGIN * scale
	tally: specimen.Tally
	specimen.push_line(&list, &sys, run.glyphs, size_px, origin, ink, 0, &tally)
	testing.expectf(t, tally.drawn > 0 && tally.deferred == 0 && tally.failed == 0 && tally.outside == 0, "%q: %v", str, tally, loc = loc)
	text.flush_uploads(&sys, &list)
	img, err := gpu.capture_list(&list, nil)
	testing.expect_value(t, err, gpu.Error.None, loc = loc)
	return img
}

pixel_at :: proc(img: image.Image, x, y: int) -> [4]u8 {
	i := (y * img.width + x) * 4
	return {img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
}

// The smallest rectangle holding every pixel that is not the background.
ink_bounds :: proc(img: image.Image, background: draw.Color) -> Bounds {
	bounds := Bounds{{img.width, img.height}, {0, 0}}
	for y in 0 ..< img.height {
		for x in 0 ..< img.width {
			if pixel_at(img, x, y) == cast([4]u8)background {continue}
			bounds.min = {min(bounds.min.x, x), min(bounds.min.y, y)}
			bounds.max = {max(bounds.max.x, x + 1), max(bounds.max.y, y + 1)}
		}
	}
	return bounds
}
