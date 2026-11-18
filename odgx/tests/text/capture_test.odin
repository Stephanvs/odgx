package text_test

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:os"
import "core:testing"
import "trellis:text"

CAPTURE_DIR :: "build/captures"
CAPTURE_FOREGROUND :: [3]u8{0xdc, 0xe0, 0xe5}
CAPTURE_BACKGROUND :: [3]u8{0x28, 0x2c, 0x33}
CAPTURE_MARGIN :: 12 // logical px

Capture_Line :: struct {
	str:  string,
	font: text.Font,
	size: f32, // logical px
}

CAPTURE_LINES :: [?]Capture_Line {
	{"The quick brown fox jumps over the lazy dog. 0123456789", .Ui, 14},
	{"Trellis shapes once in em units and draws at any size.", .Ui, 14},
	{"office affine (fi ffl) WAVE Type Ave, \"quoted\" & [brackets]", .Ui, 14},
	{"fn shape(s: ^Shaper) -> Run { return x != y && a >= b }", .Mono, 13},
}

// The CPU picture of the text path: shape, rasterize into the atlas, and copy
// each glyph's coverage from the atlas page into an image. Writes
// text-cpu-<percent>.png under build/captures for a person to look at.
@(test)
text_composites_from_atlas_coverage_at_100_and_200_percent :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	os.make_directory_all(CAPTURE_DIR)

	for scale in ([?]f32{1, 2}) {
		s: text.System
		testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
		defer text.system_destroy(&s)
		text.begin_frame(&s)

		lines := CAPTURE_LINES
		width, height: f32 = 0, CAPTURE_MARGIN
		for line in lines {
			run := text.shape_cached(&s, line.str, line.font)
			width = max(width, text.measure(run, line.size).x)
			height += text.line_metrics(&s, line.font, line.size).line_height
		}
		img := image.Image {
			width    = int(math.ceil((width + 2 * CAPTURE_MARGIN) * scale)),
			height   = int(math.ceil((height + CAPTURE_MARGIN) * scale)),
			channels = 3,
			depth    = 8,
		}
		resize(&img.pixels, img.width * img.height * 3)
		defer delete(img.pixels)
		background := CAPTURE_BACKGROUND
		for i in 0 ..< img.width * img.height {copy(img.pixels[i * 3:][:3], background[:])}

		top := f32(CAPTURE_MARGIN) * scale
		drawn, outside := 0, 0
		for line in lines {
			size := line.size * scale
			metrics := text.line_metrics(&s, line.font, size)
			baseline := math.round(top + metrics.ascent)
			top += metrics.line_height
			run := text.shape_cached(&s, line.str, line.font)
			for g in run.glyphs {
				if .Line_Break in g.flags {continue}
				key, draw_x := text.glyph_key_for(g, size, CAPTURE_MARGIN * scale + g.x_em * size, .Coverage)
				slot, status := text.glyph(&s, key)
				testing.expectf(t, status == .Ready || status == .Empty, "glyph %d of %q: %v", g.id, line.str, status)
				if status != .Ready {continue}
				origin := [2]int{int(draw_x + slot.offset.x), int(baseline + math.round(g.y_em * size) + slot.offset.y)}
				if !composite_glyph(&img, &s, slot, origin) {outside += 1}
				drawn += 1
			}
		}
		testing.expect_value(t, outside, 0)
		testing.expect(t, drawn > 150)

		path := fmt.tprintf("%s/text-cpu-%d.png", CAPTURE_DIR, int(scale * 100))
		testing.expectf(t, png.save_to_file(path, &img) == nil, "cannot write %s", path)
	}
}

// Blends one glyph's coverage over the image in sRGB space. False when part of
// the bitmap would land outside the image, which would clip the glyph.
composite_glyph :: proc(img: ^image.Image, s: ^text.System, slot: text.Atlas_Slot, origin: [2]int) -> bool {
	page := s.mono.pages[slot.page]
	page_size := int(s.mono.page_size)
	at := [2]int{int(slot.uv.x * f32(page_size)), int(slot.uv.y * f32(page_size))}
	size := [2]int{int(slot.size.x), int(slot.size.y)}
	inside := origin.x >= 0 && origin.y >= 0 && origin.x + size.x <= img.width && origin.y + size.y <= img.height
	if !inside {return false}
	foreground := CAPTURE_FOREGROUND
	for y in 0 ..< size.y {
		for x in 0 ..< size.x {
			coverage := f32(page.pixels[(at.y + y) * page_size + at.x + x]) / 255
			texel := img.pixels[((origin.y + y) * img.width + origin.x + x) * 3:][:3]
			for &channel, c in texel {
				blended := f32(channel) + (f32(foreground[c]) - f32(channel)) * coverage
				channel = u8(math.round(blended))
			}
		}
	}
	return true
}
