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
