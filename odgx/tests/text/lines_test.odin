package text_test

import "core:testing"
import "trellis:text"

// In Plex at 10 px, "hello world foo" puts "hello" at 0 to 22.16, the first
// space to 24.52, "world" to 49.94, the second space to 52.3, and "foo" from
// 52.3 to 66.7.
HELLO_WORLD_FOO :: "hello world foo"

expect_lines :: proc(t: ^testing.T, actual: []text.Line, expected: []text.Line, loc := #caller_location) {
	testing.expectf(t, len(actual) == len(expected), "got %v, expected %v", actual, expected, loc = loc)
	if len(actual) != len(expected) {return}
	for line, i in actual {
		want := expected[i]
		same_range := line.first_glyph == want.first_glyph && line.end_glyph == want.end_glyph && line.start_byte == want.start_byte && line.end_byte == want.end_byte
		testing.expectf(t, same_range && abs(line.width - want.width) < 1e-3, "line %d: got %v, expected %v", i, line, want, loc = loc)
	}
}

@(test)
wrap_fills_each_line_with_whole_words :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, HELLO_WORLD_FOO, .Ui)
	defer text.shaped_run_destroy(&run)
	lines: [dynamic]text.Line
	defer delete(lines)

	text.wrap(&run, 10, 30, &lines)
	expect_lines(t, lines[:], {{0, 6, 0, 6, 22.16}, {6, 12, 6, 12, 25.42}, {12, 15, 12, 15, 14.4}})

	clear(&lines)
	text.wrap(&run, 10, 1000, &lines)
	expect_lines(t, lines[:], {{0, 15, 0, 15, 66.7}})
}

@(test)
whitespace_at_the_end_of_a_line_hangs :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, HELLO_WORLD_FOO, .Ui)
	defer text.shaped_run_destroy(&run)
	lines: [dynamic]text.Line
	defer delete(lines)

	// "hello world " is 52.3 px with its space but 49.94 without, so it fits 50.
	text.wrap(&run, 10, 50, &lines)
	expect_lines(t, lines[:], {{0, 12, 0, 12, 49.94}, {12, 15, 12, 15, 14.4}})
}

@(test)
a_word_wider_than_the_line_overflows_on_its_own_line :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, HELLO_WORLD_FOO, .Ui)
	defer text.shaped_run_destroy(&run)
	lines: [dynamic]text.Line
	defer delete(lines)

	text.wrap(&run, 10, 10, &lines)
	expect_lines(t, lines[:], {{0, 6, 0, 6, 22.16}, {6, 12, 6, 12, 25.42}, {12, 15, 12, 15, 14.4}})
}

@(test)
a_newline_always_ends_its_line :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "a\nb", .Ui)
	defer text.shaped_run_destroy(&run)
	lines: [dynamic]text.Line
	defer delete(lines)

	text.wrap(&run, 10, 1000, &lines)
	expect_lines(t, lines[:], {{0, 2, 0, 2, 5.34}, {2, 3, 2, 3, 5.8}})
}

// A CR directly followed by an LF is one hard line break, and a CR or an LF
// alone is one too. The next line starts after the whole pair. In Plex at
// 10 px "a" is 5.34 px wide and "b" 5.8 px.
@(test)
a_cr_lf_pair_is_one_line_break :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	lines: [dynamic]text.Line
	defer delete(lines)

	Case :: struct {
		str:   string,
		lines: []text.Line,
	}
	cases := [?]Case {
		{"a\nb", {{0, 2, 0, 2, 5.34}, {2, 3, 2, 3, 5.8}}},
		{"a\rb", {{0, 2, 0, 2, 5.34}, {2, 3, 2, 3, 5.8}}},
		{"a\r\nb", {{0, 3, 0, 3, 5.34}, {3, 4, 3, 4, 5.8}}},
		{"a\n", {{0, 2, 0, 2, 5.34}}},
		{"a\r\n", {{0, 3, 0, 3, 5.34}}},
		{"a\n\nb", {{0, 2, 0, 2, 5.34}, {2, 3, 2, 3, 0}, {3, 4, 3, 4, 5.8}}},
		{"a\r\n\r\nb", {{0, 3, 0, 3, 5.34}, {3, 5, 3, 5, 0}, {5, 6, 5, 6, 5.8}}},
		{"a\n\rb", {{0, 2, 0, 2, 5.34}, {2, 3, 2, 3, 0}, {3, 4, 3, 4, 5.8}}},
		{"a\r\r\nb", {{0, 2, 0, 2, 5.34}, {2, 4, 2, 4, 0}, {4, 5, 4, 5, 5.8}}},
		{"a\r\n\nb", {{0, 3, 0, 3, 5.34}, {3, 4, 3, 4, 0}, {4, 5, 4, 5, 5.8}}},
	}
	for c in cases {
		run := text.shape(&shaper, c.str, .Ui)
		defer text.shaped_run_destroy(&run)
		clear(&lines)
		text.wrap(&run, 10, 1000, &lines)
		same := len(lines) == len(c.lines)
		for line, i in lines {
			if !same {break}
			want := c.lines[i]
			same = line.first_glyph == want.first_glyph && line.end_glyph == want.end_glyph && line.start_byte == want.start_byte && line.end_byte == want.end_byte && abs(line.width - want.width) < 1e-3
		}
		testing.expectf(t, same, "%q wraps to %v, expected %v", c.str, lines[:], c.lines)
	}
}

