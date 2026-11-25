package text_test

import "core:slice"
import "core:testing"
import "odgx:text"

// Draws each of `labels` in Lilex as distance-field glyphs, as a frame that
// shows names does, and returns how many glyphs that frame rasterized.
draw_sdf :: proc(t: ^testing.T, s: ^text.System, labels: ..string) -> (rasterized: int) {
	text.begin_frame(s)
	defer text.end_frame(s)
	for label in labels {
		for g in text.shape_cached(s, label, .Mono).glyphs {
			key, _ := text.glyph_key_for(g, 0, 0, .Sdf)
			_, status := text.glyph(s, key)
			testing.expect_value(t, status, text.Glyph_Status.Ready)
		}
	}
	return s.raster_spent
}

// One call of prepare_sdf_glyphs in a frame of its own.
prepare :: proc(s: ^text.System, str: string, count: int) -> (missing: int) {
	text.begin_frame(s)
	defer text.end_frame(s)
	return text.prepare_sdf_glyphs(s, str, .Mono, count)
}

@(test)
glyphs_prepared_ahead_cost_the_frame_that_draws_them_no_rasterization :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, prepare(&s, "symbol_42", 3), 6)
	testing.expect_value(t, prepare(&s, "symbol_42", 3), 3)
	testing.expect_value(t, prepare(&s, "symbol_42", 3), 0)
	testing.expect_value(t, draw_sdf(t, &s, "symbol_42", "symbol_24", "boo"), 0)
}

@(test)
a_call_rasterizes_at_most_its_count_and_the_next_goes_on_from_there :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, prepare(&s, "abcdef", 4), 2)
	testing.expect_value(t, s.mono.glyphs.count, 4)
	testing.expect_value(t, draw_sdf(t, &s, "abcd"), 0)
	testing.expect_value(t, prepare(&s, "abcdef", 4), 0)
	testing.expect_value(t, s.mono.glyphs.count, 6)
	testing.expect_value(t, draw_sdf(t, &s, "fe"), 0)
}

@(test)
a_call_for_glyphs_already_made_changes_nothing :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, prepare(&s, "a b", 10), 0)
	testing.expect_value(t, s.mono.glyphs.count, 2) // the space has no glyph to make
	before, after: [dynamic]u8
	defer delete(before)
	defer delete(after)
	held_bytes(s.mono.glyphs, &before)
	testing.expect_value(t, prepare(&s, "a b", 10), 0)
	held_bytes(s.mono.glyphs, &after)
	testing.expect(t, slice.equal(before[:], after[:]), "a call for glyphs already made wrote to the glyph table")
}

// Lilex draws "<=>" with three glyphs of its own, not those of "<", "=", and
// ">". The call makes the glyphs of the characters, and a label "<=>" makes
// its own when it is drawn, all in the frame that draws it.
@(test)
each_character_is_made_on_its_own_and_a_ligature_when_it_is_drawn :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, prepare(&s, "<=>", 10), 0)
	testing.expect_value(t, s.mono.glyphs.count, 3)
	testing.expect_value(t, draw_sdf(t, &s, "<", "=", ">"), 0)
	testing.expect_value(t, draw_sdf(t, &s, "<=>"), 3)
}

@(test)
a_call_that_finds_no_room_returns_zero_and_a_second_leaves_the_atlas_as_it_was :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	// A page of 128 texels holds a few glyphs of 48 px and their fields. Glyphs
	// made ahead fill the first and leave the second to the frames that draw.
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 128, mono_pages_max = 2}), text.Error.None)
	defer text.system_destroy(&s)

	ALPHABET :: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
	testing.expect_value(t, prepare(&s, ALPHABET, 100), 0)
	made := s.mono.glyphs.count
	testing.expectf(t, made > 0 && made < len(ALPHABET), "the page took %d of %d glyphs", made, len(ALPHABET))

	pixels := slice.clone(s.mono.pages[0].pixels)
	defer delete(pixels)
	skyline := slice.clone(s.mono.pages[0].skyline[:])
	defer delete(skyline)
	table: [dynamic]u8
	defer delete(table)
	held_bytes(s.mono.glyphs, &table)
	generation := s.generation

	testing.expect_value(t, prepare(&s, ALPHABET, 100), 0)
	text.begin_frame(&s) // a frame after the call evicts nothing
	text.end_frame(&s)

	again: [dynamic]u8
	defer delete(again)
	held_bytes(s.mono.glyphs, &again)
	testing.expect(t, slice.equal(table[:], again[:]), "a call that found no room wrote to the glyph table")
	testing.expect(t, slice.equal(pixels, s.mono.pages[0].pixels), "a call that found no room wrote to the page")
	testing.expect(t, slice.equal(skyline, s.mono.pages[0].skyline[:]), "a call that found no room packed into the page")
	testing.expect_value(t, len(s.mono.pages), 1)
	testing.expect_value(t, s.generation, generation)
}

