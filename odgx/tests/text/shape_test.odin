package text_test

import "core:c"
import "core:slice"
import "core:testing"
import "trellis:text"
import stbtt "vendor:stb/truetype"

EPSILON :: 1e-4

expect_near :: proc(t: ^testing.T, actual, expected: f32, loc := #caller_location) {
	testing.expectf(t, abs(actual - expected) < EPSILON, "got %v, expected %v", actual, expected, loc = loc)
}

glyph_ids :: proc(run: text.Shaped_Run, allocator := context.temp_allocator) -> []u32 {
	ids := make([]u32, len(run.glyphs), allocator)
	for g, i in run.glyphs {ids[i] = g.id}
	return ids
}

glyph_clusters :: proc(run: text.Shaped_Run, allocator := context.temp_allocator) -> []u32 {
	clusters := make([]u32, len(run.glyphs), allocator)
	for g, i in run.glyphs {clusters[i] = g.cluster}
	return clusters
}

expect_slice :: proc(t: ^testing.T, actual, expected: []$T, loc := #caller_location) {
	testing.expectf(t, len(actual) == len(expected), "got %v, expected %v", actual, expected, loc = loc)
	if len(actual) != len(expected) {return}
	for v, i in actual {
		testing.expectf(t, v == expected[i], "got %v, expected %v", actual, expected, loc = loc)
		if v != expected[i] {return}
	}
}

@(test)
latin_text_shapes_one_glyph_per_letter_at_the_fonts_own_advances :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	str := "Hello world"
	run := text.shape(&shaper, str, .Ui)
	defer text.shaped_run_destroy(&run)

	expect_slice(t, glyph_ids(run), []u32{40, 9, 18, 18, 21, 3, 29, 21, 24, 18, 8})
	expect_slice(t, glyph_clusters(run), []u32{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10})
	testing.expect_value(t, run.byte_len, 11)
	expect_near(t, run.width_em, 5.133)
	expect_near(t, run.ascent_em, 1.025)
	expect_near(t, run.descent_em, 0.275)

	// The same width read from the font through stb_truetype: hmtx advances plus
	// the pair kerning, which for these pairs is the one "ll" pair at -10.
	info: stbtt.fontinfo
	testing.expect(t, bool(stbtt.InitFont(&info, raw_data(PLEX_REGULAR), 0)))
	advance_units, kern_units: c.int
	previous: c.int = -1
	for r in str {
		id := stbtt.FindGlyphIndex(&info, r)
		advance, bearing: c.int
		stbtt.GetGlyphHMetrics(&info, id, &advance, &bearing)
		advance_units += advance
		if previous >= 0 {kern_units += stbtt.GetGlyphKernAdvance(&info, previous, id)}
		previous = id
	}
	testing.expect_value(t, advance_units, 5143)
	testing.expect_value(t, kern_units, -10)
	expect_near(t, run.width_em, f32(advance_units + kern_units) / 1000)
}

@(test)
a_ligature_is_one_glyph_whose_cluster_spans_both_letters :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	run := text.shape(&shaper, "office", .Ui)
	defer text.shaped_run_destroy(&run)

	// "o", "f", the "fi" ligature, "c", "e": the ligature's cluster starts at the
	// "f" of "fi", byte 2, and the next cluster at byte 4.
	expect_slice(t, glyph_ids(run), []u32{21, 10, 197, 7, 9})
	expect_slice(t, glyph_clusters(run), []u32{0, 1, 2, 4, 5})
}

@(test)
a_codepoint_the_first_face_lacks_comes_from_the_next_face :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	testing.expect_value(t, text.font_set_add_face(&fs, .Mono, PLEX_REGULAR), text.Error.None)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	// Mono is now Plex (face 3), then Lilex (face 2). Plex has "a" but no box
	// drawing, so U+2500 falls through to Lilex.
	run := text.shape(&shaper, "a─", .Mono)
	defer text.shaped_run_destroy(&run)
	testing.expect_value(t, len(run.glyphs), 2)
	testing.expect_value(t, run.glyphs[0].face, text.Face_Index(3))
	testing.expect_value(t, run.glyphs[0].id, 4)
	testing.expect_value(t, run.glyphs[1].face, text.Face_Index(2))
	testing.expect_value(t, run.glyphs[1].id, 1266)
	testing.expect_value(t, run.glyphs[1].cluster, 1)
	expect_near(t, run.glyphs[1].x_em, 0.534)
	expect_near(t, run.glyphs[1].advance_em, 0.6)

	// The Ui stack is Plex alone, so the same codepoint is Plex's .notdef there.
	alone := text.shape(&shaper, "─", .Ui)
	defer text.shaped_run_destroy(&alone)
	testing.expect_value(t, len(alone.glyphs), 1)
	testing.expect_value(t, alone.glyphs[0].face, text.Face_Index(0))
	testing.expect_value(t, alone.glyphs[0].id, 0)
}

