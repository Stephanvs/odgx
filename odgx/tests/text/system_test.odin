package text_test

import "core:testing"
import "trellis:draw"
import "trellis:text"

// The atlas position of a slot's glyph, in texels.
slot_texel :: proc(slot: text.Atlas_Slot, page_size: f32) -> [2]f32 {
	return slot.uv.xy * page_size
}

// Asks for every glyph of `str` at 14 px, pen at 0, and returns the statuses.
request_glyphs :: proc(s: ^text.System, str: string, allocator := context.temp_allocator) -> []text.Glyph_Status {
	run := text.shape_cached(s, str, .Ui)
	statuses := make([]text.Glyph_Status, len(run.glyphs), allocator)
	for g, i in run.glyphs {
		key, _ := text.glyph_key_for(g, 14, 0, .Coverage)
		_, statuses[i] = text.glyph(s, key)
	}
	return statuses
}

glyph_at_14 :: proc(s: ^text.System, str: string, mode := text.Raster_Mode.Coverage) -> (text.Atlas_Slot, text.Glyph_Status) {
	run := text.shape_cached(s, str, .Ui)
	key, _ := text.glyph_key_for(run.glyphs[0], 14, 0, mode)
	return text.glyph(s, key)
}

@(test)
the_shape_cache_returns_one_run_per_string_and_font :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	run := text.shape_cached(&s, "Run", .Ui)
	testing.expect(t, text.shape_cached(&s, "Run", .Ui) == run)
	expect_slice(t, glyph_ids(run^), []u32{50, 27, 20})

	mono := text.shape_cached(&s, "Run", .Mono)
	testing.expect(t, mono != run)
	testing.expect_value(t, mono.glyphs[0].face, text.Face_Index(2))
	testing.expect(t, text.shape_cached(&s, "Ran", .Ui) != run)

	// Size is not part of the key: one run serves every size, and the sizes
	// part ways at the glyph key.
	small, _ := text.glyph_key_for(run.glyphs[0], 14, 0, .Coverage)
	large, _ := text.glyph_key_for(run.glyphs[0], 28, 0, .Coverage)
	testing.expect_value(t, small.size_q4, 56)
	testing.expect_value(t, large.size_q4, 112)
	text.end_frame(&s)

	// The next frame finds the run in the previous generation and copies it
	// into the current one, so it gets a new address with the same glyphs.
	text.begin_frame(&s)
	again := text.shape_cached(&s, "Run", .Ui)
	testing.expect(t, again != run)
	expect_slice(t, glyph_ids(again^), []u32{50, 27, 20})
	expect_near(t, again.width_em, run.width_em)
	testing.expect(t, text.shape_cached(&s, "Run", .Ui) == again)
	text.end_frame(&s)
}

@(test)
glyph_keys_quantize_size_and_pen_position :: proc(t: ^testing.T) {
	g := text.Glyph {
		id   = 40,
		face = 1,
	}
	key, x := text.glyph_key_for(g, 14.1, 10.3, .Coverage)
	testing.expect_value(t, key, text.Glyph_Key{face = 1, id = 40, size_q4 = 56, subpx = 1, mode = .Coverage})
	testing.expect_value(t, x, 10)

	// A phase that rounds up to a whole pixel moves the pen to the next pixel.
	key, x = text.glyph_key_for(g, 14, 10.9, .Coverage)
	testing.expect_value(t, key.subpx, 0)
	testing.expect_value(t, x, 11)

	key, x = text.glyph_key_for(g, 14.1, 10.3, .Sdf)
	testing.expect_value(t, key, text.Glyph_Key{face = 1, id = 40, mode = .Sdf})
	testing.expect_value(t, x, 10.3)

	key, x = text.glyph_key_for(g, 14.1, 10.6, .Color)
	testing.expect_value(t, key, text.Glyph_Key{face = 1, id = 40, size_q4 = 56, mode = .Color})
	testing.expect_value(t, x, 11)
}

@(test)
the_skyline_packs_glyphs_bottom_left_with_one_texel_of_padding :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 64, mono_pages_max = 1}), text.Error.None)
	defer text.system_destroy(&s)
	text.begin_frame(&s)

	// Bitmaps at 14 px: H 8x10, e 8x9, l 3x11, o 8x9. Each takes its size plus
	// two texels, and goes where the skyline under it is lowest.
	run := text.shape_cached(&s, "Hello", .Ui)
	Expected :: struct {
		at, size, offset: [2]f32,
	}
	expected := [?]Expected {
		{{1, 1}, {8, 10}, {1, -10}},
		{{11, 1}, {8, 9}, {0, -8}},
		{{21, 1}, {3, 11}, {1, -11}},
		{{21, 1}, {3, 11}, {1, -11}},
		{{26, 1}, {8, 9}, {0, -8}},
	}
	for g, i in run.glyphs {
		key, _ := text.glyph_key_for(g, 14, 0, .Coverage)
		slot, status := text.glyph(&s, key)
		testing.expect_value(t, status, text.Glyph_Status.Ready)
		testing.expect_value(t, slot.atlas, draw.Atlas_Kind.Mono)
		testing.expect_value(t, slot.page, 0)
		testing.expect_value(t, slot_texel(slot, 64), expected[i].at)
		testing.expect_value(t, slot.size, expected[i].size)
		testing.expect_value(t, slot.offset, expected[i].offset)
		testing.expect_value(t, slot.uv.zw * 64, expected[i].at + expected[i].size)
	}
}