// The reviewer's case. A page of 72 texels holds "i" and "W" side by side.
// Glyphs made ahead in the frame that draws "iW" must leave "W" its room.
@(test)
glyphs_made_ahead_never_take_the_only_page_from_a_drawn_glyph :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 72, mono_pages_max = 1}), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, draw_sdf(t, &s, "i"), 1)
	text.begin_frame(&s)
	testing.expect_value(t, text.prepare_sdf_glyphs(&s, "abcdefghjklmnopqrstuvwxyz", .Mono, 100), 0)
	testing.expect_value(t, s.mono.glyphs.count, 1)
	for g in text.shape_cached(&s, "iW", .Mono).glyphs {
		key, _ := text.glyph_key_for(g, 0, 0, .Sdf)
		_, status := text.glyph(&s, key)
		testing.expect_value(t, status, text.Glyph_Status.Ready)
	}
	testing.expect_value(t, s.mono.shortfall, text.Shortfall.None)
	text.end_frame(&s)
	testing.expect_value(t, draw_sdf(t, &s, "iW"), 0)
}

// With three pages, glyphs made ahead fill two and leave the third untouched
// for the frames that draw, and the pages they fill are not used by the frame
// that made them, so the next eviction may take them first.
@(test)
glyphs_made_ahead_leave_one_page_untouched_and_mark_no_page_used :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 72, mono_pages_max = 3}), text.Error.None)
	defer text.system_destroy(&s)

	ALPHABET :: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
	text.begin_frame(&s)
	testing.expect_value(t, text.prepare_sdf_glyphs(&s, ALPHABET, .Mono, 100), 0)
	frame := s.frame
	text.end_frame(&s)
	testing.expect_value(t, len(s.mono.pages), 2)
	for page in s.mono.pages {testing.expect(t, page.last_used < frame, "a glyph made ahead marked its page as used")}
	testing.expect_value(t, text.prepare_sdf_glyphs(&s, ALPHABET, .Mono, 100), 0)
	testing.expect_value(t, len(s.mono.pages), 2)
	testing.expect_value(t, draw_sdf(t, &s, "@"), 1)
	testing.expect_value(t, len(s.mono.pages), 3)
}

@(test)
a_count_of_zero_or_less_makes_nothing_and_returns_zero :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, prepare(&s, "abc", 0), 0)
	testing.expect_value(t, prepare(&s, "abc", 0), 0)
	testing.expect_value(t, prepare(&s, "abc", -1), 0)
	testing.expect_value(t, s.mono.glyphs.count, 0)
}

// The reviewer's case. A page of 16 texels is too small for any glyph of 48 px.
@(test)
a_glyph_that_cannot_be_made_is_not_counted :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 16, mono_pages_max = 1}), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, prepare(&s, "AB", 1), 1)
	testing.expect_value(t, prepare(&s, "AB", 1), 0)
	testing.expect_value(t, prepare(&s, "AB", 1), 0)
	testing.expect_value(t, s.mono.glyphs.count, 0)
}

@(test)
the_number_returned_counts_glyphs_not_characters :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	testing.expect_value(t, prepare(&s, "abbbbb", 1), 1)
	testing.expect_value(t, s.mono.glyphs.count, 1)
	testing.expect_value(t, prepare(&s, "abbbbb", 1), 0)
	testing.expect_value(t, s.mono.glyphs.count, 2)
	testing.expect_value(t, prepare(&s, "bbbbbb", 1), 0)
	testing.expect_value(t, prepare(&s, "cccccc", 0), 0)
	testing.expect_value(t, prepare(&s, "cccccc", 1), 0)
	testing.expect_value(t, s.mono.glyphs.count, 3)
}

// A page of 28 texels holds "." and "," but not "W" or "M". A caller that
// calls until 0 ends, after one call per glyph it tried.
@(test)
a_caller_that_calls_until_zero_ends_when_some_glyphs_cannot_be_made :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 28, mono_pages_max = 8}), text.Error.None)
	defer text.system_destroy(&s)

	returned: [dynamic]int
	defer delete(returned)
	for _ in 0 ..< 10 {
		append(&returned, prepare(&s, "W.M,", 1))
		if returned[len(returned) - 1] == 0 {break}
	}
	testing.expect_value(t, len(returned), 4)
	testing.expect(t, slice.equal(returned[:], []int{3, 2, 1, 0}), "the numbers returned were not 3, 2, 1, 0")
	testing.expect_value(t, s.mono.glyphs.count, 2)
}
