package text_test

import "core:testing"
import "trellis:text"

// The n-th of a series of distinct keys: Plex glyphs from 1 to 4 px in all four
// phases. Their bitmaps are tiny, so tens of thousands share one atlas page.
tiny_glyph_key :: proc(n: int) -> text.Glyph_Key {
	return {face = 0, id = u32(1 + n / 52), size_q4 = u16(4 + n % 52 / 4), subpx = u8(n % 4), mode = .Coverage}
}

@(test)
a_full_glyph_table_makes_room_for_new_glyphs :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {raster_budget = 1000}), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	h, _ := glyph_at_14(&s, "H")
	text.end_frame(&s)

	// 40,000 new glyphs over 40 frames, more than the glyph table holds. Every
	// frame also draws "H", which keeps its place throughout.
	n := 0
	refused := text.Glyph_Status.Ready
	fill: for _ in 0 ..< 40 {
		text.begin_frame(&s)
		defer text.end_frame(&s)
		again, again_status := glyph_at_14(&s, "H")
		testing.expect_value(t, again_status, text.Glyph_Status.Ready)
		testing.expect_value(t, again, h)
		for placed := 0; placed < 1000; n += 1 {
			_, status := text.glyph(&s, tiny_glyph_key(n))
			#partial switch status {
			case .Ready:
				placed += 1
			case .Deferred, .Failed:
				refused = status
				break fill
			}
		}
	}
	testing.expectf(t, refused == .Ready, "new glyph %d came back %v", n, refused)

	// As the report found it: one glyph of the other atlas, in a new frame.
	text.begin_frame(&s)
	_, status := glyph_at_14(&s, "H", .Color)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	text.end_frame(&s)
}

@(test)
a_frame_that_overflows_the_glyph_table_keeps_what_it_placed :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {raster_budget = 50_000}), text.Error.None)
	defer text.system_destroy(&s)

	// One frame asks for 45,000 new glyphs, more than the table holds. The
	// ones it cannot hold fail, and the ones it placed stay where they are.
	text.begin_frame(&s)
	first: text.Atlas_Slot
	first_n := -1
	failed := 0
	for n in 0 ..< 45_000 {
		slot, status := text.glyph(&s, tiny_glyph_key(n))
		if status == .Ready && first_n < 0 {first, first_n = slot, n}
		if status == .Failed {failed += 1}
	}
	testing.expectf(t, failed > 0, "a frame of 45,000 glyphs failed none")
	again, status := text.glyph(&s, tiny_glyph_key(first_n))
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	testing.expect_value(t, again, first)
	text.end_frame(&s)

	// The next frame makes room for its own glyphs.
	text.begin_frame(&s)
	_, status = glyph_at_14(&s, "H")
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	_, status = glyph_at_14(&s, "H", .Color)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	text.end_frame(&s)
}