@(test)
a_frame_that_fills_the_only_page_fails_what_does_not_fit :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 32, mono_pages_max = 1}), text.Error.None)
	defer text.system_destroy(&s)
	text.begin_frame(&s)

	// a through f fill most of the page. g fails, and so do the next ones, but
	// m is short enough for the gap left in the bottom right corner. The next
	// frame still empties the page, in case its text is smaller.
	statuses := request_glyphs(&s, "abcdefghijklmnop")
	R :: text.Glyph_Status.Ready
	F :: text.Glyph_Status.Failed
	expect_slice(t, statuses, []text.Glyph_Status{R, R, R, R, R, R, F, F, F, F, F, F, R, F, F, F})
	testing.expect_value(t, len(s.mono.pages), 1)
	testing.expect_value(t, s.mono.shortfall, text.Shortfall.Full)
}

@(test)
a_full_atlas_defers_the_glyph_and_evicts_the_oldest_page_next_frame :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 32, mono_pages_max = 1}), text.Error.None)
	defer text.system_destroy(&s)

	// The glyphs that fit the page, as a_frame_that_fills_the_only_page_fails_
	// what_does_not_fit found them.
	text.begin_frame(&s)
	R :: text.Glyph_Status.Ready
	expect_slice(t, request_glyphs(&s, "abcdefm"), []text.Glyph_Status{R, R, R, R, R, R, R})
	text.end_frame(&s)

	// The page is full and this frame has not used it: defer, and evict it
	// before the next frame.
	text.begin_frame(&s)
	_, status := glyph_at_14(&s, "z")
	testing.expect_value(t, status, text.Glyph_Status.Deferred)
	testing.expect_value(t, s.mono.shortfall, text.Shortfall.Room)
	text.end_frame(&s)

	text.begin_frame(&s)
	testing.expect_value(t, s.mono.shortfall, text.Shortfall.None)
	testing.expect_value(t, s.generation, 1)
	testing.expect_value(t, s.mono.pages[0].generation, 1)
	z, z_status := glyph_at_14(&s, "z")
	testing.expect_value(t, z_status, text.Glyph_Status.Ready)
	testing.expect_value(t, slot_texel(z, 32), [2]f32{1, 1})

	// "a" sat at 1, 1 before the reset. Its entry is stale now, so it is
	// rasterized again and packed after "z".
	a, a_status := glyph_at_14(&s, "a")
	testing.expect_value(t, a_status, text.Glyph_Status.Ready)
	testing.expect_value(t, slot_texel(a, 32), [2]f32{10, 1})
	text.end_frame(&s)
}

@(test)
the_raster_budget_defers_glyphs_to_the_next_frame :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {raster_budget = 2}), text.Error.None)
	defer text.system_destroy(&s)

	text.begin_frame(&s)
	R :: text.Glyph_Status.Ready
	D :: text.Glyph_Status.Deferred
	expect_slice(t, request_glyphs(&s, "abc"), []text.Glyph_Status{R, R, D})
	text.end_frame(&s)

	text.begin_frame(&s)
	expect_slice(t, request_glyphs(&s, "abc"), []text.Glyph_Status{R, R, R})
	text.end_frame(&s)
}

@(test)
a_space_is_empty_and_spends_no_raster_budget :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {raster_budget = 1}), text.Error.None)
	defer text.system_destroy(&s)
	text.begin_frame(&s)

	slot, status := glyph_at_14(&s, " ")
	testing.expect_value(t, status, text.Glyph_Status.Empty)
	testing.expect_value(t, slot.size, [2]f32{0, 0})
	// A space has no outline, so it is answered without rasterizing: the one
	// rasterization of the budget goes to "a", and "b" waits for a frame.
	_, status = glyph_at_14(&s, " ")
	testing.expect_value(t, status, text.Glyph_Status.Empty)
	_, status = glyph_at_14(&s, "a")
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	_, status = glyph_at_14(&s, "b")
	testing.expect_value(t, status, text.Glyph_Status.Deferred)
}

@(test)
a_glyph_larger_than_a_page_fails :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 32}), text.Error.None)
	defer text.system_destroy(&s)
	text.begin_frame(&s)

	run := text.shape_cached(&s, "H", .Ui)
	key, _ := text.glyph_key_for(run.glyphs[0], 64, 0, .Coverage)
	_, status := text.glyph(&s, key)
	testing.expect_value(t, status, text.Glyph_Status.Failed)
	testing.expect_value(t, len(s.mono.pages), 0)
}