@(test)
an_icon_codepoint_comes_from_the_icons_stack :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	before := text.shape(&shaper, COMMAND_ICON, .Icons)
	defer text.shaped_run_destroy(&before)
	testing.expect_value(t, len(before.glyphs), 0)
	testing.expect_value(t, before.byte_len, 3)

	testing.expect_value(t, text.font_set_add_face(&fs, .Icons, LUCIDE), text.Error.None)
	icon := text.shape(&shaper, COMMAND_ICON, .Icons)
	defer text.shaped_run_destroy(&icon)
	testing.expect_value(t, len(icon.glyphs), 1)
	testing.expect_value(t, icon.glyphs[0].face, text.Face_Index(3))
	testing.expect_value(t, icon.glyphs[0].id, 602)
	expect_near(t, icon.width_em, 1)
	expect_near(t, icon.ascent_em, 1)
	expect_near(t, icon.descent_em, 0)

	as_text := text.shape(&shaper, COMMAND_ICON, .Ui)
	defer text.shaped_run_destroy(&as_text)
	testing.expect_value(t, as_text.glyphs[0].face, text.Face_Index(0))
	testing.expect_value(t, as_text.glyphs[0].id, 0)
}

@(test)
breaks_are_the_line_break_opportunities_inside_the_string :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	Case :: struct {
		str:    string,
		breaks: []u32,
	}
	cases := []Case {
		{"hello world foo", {6, 12}},
		{"one-two", {4}},
		{"a\nb", {2}},
		{"日本語", {3, 6}},
		{"word", {}},
		{"", {}},
	}
	for c in cases {
		run := text.shape(&shaper, c.str, .Ui)
		expect_slice(t, run.breaks, c.breaks)
		text.shaped_run_destroy(&run)
	}
}

@(test)
a_newline_is_flagged_and_takes_no_room :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	run := text.shape(&shaper, "a b\nc", .Ui)
	defer text.shaped_run_destroy(&run)
	testing.expect_value(t, len(run.glyphs), 5)
	testing.expect_value(t, run.glyphs[0].flags, text.Glyph_Flags{})
	testing.expect_value(t, run.glyphs[1].flags, text.Glyph_Flags{.Whitespace})
	testing.expect_value(t, run.glyphs[3].flags, text.Glyph_Flags{.Whitespace, .Line_Break})
	testing.expect_value(t, run.glyphs[3].advance_em, 0)
	expect_near(t, run.glyphs[4].x_em, run.glyphs[3].x_em)
}

// A CR LF pair is one cluster that starts at the CR. Every break, a CR or an
// LF, is flagged, draws nothing, and takes no room: in Plex "a" advances
// 0.534 em and "b" 0.58 em, and "b" starts at 0.534 em whatever lies between.
@(test)
a_cr_lf_pair_is_one_cluster_that_takes_no_room :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	Case :: struct {
		str:      string,
		clusters: []u32,
	}
	cases := [?]Case {
		{"a\nb", {0, 1, 2}},
		{"a\rb", {0, 1, 2}},
		{"a\n\nb", {0, 1, 2, 3}},
		{"a\n\rb", {0, 1, 2, 3}},
		{"a\r\nb", {0, 1, 1, 3}},
		{"a\r\n\r\nb", {0, 1, 1, 3, 3, 5}},
	}
	for c in cases {
		run := text.shape(&shaper, c.str, .Ui)
		defer text.shaped_run_destroy(&run)
		testing.expectf(t, slice.equal(glyph_clusters(run), c.clusters), "%q has clusters %v, expected %v", c.str, glyph_clusters(run), c.clusters)
		last := len(run.glyphs) - 1
		for g in run.glyphs[1:last] {
			testing.expectf(t, g.flags == {.Whitespace, .Line_Break} && g.advance_em == 0 && abs(g.x_em - 0.534) < EPSILON, "%q has the break glyph %v", c.str, g)
		}
		expect_near(t, run.glyphs[last].x_em, 0.534)
		expect_near(t, run.width_em, 1.114)
	}

	// The icon font maps codepoints without kbts, by the same rule.
	testing.expect_value(t, text.font_set_add_face(&fs, .Icons, LUCIDE), text.Error.None)
	icons := text.shape(&shaper, COMMAND_ICON + "\r\n" + COMMAND_ICON, .Icons)
	defer text.shaped_run_destroy(&icons)
	expect_slice(t, glyph_clusters(icons), []u32{0, 3, 3, 5})
	expect_near(t, icons.width_em, 2)
}
