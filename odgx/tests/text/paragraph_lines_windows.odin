package text_test

import "core:log"
import "core:slice"
import "core:strings"
import "core:testing"
import "trellis:text"

// The Windows fallbacks, or false when this system lacks Segoe UI, which
// supplies the Hebrew letters.
load_with_segoe_ui :: proc(t: ^testing.T, fs: ^text.Font_Set) -> bool {
	testing.expect_value(t, text.font_set_load_default(fs), text.Error.None)
	for path in fs.missing {
		if strings.has_suffix(path, `\segoeui.ttf`) {
			log.infof("skipped: this system has no %s", path)
			return false
		}
	}
	return true
}

// Every hard line keeps its line around right to left text: an empty or blank
// paragraph is a line of its own, and a newline ends its line in either
// direction. Each case lists the byte range and glyph count of each line.
@(test)
a_blank_paragraph_beside_right_to_left_text_keeps_its_line :: proc(t: ^testing.T) {
	fs: text.Font_Set
	defer text.font_set_destroy(&fs)
	if !load_with_segoe_ui(t, &fs) {return}
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	Expected_Line :: struct {
		start_byte, end_byte, glyphs: int,
	}
	Case :: struct {
		str:   string,
		lines: []Expected_Line,
	}
	cases := [?]Case {
		{"אבג\n\nדהו", {{0, 7, 4}, {7, 8, 1}, {8, 14, 3}}},
		{"אבג\n   \nדהו", {{0, 7, 4}, {7, 11, 4}, {11, 17, 3}}},
		{"אבג\n\nabc", {{0, 7, 4}, {7, 8, 1}, {8, 11, 3}}},
		{"abc\n\nאבג", {{0, 4, 4}, {4, 5, 1}, {5, 11, 3}}},
		{"אבג\n", {{0, 7, 4}}},
		{"\n\n\n", {{0, 1, 1}, {1, 2, 1}, {2, 3, 1}}},
		{"אבג\r\n\r\nדהו", {{0, 8, 5}, {8, 10, 2}, {10, 16, 3}}},
		{"אבג\r\nדהו", {{0, 8, 5}, {8, 14, 3}}},
		{"\r\n\r\n", {{0, 2, 2}, {2, 4, 2}}},
	}
	lines: [dynamic]text.Line
	defer delete(lines)
	for c in cases {
		run := text.shape(&shaper, c.str, .Ui)
		defer text.shaped_run_destroy(&run)
		clear(&lines)
		text.wrap(&run, 10, 1000, &lines)
		got := make([]Expected_Line, len(lines), context.temp_allocator)
		for line, i in lines {got[i] = {line.start_byte, line.end_byte, line.end_glyph - line.first_glyph}}
		testing.expectf(t, slice.equal(got, c.lines), "%q wraps to %v, expected %v; clusters %v", c.str, got, c.lines, glyph_clusters(run))
	}
}

// Blank paragraphs leave left to right text as it was: glyphs in source
// order, each glyph's pen the sum of the advances before it.
@(test)
blank_paragraphs_leave_left_to_right_text_in_source_order :: proc(t: ^testing.T) {
	fs: text.Font_Set
	defer text.font_set_destroy(&fs)
	if !load_with_segoe_ui(t, &fs) {return}
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	run := text.shape(&shaper, "ab\n\n c\n", .Ui)
	defer text.shaped_run_destroy(&run)
	expect_slice(t, glyph_clusters(run), []u32{0, 1, 2, 3, 4, 5, 6})
	expect_slice(t, glyph_ids(run), []u32{4, 6, 0, 0, 3, 7, 0})
	pen: f32
	for g in run.glyphs {
		expect_near(t, g.x_em, pen)
		pen += g.advance_em
	}
}