@(test)
uploads_cover_what_changed_since_the_last_flush :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {mono_page_size = 64}), text.Error.None)
	defer text.system_destroy(&s)
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	text.begin_frame(&s)

	// H (8x10 at 1, 1) and e (8x9 at 11, 1), each with its padding.
	request_glyphs(&s, "He")
	text.flush_uploads(&s, &list)
	testing.expect_value(t, len(list.uploads), 1)
	up := list.uploads[0]
	testing.expect_value(t, up.atlas, draw.Atlas_Kind.Mono)
	testing.expect_value(t, up.page, 0)
	testing.expect_value(t, up.rect, [4]i32{0, 0, 20, 12})
	testing.expect_value(t, up.stride, 64)
	testing.expect_value(t, len(up.pixels), 11 * 64 + 20)
	testing.expect(t, raw_data(up.pixels) == raw_data(s.mono.pages[0].pixels))

	// The padding row and column stay clear; the glyphs do not.
	padding, covered: int
	for x in 0 ..< 20 {padding += int(up.pixels[x])}
	for y in 0 ..< 12 {padding += int(up.pixels[y * 64])}
	for y in 1 ..< 11 {for x in 1 ..< 9 {covered += int(up.pixels[y * 64 + x])}}
	testing.expect_value(t, padding, 0)
	testing.expect(t, covered > 0)

	text.flush_uploads(&s, &list)
	testing.expect_value(t, len(list.uploads), 1)

	text.atlas_mark_all_dirty(&s)
	text.flush_uploads(&s, &list)
	testing.expect_value(t, len(list.uploads), 2)
	testing.expect_value(t, list.uploads[1].rect, [4]i32{0, 0, 64, 64})
	testing.expect_value(t, len(list.uploads[1].pixels), 64 * 64)
}

@(test)
color_glyphs_go_to_the_rgba_atlas_as_premultiplied_white :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs, {color_page_size = 64}), text.Error.None)
	defer text.system_destroy(&s)
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	text.begin_frame(&s)

	slot, status := glyph_at_14(&s, "H", .Color)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	testing.expect_value(t, slot.atlas, draw.Atlas_Kind.Color)
	testing.expect_value(t, slot_texel(slot, 64), [2]f32{1, 1})
	testing.expect_value(t, slot.size, [2]f32{8, 10})
	testing.expect_value(t, len(s.mono.pages), 0)

	text.flush_uploads(&s, &list)
	testing.expect_value(t, len(list.uploads), 1)
	up := list.uploads[0]
	testing.expect_value(t, up.atlas, draw.Atlas_Kind.Color)
	testing.expect_value(t, up.rect, [4]i32{0, 0, 10, 12})
	testing.expect_value(t, up.stride, 64 * 4)
	// Premultiplied white: every channel equals the alpha.
	covered, clear, not_premultiplied: int
	for y in 1 ..< 11 {
		for x in 1 ..< 9 {
			texel := up.pixels[(y * 64 + x) * 4:][:4]
			if texel[0] != texel[3] || texel[1] != texel[3] || texel[2] != texel[3] {not_premultiplied += 1}
			if texel[3] > 0 {covered += 1}
			if texel[3] == 0 {clear += 1}
		}
	}
	testing.expect_value(t, not_premultiplied, 0)
	testing.expect(t, covered > 0 && clear > 0, "the H has no covered or no clear texel")
}

@(test)
distance_field_glyphs_measure_in_em :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)
	text.begin_frame(&s)

	// H spans 93 to 614 by 0 to 698 font units: 4 to 30 by -34 to 0 px at the
	// 48 px reference size. The field adds SDF_RANGE_TEXELS on each side.
	slot, status := glyph_at_14(&s, "H", .Sdf)
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	expect_near(t, slot.size.x * 48, 26 + 2 * text.SDF_RANGE_TEXELS)
	expect_near(t, slot.size.y * 48, 34 + 2 * text.SDF_RANGE_TEXELS)
	expect_near(t, slot.offset.x * 48, 4 - text.SDF_RANGE_TEXELS)
	expect_near(t, slot.offset.y * 48, -34 - text.SDF_RANGE_TEXELS)
}

@(test)
empty_glyphs_at_any_size_never_fill_the_glyph_table :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	s: text.System
	testing.expect_value(t, text.system_init(&s, &fs), text.Error.None)
	defer text.system_destroy(&s)

	// 8,192 sizes by four pen phases: 32,768 keys for a space, 128 a frame.
	text.begin_frame(&s)
	space := text.shape_cached(&s, " ", .Ui).glyphs[0]
	text.end_frame(&s)
	for frame in 0 ..< 256 {
		text.begin_frame(&s)
		for i in 0 ..< 128 {
			n := frame * 128 + i
			key, _ := text.glyph_key_for(space, f32(1 + n / 4) / 4, f32(n % 4) / 4, .Coverage)
			_, status := text.glyph(&s, key)
			if status != .Empty {
				testing.expectf(t, false, "space at size_q4 %d, phase %d: %v", key.size_q4, key.subpx, status)
				return
			}
		}
		text.end_frame(&s)
	}

	text.begin_frame(&s)
	_, status := glyph_at_14(&s, "H")
	testing.expect_value(t, status, text.Glyph_Status.Ready)
	text.end_frame(&s)
}