// A hit at a CR LF break gives the byte before the CR, never the byte between
// the CR and its LF, and the caret there is where the caret before the CR is.
@(test)
no_caret_lands_between_a_cr_and_its_lf :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "a\r\nb", .Ui)
	defer text.shaped_run_destroy(&run)

	expected := [?]f32{0, 5.34, 5.34, 5.34, 11.14}
	for x, byte_offset in expected {
		testing.expectf(t, abs(text.caret_x(&run, 10, byte_offset) - x) < 1e-3, "caret before byte %d: got %v, expected %v", byte_offset, text.caret_x(&run, 10, byte_offset), x)
	}
	Case :: struct {
		x:          f32,
		byte_index: int,
	}
	cases := []Case{{-5, 0}, {2.6, 0}, {2.7, 1}, {5.34, 1}, {8.2, 1}, {8.3, 4}, {100, 4}}
	for c in cases {
		testing.expectf(t, text.hit_byte(&run, 10, c.x) == c.byte_index, "x %v: got %v, expected %v", c.x, text.hit_byte(&run, 10, c.x), c.byte_index)
	}
}

@(test)
wrap_appends_and_an_empty_string_is_one_empty_line :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	word := text.shape(&shaper, "foo", .Ui)
	defer text.shaped_run_destroy(&word)
	empty := text.shape(&shaper, "", .Ui)
	defer text.shaped_run_destroy(&empty)
	lines: [dynamic]text.Line
	defer delete(lines)

	text.wrap(&word, 10, 100, &lines)
	text.wrap(&empty, 10, 100, &lines)
	expect_lines(t, lines[:], {{0, 3, 0, 3, 14.4}, {0, 0, 0, 0, 0}})
}

@(test)
measure_is_the_advance_width_by_the_tallest_face :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "Hello world", .Ui)
	defer text.shaped_run_destroy(&run)

	size := text.measure(&run, 10)
	expect_near(t, size.x, 51.33)
	expect_near(t, size.y, 13)
}

@(test)
caret_positions_fall_on_clusters_and_split_a_ligature :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	// "o" at 0, "f" at 5.54, the "fi" ligature at 8.78, "c" at 14.45, "e" at
	// 19.42, and the end at 24.91.
	run := text.shape(&shaper, "office", .Ui)
	defer text.shaped_run_destroy(&run)

	expected := [?]f32{0, 5.54, 8.78, 11.615, 14.45, 19.42, 24.91}
	for x, byte_offset in expected {
		expect_near(t, text.caret_x(&run, 10, byte_offset), x)
	}
	expect_near(t, text.caret_x(&run, 10, -1), 0)
	expect_near(t, text.caret_x(&run, 10, 99), 24.91)
}

@(test)
hit_testing_returns_the_nearest_cluster_boundary :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "office", .Ui)
	defer text.shaped_run_destroy(&run)

	Case :: struct {
		x:          f32,
		byte_index: int,
	}
	// Inside the ligature the boundaries are 8.78 (byte 2) and 14.45 (byte 4):
	// there is no boundary at byte 3 to hit.
	cases := []Case{{-5, 0}, {0, 0}, {2.7, 0}, {2.8, 1}, {5, 1}, {11.6, 2}, {11.7, 4}, {24, 6}, {100, 6}}
	for c in cases {
		testing.expectf(t, text.hit_byte(&run, 10, c.x) == c.byte_index, "x %v: got %v, expected %v", c.x, text.hit_byte(&run, 10, c.x), c.byte_index)
	}
}

