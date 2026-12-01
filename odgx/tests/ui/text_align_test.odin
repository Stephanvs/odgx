package ui_test

import "core:testing"
import "odgx:draw"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// Every label below is in the Mono font at size 10, where each character,
// the ellipsis, and the embedded font's glyph for a letter it lacks (Hebrew
// here) advance 6 px. The label sits at (10, 10). Its first baseline is at
// round(10 + 10.25) = 20 and an underline's row is 21; a second line's
// baseline is round(10 + 13 + 10.25) = 33 and its underline's row is 34.

Align_App :: struct {
	text:  string,
	width: f32,
	align: ui.Text_Align,
	wrap:  bool,
}

align_build :: proc(cx: ^ui.Context, s: ^Align_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		ui.label(cx, s.text, {w = ui.px(s.width), font = .Mono, text_size = 10, text_color = WHITE, text_align = s.align, wrap = s.wrap, underline = true})
	}
}

// The last frame's Rect instances in `color`, as x0, y0, x1, y1 in target px,
// in paint order.
rects_colored :: proc(h: ^uitest.Harness, color: draw.Color) -> [][4]f32 {
	rects := make([dynamic][4]f32, context.temp_allocator)
	for inst in h.last.draw.instances {
		if inst.kind == .Rect && inst.color == color {append(&rects, inst.rect)}
	}
	return rects[:]
}

expect_rects :: proc(t: ^testing.T, got, want: [][4]f32, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "%d rects, want %d: %v", len(got), len(want), got, loc = loc) {return}
	for rect, i in got {testing.expect_value(t, rect, want[i], loc = loc)}
}

// The x of the last frame's first Glyph instance, in target px.
first_glyph_x :: proc(h: ^uitest.Harness) -> f32 {
	for inst in h.last.draw.instances {
		if inst.kind == .Glyph {return inst.rect[0]}
	}
	return -1
}

// "aa" is 12 px wide in a box of 40: Center moves it by half of the 28 px
// left over, End by all of it. The glyphs move with the underline, and the
// label's box does not move.
@(test)
start_center_and_end_place_a_line_across_its_box :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s := Align_App{text = "aa", width = 40}
	uitest.run(&h, &s, align_build)
	start_x := first_glyph_x(&h)
	expect_rects(t, rects_colored(&h, WHITE), {{10, 21, 22, 22}})

	Case :: struct {
		align:     ui.Text_Align,
		underline: [4]f32,
		moved:     f32,
	}
	for c in ([?]Case{{.Center, {24, 21, 36, 22}, 14}, {.End, {38, 21, 50, 22}, 28}}) {
		s.align = c.align
		uitest.run(&h, &s, align_build)
		expect_rects(t, rects_colored(&h, WHITE), {c.underline})
		testing.expect_value(t, first_glyph_x(&h) - start_x, c.moved)
		label, _ := uitest.find(&h, {role = .Label})
		testing.expect_value(t, label.rect, ui.Rect{{10, 10}, {50, 23}})
	}
}

// Two Hebrew letters read right to left: their clusters fall. Start puts the
// line at the box's right edge and End at its left.
@(test)
start_and_end_follow_the_reading_direction :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s := Align_App{text = "אב", width = 40}
	Case :: struct {
		align:     ui.Text_Align,
		underline: [4]f32,
	}
	for c in ([?]Case{{.Start, {38, 21, 50, 22}}, {.Center, {24, 21, 36, 22}}, {.End, {10, 21, 22, 22}}}) {
		s.align = c.align
		uitest.run(&h, &s, align_build)
		expect_rects(t, rects_colored(&h, WHITE), {c.underline})
	}
}

// "aaa aa" wraps at 24 px into "aaa " and "aa". Each line is centered by what
// it shows: the first is 18 px wide, as the space that hangs at its end is
// left out, and the second 12.
@(test)
wrapped_lines_are_placed_one_by_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 60}})
	defer uitest.destroy(&h)
	s := Align_App{text = "aaa aa", width = 24, align = .Center, wrap = true}
	uitest.run(&h, &s, align_build)
	label, _ := uitest.find(&h, {role = .Label})
	testing.expect_value(t, label.rect, ui.Rect{{10, 10}, {34, 36}})
	expect_rects(t, rects_colored(&h, WHITE), {{13, 21, 31, 22}, {16, 34, 28, 35}})
}

// "aaaa" truncated in 20 px keeps "aa" and its ellipsis, 18 px, and places
// those. So does a right-to-left line, whose start is at the right: there
// Start lines up its right edge with the box's.
@(test)
a_truncated_line_is_placed_by_what_it_keeps_and_its_ellipsis :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	Case :: struct {
		text:      string,
		align:     ui.Text_Align,
		underline: [4]f32,
	}
	cases := [?]Case {
		{"aaaa", .Start, {10, 21, 28, 22}},
		{"aaaa", .Center, {11, 21, 29, 22}},
		{"aaaa", .End, {12, 21, 30, 22}},
		{"אבגד", .Start, {12, 21, 30, 22}},
		{"אבגד", .End, {10, 21, 28, 22}},
	}
	for c in cases {
		s := Align_App{text = c.text, width = 20, align = c.align}
		uitest.run(&h, &s, align_build)
		expect_rects(t, rects_colored(&h, WHITE), {c.underline})
	}
}

// One word wider than its box: whatever the alignment, it starts at the box's
// start edge, the left for "aaaaaa" and the right for six Hebrew letters, and
// what passes the box's other edge is clipped.
@(test)
a_line_wider_than_its_box_keeps_its_start_edge :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	Case :: struct {
		text:      string,
		underline: [4]f32,
	}
	for c in ([?]Case{{"aaaaaa", {10, 21, 46, 22}}, {"אבגדהו", {-6, 21, 30, 22}}}) {
		s := Align_App{text = c.text, width = 20, align = .Center, wrap = true}
		uitest.run(&h, &s, align_build)
		expect_rects(t, rects_colored(&h, WHITE), {c.underline})
	}
}
