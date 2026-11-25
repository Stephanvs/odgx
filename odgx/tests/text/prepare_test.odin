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
a_call_that_finds_no_room_returns_zero_and_leaves_the_atlas_as_it_was :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	// One page of 128 texels holds a few glyphs of 48 px and their fields.
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 128, mono_pages_max = 1}), text.Error.None)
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