@(test)
a_trailing_combining_mark_keeps_the_width_of_its_base :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	lines: [dynamic]text.Line
	defer delete(lines)

	// x is 5.07 px at 10 px; the acute accent after it draws over it and takes
	// no room. "ab " is 11.14 px without its hanging space, 13.5 px with it.
	accented := text.shape(&shaper, "x́", .Ui)
	defer text.shaped_run_destroy(&accented)
	expect_near(t, text.measure(&accented, 10).x, 5.07)
	text.wrap(&accented, 10, 1000, &lines)
	expect_lines(t, lines[:], {{0, 2, 0, 3, 5.07}})

	clear(&lines)
	phrase := text.shape(&shaper, "ab x́", .Ui)
	defer text.shaped_run_destroy(&phrase)
	text.wrap(&phrase, 10, 17, &lines)
	expect_lines(t, lines[:], {{0, 3, 0, 3, 11.14}, {3, 5, 3, 6, 5.07}})
}

// What kb_text_shape returns for Hebrew in the Ui stack with the Windows
// fallbacks loaded, where segoeui.ttf is face 3: each paragraph is one right to
// left run, its glyphs in visual order, so their clusters fall. The newline
// leads its paragraph's run.
HEBREW_FACE :: text.Face_Index(3)

@(rodata)
alef_bet_gimel_glyphs := [?]text.Glyph {
	{id = 2922, face = HEBREW_FACE, cluster = 4, x_em = 0, advance_em = 0.438},
	{id = 2921, face = HEBREW_FACE, cluster = 2, x_em = 0.438, advance_em = 0.571},
	{id = 2920, face = HEBREW_FACE, cluster = 0, x_em = 1.009, advance_em = 0.637},
}

@(rodata)
two_hebrew_lines_glyphs := [?]text.Glyph {
	{id = 0, face = HEBREW_FACE, flags = {.Whitespace, .Line_Break}, cluster = 6, x_em = 0, advance_em = 0},
	{id = 2922, face = HEBREW_FACE, cluster = 4, x_em = 0, advance_em = 0.438},
	{id = 2921, face = HEBREW_FACE, cluster = 2, x_em = 0.438, advance_em = 0.571},
	{id = 2920, face = HEBREW_FACE, cluster = 0, x_em = 1.009, advance_em = 0.637},
	{id = 2925, face = HEBREW_FACE, cluster = 11, x_em = 1.646, advance_em = 0.268},
	{id = 2924, face = HEBREW_FACE, cluster = 9, x_em = 1.914, advance_em = 0.678},
	{id = 2923, face = HEBREW_FACE, cluster = 7, x_em = 2.567, advance_em = 0.457},
}

@(test)
a_newline_ends_its_line_in_right_to_left_text :: proc(t: ^testing.T) {
	// "אבג\nדהו": three letters of two bytes each, the newline, three more.
	run := text.Shaped_Run {
		glyphs   = two_hebrew_lines_glyphs[:],
		breaks   = {7},
		byte_len = 13,
		width_em = 3.049,
	}
	lines: [dynamic]text.Line
	defer delete(lines)
	text.wrap(&run, 10, 1000, &lines)
	expect_lines(t, lines[:], {{0, 4, 0, 7, 16.46}, {4, 7, 7, 13, 14.03}})
}

@(test)
carets_and_hits_follow_falling_clusters_right_to_left :: proc(t: ^testing.T) {
	// "אבג": alef is the rightmost glyph, from 10.09 to 16.46 px at 10 px, bet
	// from 4.38 to 10.09, and gimel from 0 to 4.38.
	run := text.Shaped_Run {
		glyphs   = alef_bet_gimel_glyphs[:],
		byte_len = 6,
		width_em = 1.646,
	}
	expected := [?]f32{16.46, 13.275, 10.09, 7.235, 4.38, 2.19, 0}
	for x, byte_offset in expected {
		testing.expectf(t, abs(text.caret_x(&run, 10, byte_offset) - x) < 1e-3, "caret before byte %d: got %v, expected %v", byte_offset, text.caret_x(&run, 10, byte_offset), x)
	}
	Case :: struct {
		x:          f32,
		byte_index: int,
	}
	cases := []Case{{-5, 6}, {1, 6}, {3, 4}, {7, 4}, {7.3, 2}, {10, 2}, {14, 0}, {30, 0}}
	for c in cases {
		testing.expectf(t, text.hit_byte(&run, 10, c.x) == c.byte_index, "x %v: got %v, expected %v", c.x, text.hit_byte(&run, 10, c.x), c.byte_index)
	}
}
