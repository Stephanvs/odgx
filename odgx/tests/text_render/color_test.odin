package text_render_test

import "core:testing"
import "trellis:draw"
import "trellis:gpu"
import "trellis:text"

// A Color-mode "H" at 28 px, drawn untinted as an Image over black by the CPU
// reference renderer. The atlas holds premultiplied texels, so where the glyph
// has no coverage the black shows through, and its stems are white.
@(test)
a_color_glyph_over_black_is_white_ink_on_black :: proc(t: ^testing.T) {
	fonts: text.Font_Set
	load_fonts(t, &fonts)
	defer text.font_set_destroy(&fonts)
	sys: text.System
	testing.expect_value(t, text.system_init(&sys, &fonts), text.Error.None)
	defer text.system_destroy(&sys)
	list: draw.List
	testing.expect_value(t, draw.list_init(&list, 16), nil)
	defer draw.list_destroy(&list)

	text.begin_frame(&sys)
	defer text.end_frame(&sys)
	draw.list_reset(&list, {32, 32}, {0, 0, 0, 255})
	run := text.shape_cached(&sys, "H", .Ui)
	key, _ := text.glyph_key_for(run.glyphs[0], 28, 0, .Color)
	slot, status := text.glyph(&sys, key)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	testing.expect_value(t, slot.size, [2]f32{16, 20})
	corner := [2]f32{4, 4}
	testing.expect(t, draw.push(&list, draw.sprite_instance({corner, corner + slot.size}, slot.uv, slot.page, {255, 255, 255, 255}, .Image)))
	text.flush_uploads(&sys, &list)
	img, err := gpu.reference_render(&list, nil)
	testing.expect_value(t, err, gpu.Error.None)
	defer delete(img.pixels)

	// The bitmap starts at pixel 4, 4: its column 1 is the left stem, its row 10
	// the crossbar, and column 8 is clear above and below the crossbar.
	testing.expect_value(t, pixel_at(img, 5, 9), [4]u8{255, 255, 255, 255}) // the left stem
	testing.expect_value(t, pixel_at(img, 12, 14), [4]u8{255, 255, 255, 255}) // the crossbar
	testing.expect_value(t, pixel_at(img, 12, 8), [4]u8{0, 0, 0, 255}) // between the stems, above
	testing.expect_value(t, pixel_at(img, 12, 19), [4]u8{0, 0, 0, 255}) // between the stems, below
	testing.expect_value(t, pixel_at(img, 2, 2), [4]u8{0, 0, 0, 255}) // outside the glyph's rectangle
}
