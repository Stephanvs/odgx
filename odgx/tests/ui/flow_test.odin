package ui_test

import "core:fmt"
import "core:image"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// The row is 200 px wide like the column around it, so its lines break at an
// inner width of 192. A and B make 140, and C with its margins would make 208:
// C starts the second line. C and D make 108, and F would make 238: F starts
// the third. D grows into the 84 px its line has left, as far as its maximum
// of 100. The lines are 30, 24, and 10 px tall and 6 px apart, inside 4 px of
// padding, which makes the row 84 px tall. A is centered in its line. E is
// pinned, so it is in no line.
@(test)
a_wrapping_row_breaks_grows_and_aligns_per_line :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(200)}) {
			if ui.div(cx, {dir = .Row_Wrap, gap = 10, line_gap = 6, pad = ui.pad_all(4), h = ui.fit(max = 200)}) {
				if ui.div(cx, {w = ui.px(60), h = ui.px(20), align_self = .Center}) {}
				if ui.div(cx, {w = ui.px(70), h = ui.px(30)}) {}
				if ui.div(cx, {w = ui.px(50), h = ui.px(16), margin = {2, 4, 2, 4}}) {}
				if ui.div(cx, {w = ui.grow(min = 40, max = 100), h = ui.px(24)}) {}
				if ui.div(cx, {w = ui.px(8), h = ui.px(8), float = ui.Float_Pin{top = 0, right = 0}}) {}
				if ui.div(cx, {w = ui.px(120), h = ui.px(10)}) {}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 200, 84}, // the column
			{0, 0, 200, 84}, // the row
			{4, 9, 60, 20}, // A
			{74, 4, 70, 30}, // B
			{8, 42, 50, 16}, // C
			{72, 40, 100, 24}, // D
			{192, 0, 8, 8}, // E
			{4, 70, 120, 10}, // F
		},
	)
}

// A pinned box is in no line, whether it is built before the first line or
// after the last. The first two boxes of 50 px fill a line of the row's 100
// px, though a pinned box of 30 px is built before them, and the third is the
// second line. The lines are 10 px tall and 5 px apart, and the row is as tall
// as the two of them: the pinned box of 30 px that is built last adds nothing
// to the last line, and no empty line stands before the first.
@(test)
a_floating_child_is_in_no_line_wherever_it_is_built :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap, line_gap = 5}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(8), float = ui.Float_Pin{top = 0, right = 0}}) {}
			for i in 0 ..< 3 {
				if ui.div(cx, {w = ui.px(50), h = ui.px(10)}, id = i) {}
			}
			if ui.div(cx, {w = ui.px(8), h = ui.px(30), float = ui.Float_Pin{bottom = 0, left = 0}}) {}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{{0, 0, 100, 25}, {70, 0, 30, 8}, {0, 0, 50, 10}, {50, 0, 50, 10}, {0, 15, 50, 10}, {0, -5, 8, 30}},
	)
}

// Three boxes of 10 px leave 70 px of a 100 px row. Space_Around gives each
// box 23.33 px, half of it on either side. Space_Evenly makes four shares of
// 17.5 px. The wrapping row puts three boxes of 30 px on its first line, which
// leaves 10 px, and one on its second, which leaves 70: each line spreads its
// own.
@(test)
space_around_and_space_evenly_in_one_line_and_per_line :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		for justify, row in ([2]ui.Justify{.Space_Around, .Space_Evenly}) {
			if ui.div(cx, {w = ui.px(100), h = ui.px(10), justify = justify}, id = row) {
				for i in 0 ..< 3 {
					if ui.div(cx, {w = ui.px(10), h = ui.px(10)}, id = i) {}
				}
			}
		}
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap, justify = .Space_Evenly}) {
			for i in 0 ..< 4 {
				if ui.div(cx, {w = ui.px(30), h = ui.px(10)}, id = i) {}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 10},
			{11.67, 0, 10, 10},
			{45, 0, 10, 10},
			{78.33, 0, 10, 10},
			{0, 10, 100, 10},
			{17.5, 10, 10, 10},
			{45, 10, 10, 10},
			{72.5, 10, 10, 10},
			{0, 20, 100, 20},
			{2.5, 20, 30, 10},
			{35, 20, 30, 10},
			{67.5, 20, 30, 10},
			{35, 30, 30, 10},
		},
	)
}

// Each box is at least 40 px wide, so two fit a line of 100 px and split its
// last 20, and the third has a line to itself and all of it.
@(test)
grow_fills_each_line_on_its_own :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap}) {
			for i in 0 ..< 3 {
				if ui.div(cx, {w = ui.grow(min = 40), h = ui.px(10)}, id = i) {}
			}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 100, 20}, {0, 0, 50, 10}, {50, 0, 50, 10}, {0, 10, 100, 10}})
}

// The row places its children at the top. The second goes to the bottom, the
// third has no height of its own and is stretched to the row's 40 px, and the
// fourth is centered.
@(test)
align_self_overrides_the_parents_align :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), h = ui.px(40)}) {
			if ui.div(cx, {w = ui.px(10), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.px(10), h = ui.px(10), align_self = .End}) {}
			if ui.div(cx, {w = ui.px(10), align_self = .Stretch}) {}
			if ui.div(cx, {w = ui.px(10), h = ui.px(10), align_self = .Center}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 100, 40}, {0, 0, 10, 10}, {10, 30, 10, 10}, {20, 0, 10, 40}, {30, 15, 10, 10}})
}

// A parent that centers or stretches its children still lets one of them ask
// for the start: nil is "the parent's", and Start is a value of its own.
@(test)
align_self_can_ask_for_the_start_under_a_parent_that_centers :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.h_flex(cx, {w = ui.px(100), h = ui.px(40)}) {
			if ui.div(cx, {w = ui.px(10), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.px(10), h = ui.px(10), align_self = .Start}) {}
		}
		if ui.v_flex(cx, {w = ui.px(100), align = .Stretch}) {
			if ui.div(cx, {h = ui.px(10)}) {}
			if ui.div(cx, {h = ui.px(10), align_self = .Start}) {
				if ui.div(cx, {w = ui.px(30), h = ui.px(10)}) {}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 40},
			{0, 15, 10, 10}, // centered by the row
			{10, 0, 10, 10}, // at the top by its own choice
			{0, 40, 100, 20},
			{0, 40, 100, 10}, // stretched by the column
			{0, 50, 30, 10}, // as wide as its content
			{0, 50, 30, 10},
		},
	)
}

// The window is 400 by 500, and its root is a column. A fixed width of 160 at
// 16 to 9 is 90 px tall. Beside a fixed height of 45 a width that fits is 90
// px at 2 to 1. A width that grew to its column's 120 px is 120 px tall at 1
// to 1. A height that follows is not stretched: 100 px at 2 to 1 stay 50 px
// tall in a row of 100 px that stretches its children.
@(test)
aspect_lets_one_axis_follow_the_other :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(400), h = ui.px(200)}) {
			if ui.div(cx, {w = ui.px(160), aspect = 16.0 / 9}) {}
			if ui.div(cx, {h = ui.px(45), aspect = 2}) {}
		}
		if ui.v_flex(cx, {w = ui.px(120)}) {
			if ui.div(cx, {w = ui.grow(), aspect = 1}) {}
		}
		if ui.div(cx, {w = ui.px(200), h = ui.px(100), align = .Stretch}) {
			if ui.div(cx, {w = ui.px(100), aspect = 2}) {}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 500}})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, build)
	expect_boxes(
		t,
		rects_of(&h, .Group),
		{
			{0, 0, 400, 200},
			{0, 0, 160, 90}, // the height follows a fixed width
			{160, 0, 90, 45}, // a width that fits follows a fixed height
			{0, 200, 120, 120},
			{0, 200, 120, 120}, // the height follows a width that grew
			{0, 320, 200, 100},
			{0, 320, 100, 50}, // not stretched to the row's 100 px
		},
	)
}

Wrap_View_App :: struct {
	scroll: ui.Scroll_State,
	axes:   ui.Axes,
	style:  ui.Style,
	width:  f32, // of each of the six boxes
}

// A view over six boxes 40 px tall. The view holds no tab stop, so it is one,
// and has a name as every tab stop does.
wrap_view_build :: proc(cx: ^ui.Context, s: ^Wrap_View_App) {
	if ui.scroll_view(cx, &s.scroll, s.axes, s.style) {
		ui.set_accessible_name(cx, "Cards")
		for i in 0 ..< 6 {
			if ui.div(cx, {w = ui.px(s.width), h = ui.px(40)}, id = i) {}
		}
	}
}

// Two boxes of 50 px fill a line of the view's 100 px, so six make three lines
// of 40 px: 120 px in a view of 50. The last box is the second of the third
// line, which starts 80 px down.
@(test)
a_wrapping_scroll_view_scrolls_its_lines :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Wrap_View_App{axes = {.Y}, style = {w = ui.px(100), h = ui.px(50), dir = .Row_Wrap}, width = 50}
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 70})
	expect_boxes(t, rects_of(&h, .Group)[5:], {{50, 80, 50, 40}})

	uitest.scroll(&h, {50, 25}, {0, 1000})
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 70})
	expect_boxes(t, rects_of(&h, .Group)[5:], {{50, 10, 50, 40}})
}

// The view is 100 by 100 with 5 px of padding, so its lines break at 90 px:
// two boxes of 45 px each. Three lines of 40 px, 10 px apart, and the padding
// above and below them are 150 px.
@(test)
a_wrapping_view_scrolls_its_line_gaps_and_its_padding :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Wrap_View_App {
		axes  = {.Y},
		style = {w = ui.px(100), h = ui.px(100), dir = .Row_Wrap, line_gap = 10, pad = ui.pad_all(5)},
		width = 45,
	}
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 50})

	ui.scroll_to_end(&s.scroll)
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 50})
	expect_boxes(t, rects_of(&h, .Group), {{5, -45, 45, 40}, {50, -45, 45, 40}, {5, 5, 45, 40}, {50, 5, 45, 40}, {5, 55, 45, 40}, {50, 55, 45, 40}})
}

Sideways_Wrap_App :: struct {
	scroll: ui.Scroll_State,
}

// A view that scrolls sideways does not shrink its children across, so the
// wrapping row inside it keeps the width of one line that holds all five
// boxes: 250 px. That is what scrolling sideways means.
@(test)
a_wrapping_row_in_a_sideways_view_does_not_wrap :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, s: ^Sideways_Wrap_App) {
		if ui.scroll_view(cx, &s.scroll, {.X}, {w = ui.px(100), h = ui.px(40)}) {
			ui.set_accessible_name(cx, "Cards")
			if ui.div(cx, {dir = .Row_Wrap}) {
				for i in 0 ..< 5 {
					if ui.div(cx, {w = ui.px(50), h = ui.px(40)}, id = i) {}
				}
			}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Sideways_Wrap_App
	uitest.run(&h, &s, build)
	expect_boxes(
		t,
		rects_of(&h, .Group),
		{{0, 0, 250, 40}, {0, 0, 50, 40}, {50, 0, 50, 40}, {100, 0, 50, 40}, {150, 0, 50, 40}, {200, 0, 50, 40}},
	)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{150, 0})
}

// A Percent child measures nothing bottom-up. Its 75 px are known when the
// row's width is, and two of them do not fit 100 px.
@(test)
percent_widths_are_taken_before_the_lines_are_broken :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap}) {
			for i in 0 ..< 2 {
				if ui.div(cx, {w = ui.pct(0.75), h = ui.px(10)}, id = i) {}
			}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 100, 20}, {0, 0, 75, 10}, {0, 10, 75, 10}})
}

// Three thirds of 100 px add up to a hair more than 100 in 32-bit floats, and
// are one line all the same.
@(test)
three_children_of_a_third_each_share_one_line :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap}) {
			for i in 0 ..< 3 {
				if ui.div(cx, {w = ui.pct(1.0 / 3), h = ui.px(10)}, id = i) {}
			}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 100, 10}, {0, 0, 33.33, 10}, {33.33, 0, 33.33, 10}, {66.67, 0, 33.33, 10}})
}

// Two boxes of at least 40 px and the 10 px between them leave 10 px of a
// line. The first may take 2 of its 5 and stops at 42, and the second takes
// the 3 it leaves: 48. The boxes of the second line take 5 each. The first
// line is as tall as its taller box, 20 px, and the second starts 5 px under
// it.
@(test)
a_child_at_its_maximum_hands_its_share_to_the_others_of_its_line :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap, gap = 10, line_gap = 5}) {
			if ui.div(cx, {w = ui.grow(min = 40, max = 42), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.grow(min = 40), h = ui.px(20)}) {}
			if ui.div(cx, {w = ui.grow(min = 40), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.grow(min = 40), h = ui.px(10)}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 100, 35}, {0, 0, 42, 10}, {52, 0, 48, 20}, {0, 25, 45, 10}, {55, 25, 45, 10}})
}

// The label is 30 px wide, so its text wraps into two lines of 13 px, and the
// line of the row it is in is 26 px tall. The box of 60 px does not fit beside
// the label and the box of 20 px, and starts the second line, 4 px under the
// first.
@(test)
a_wrapped_label_makes_its_line_as_tall_as_its_text :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(60), dir = .Row_Wrap, line_gap = 4}) {
			ui.label(cx, "aaaa bbbb", {font = .Mono, text_size = 10, wrap = true, w = ui.px(30)})
			if ui.div(cx, {w = ui.px(20), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.px(60), h = ui.px(5)}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Label), {{0, 0, 30, 26}})
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 60, 35}, {30, 0, 20, 10}, {0, 30, 60, 5}})
}

// Three boxes of 30 px with 10 px between them are 110 px: the third starts a
// line. Two boxes of 45 px with 5 px of margin on either side are 110 px too.
// Two boxes of 45 px and one gap of 10 are exactly the row's 100 px, and stay
// on one line. A line is as tall as its tallest child with its margins: 4 +
// 10 + 6 px, and the next line starts 3 px under that.
@(test)
a_line_counts_the_gaps_and_the_margins_of_its_children :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap, gap = 10}) {
			for i in 0 ..< 3 {
				if ui.div(cx, {w = ui.px(30), h = ui.px(10)}, id = i) {}
			}
		}
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap}) {
			for i in 0 ..< 2 {
				if ui.div(cx, {w = ui.px(45), h = ui.px(10), margin = {0, 5, 0, 5}}, id = i) {}
			}
		}
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap, gap = 10}) {
			for i in 0 ..< 2 {
				if ui.div(cx, {w = ui.px(45), h = ui.px(10)}, id = i) {}
			}
		}
		if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap, line_gap = 3}) {
			if ui.div(cx, {w = ui.px(60), h = ui.px(10), margin = {4, 0, 6, 0}}) {}
			if ui.div(cx, {w = ui.px(60), h = ui.px(5)}) {}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 20},
			{0, 0, 30, 10},
			{40, 0, 30, 10},
			{0, 10, 30, 10},
			{0, 20, 100, 20},
			{5, 20, 45, 10},
			{5, 30, 45, 10},
			{0, 40, 100, 10},
			{0, 40, 45, 10},
			{55, 40, 45, 10},
			{0, 50, 100, 28},
			{0, 54, 60, 10},
			{0, 73, 60, 5},
		},
	)
}

// The second box holds 150 px and may shrink to 80. It does not fit beside
// the first, and alone on a line it is still wider than the row, so it shrinks
// to the row's 100 px. What it holds stays 150 px wide. The box after it
// starts a line of its own: lines are broken before anything shrinks. In the
// second row the box may shrink to 120 px only, and passes the row by 20.
@(test)
a_child_wider_than_the_row_sits_alone_and_shrinks_toward_its_minimum :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		for least, row in ([2]f32{80, 120}) {
			if ui.div(cx, {w = ui.px(100), dir = .Row_Wrap}, id = row) {
				if ui.div(cx, {w = ui.px(30), h = ui.px(10)}) {}
				if ui.div(cx, {w = ui.fit(min = least)}) {
					if ui.div(cx, {w = ui.px(150), h = ui.px(10)}) {}
				}
				if ui.div(cx, {w = ui.px(30), h = ui.px(10)}) {}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 30},
			{0, 0, 30, 10},
			{0, 10, 100, 10},
			{0, 10, 150, 10},
			{0, 20, 30, 10},
			{0, 30, 100, 30},
			{0, 30, 30, 10},
			{0, 40, 120, 10},
			{0, 40, 150, 10},
			{0, 50, 30, 10},
		},
	)
}

// The row is 100 px tall and stretches its children. Its lines are 20, 30,
// and 25 px tall, 10 px apart. In the first a box with no height of its own
// is stretched to the line's 20 px, and in the second a box that grows fills
// the line's 30. Neither takes the row's 100. In the third a box of a quarter
// takes it of the row's height, 25 px, which makes its line that tall. The
// last box asks for the line's bottom, so the row does not stretch it: it
// stays as tall as the 5 px it holds.
@(test)
stretch_and_grow_fill_the_line_and_percent_takes_a_share_of_the_row :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), h = ui.px(100), dir = .Row_Wrap, align = .Stretch, line_gap = 10}) {
			if ui.div(cx, {w = ui.px(50), h = ui.px(20)}) {}
			if ui.div(cx, {w = ui.px(50)}) {}
			if ui.div(cx, {w = ui.px(50), h = ui.px(30)}) {}
			if ui.div(cx, {w = ui.px(50), h = ui.grow()}) {}
			if ui.div(cx, {w = ui.px(60), h = ui.pct(0.25)}) {}
			if ui.div(cx, {w = ui.px(40), align_self = .End}) {
				if ui.div(cx, {w = ui.px(10), h = ui.px(5)}) {}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 100},
			{0, 0, 50, 20},
			{50, 0, 50, 20},
			{0, 30, 50, 30},
			{50, 30, 50, 30},
			{0, 70, 60, 25},
			{60, 90, 40, 5},
			{60, 90, 10, 5},
		},
	)
}

// An h_flex that is asked to wrap wraps, and centers each child in its line.
// The spacer has no width of its own: the first line holds 30 + 0 + 30 px, and
// the spacer takes the 40 px that are left, which puts the second box at the
// line's end. The second line is 30 px tall, and its box of 10 px is centered
// in it.
@(test)
an_h_flex_keeps_a_wrap_and_a_spacer_takes_what_its_line_has_left :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.h_flex(cx, {w = ui.px(100), dir = .Row_Wrap}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(20)}) {}
			ui.spacer(cx)
			if ui.div(cx, {w = ui.px(30), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.px(60), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.px(20), h = ui.px(30)}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 100, 50}, {0, 0, 30, 20}, {70, 5, 30, 10}, {0, 30, 60, 10}, {60, 20, 20, 30}})
}

// A wrapping row is as wide as one line that holds every child, so under a
// parent that fits its content it never breaks: five boxes of 50 px make it
// 250 px wide. Under a parent of 120 px it is shrunk to that, and breaks into
// lines of two.
@(test)
a_wrapping_row_breaks_only_where_something_limits_its_width :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		for width, row in ([2]ui.Size{ui.fit(), ui.px(120)}) {
			if ui.div(cx, {w = width}, id = row) {
				if ui.div(cx, {dir = .Row_Wrap}) {
					for i in 0 ..< 5 {
						if ui.div(cx, {w = ui.px(50), h = ui.px(10)}, id = i) {}
					}
				}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 250, 10},
			{0, 0, 250, 10},
			{0, 0, 50, 10},
			{50, 0, 50, 10},
			{100, 0, 50, 10},
			{150, 0, 50, 10},
			{200, 0, 50, 10},
			{0, 10, 120, 30},
			{0, 10, 120, 30},
			{0, 10, 50, 10},
			{50, 10, 50, 10},
			{0, 20, 50, 10},
			{50, 20, 50, 10},
			{0, 30, 50, 10},
		},
	)
}

// Three boxes of 20 px and two gaps of 10 are 80 px of the row's 120. The 40
// px that are left make four shares of 10, and each adds to a gap.
@(test)
the_gap_is_taken_before_the_free_space_is_spread :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(120), h = ui.px(20), justify = .Space_Evenly, gap = 10}) {
			for i in 0 ..< 3 {
				if ui.div(cx, {w = ui.px(20), h = ui.px(10)}, id = i) {}
			}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 120, 20}, {10, 0, 20, 10}, {50, 0, 20, 10}, {90, 0, 20, 10}})
}

// Three boxes of 20 px are 10 px more than the row holds. There is nothing to
// spread, so each mode starts them where Start does and lets the last one
// pass the row's end.
@(test)
with_no_free_space_the_space_modes_place_like_start :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		for justify, row in ([4]ui.Justify{.Start, .Space_Between, .Space_Around, .Space_Evenly}) {
			if ui.div(cx, {w = ui.px(50), justify = justify}, id = row) {
				for i in 0 ..< 3 {
					if ui.div(cx, {w = ui.px(20), h = ui.px(10)}, id = i) {}
				}
			}
		}
	}
	rows := layout_of(build, .Group)
	if !testing.expect_value(t, len(rows), 16) {return}
	for row in 0 ..< 4 {
		y := f32(10 * row)
		expect_boxes(t, rows[4 * row:][:4], {{0, y, 50, 10}, {0, y, 20, 10}, {20, y, 20, 10}, {40, y, 20, 10}})
	}
}

// A column spreads down as a row spreads across: three boxes of 10 px leave
// 70 px of 100, in shares of 23.33 and of 17.5.
@(test)
space_around_and_space_evenly_spread_a_column_too :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx) {
			for justify, column in ([2]ui.Justify{.Space_Around, .Space_Evenly}) {
				if ui.v_flex(cx, {w = ui.px(10), h = ui.px(100), justify = justify}, id = column) {
					for i in 0 ..< 3 {
						if ui.div(cx, {w = ui.px(10), h = ui.px(10)}, id = i) {}
					}
				}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 20, 100},
			{0, 0, 10, 100},
			{0, 11.67, 10, 10},
			{0, 45, 10, 10},
			{0, 78.33, 10, 10},
			{10, 0, 10, 100},
			{10, 17.5, 10, 10},
			{10, 45, 10, 10},
			{10, 72.5, 10, 10},
		},
	)
}

// Both sizes of the first box are fixed, and those of the second are half its
// parent's 100 px and fixed. Neither leaves an axis for the ratio to decide.
@(test)
aspect_does_nothing_when_both_sizes_are_decided :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(100)}) {
			if ui.div(cx, {w = ui.px(50), h = ui.px(50), aspect = 2}) {}
			if ui.div(cx, {w = ui.pct(0.5), h = ui.px(50), aspect = 2}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 100, 100}, {0, 0, 50, 50}, {0, 50, 50, 50}})
}

// 120 px at 2 to 1 would be 60 px tall, and the height may be 20 at most. 100
// px at 2 to 1 would be 50 px tall, and the height is 80 at least.
@(test)
aspect_gives_way_to_the_limits_of_the_axis_that_follows :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx) {
			if ui.div(cx, {w = ui.px(120), h = ui.fit(max = 20), aspect = 2}) {}
			if ui.div(cx, {w = ui.px(100), h = ui.fit(min = 80), aspect = 2}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 120, 100}, {0, 0, 120, 20}, {0, 20, 100, 80}})
}

// A box that fits on both axes takes its width from what it holds, 60 px, and
// is 30 px tall at 2 to 1, though what it holds is 10 px tall. With nothing in
// it, it stays empty. What a box holds never changes the axis that follows: 40
// px at 2 to 1 stay 20 px tall around a box of 50 px, which passes its bottom
// edge.
@(test)
what_a_box_holds_gives_its_width_and_not_the_axis_that_follows :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx) {
			if ui.div(cx, {aspect = 2}) {
				if ui.div(cx, {w = ui.px(60), h = ui.px(10)}) {}
			}
			if ui.div(cx, {aspect = 2}) {}
			if ui.div(cx, {w = ui.px(40), aspect = 2}) {
				if ui.div(cx, {w = ui.px(10), h = ui.px(50)}) {}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{{0, 0, 60, 50}, {0, 0, 60, 30}, {0, 0, 60, 10}, {0, 30, 0, 0}, {0, 30, 40, 20}, {0, 30, 10, 50}},
	)
}

// The row is 200 by 100 and stretches its children. The second box grows to
// the 100 px that the first leaves across, and at 2 to 1 it is 50 px tall,
// though its height says grow as well.
@(test)
an_axis_that_follows_is_neither_grown_nor_stretched_across_the_flow :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(200), h = ui.px(100), align = .Stretch}) {
			if ui.div(cx, {w = ui.px(100), aspect = 2}) {}
			if ui.div(cx, {w = ui.grow(), h = ui.grow(), aspect = 2}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 200, 100}, {0, 0, 100, 50}, {100, 0, 100, 50}})
}

// Along the flow an axis that follows takes no part either. In the row, the
// first box is 90 px wide by its ratio and stays so, and the box beside it
// gives up the 50 px that the row is short of. In the first column a height
// that says grow stays the 50 px its ratio gives, and a height that says half
// the column stays 25. In the second column the heights are 30 px more than
// the column, and the box that follows its width does not shrink.
@(test)
an_axis_that_follows_neither_grows_nor_shrinks_along_the_flow :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100)}) {
			if ui.div(cx, {h = ui.px(45), aspect = 2}) {}
			if ui.div(cx, {w = ui.fit(min = 5)}) {
				if ui.div(cx, {w = ui.px(60), h = ui.px(10)}) {}
			}
		}
		if ui.v_flex(cx, {w = ui.px(100), h = ui.px(120)}) {
			if ui.div(cx, {w = ui.px(100), h = ui.grow(), aspect = 2}) {}
			if ui.div(cx, {w = ui.px(100), h = ui.pct(0.5), aspect = 4}) {}
		}
		if ui.v_flex(cx, {w = ui.px(100), h = ui.px(60)}) {
			if ui.div(cx, {w = ui.px(100), aspect = 2}) {}
			if ui.div(cx, {w = ui.px(100), h = ui.px(40)}) {}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 45},
			{0, 0, 90, 45},
			{90, 0, 10, 10},
			{90, 0, 60, 10},
			{0, 45, 100, 120},
			{0, 45, 100, 50},
			{0, 95, 100, 25},
			{0, 165, 100, 60},
			{0, 165, 100, 50},
			{0, 215, 100, 40},
		},
	)
}

// Each box is pinned in a parent of 200 by 100. The first grows to the
// parent's width, and at 4 to 1 it is 50 px tall, though its height says grow.
// The second spans the 180 px between its left and right insets, and its
// height follows that and does not span the parent from top to bottom. The
// third is 40 px wide and 20 tall, in the bottom right corner.
@(test)
a_floating_box_keeps_its_ratio :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(200), h = ui.px(100)}) {
			if ui.div(cx, {w = ui.grow(), h = ui.grow(), aspect = 4, float = ui.Float_Pin{top = 0, left = 0}}) {}
			if ui.div(cx, {aspect = 2, float = ui.Float_Pin{top = 0, right = 10, bottom = 0, left = 10}}) {}
			if ui.div(cx, {w = ui.px(40), aspect = 2, float = ui.Float_Pin{right = 0, bottom = 0}}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 200, 100}, {0, 0, 200, 50}, {10, 0, 180, 90}, {160, 80, 40, 20}})
}

Backdrop_App :: struct {
	dialog: ui.Popup,
}

// An open dialog of 100 by 40 on a backdrop whose style names a ratio.
backdrop_build :: proc(cx: ^ui.Context, s: ^Backdrop_App) {
	if ui.modal(cx, &s.dialog, ui.Float_Window_Top_Center{}, {aspect = 2}, {w = ui.px(100), h = ui.px(40)}) {
		ui.set_accessible_name(cx, "Dialog")
	}
}

// A modal's backdrop fills the window, and no ratio makes it less: at 2 to 1
// a width of 400 px would be 200 px tall, and the window is 300. The boxes of
// the dialog's layer are its root and the backdrop.
@(test)
a_modals_backdrop_fills_the_window_whatever_its_ratio :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Backdrop_App{dialog = ui.Popup_Open{}}
	uitest.run(&h, &s, backdrop_build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 400, 300}, {0, 0, 400, 300}})
	expect_boxes(t, rects_of(&h, .Dialog), {{150, 52, 100, 40}})
}

// A strip of 200 px over five tabs of 100 px, whose style asks for a wrap.
wrapping_strip_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	if ui.tab_bar(cx, {w = ui.px(200), h = ui.px(30), dir = .Row_Wrap}) {
		for i in 0 ..< 5 {
			tab: ui.Signal
			if ui.tab(cx, fmt.tprintf("Tab %d", i), i == 0, &tab, {w = ui.px(100), h = ui.grow()}, id = i) {}
		}
	}
}

// A tab bar is one line that scrolls, so it gives the row it gives without
// the wrap: the five tabs stand in one line, and a sideways scroll moves it.
@(test)
a_tab_bar_that_is_asked_to_wrap_is_a_row :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, wrapping_strip_build)
	expect_boxes(t, rects_of(&h, .Tab), {{0, 0, 100, 30}, {100, 0, 100, 30}, {200, 0, 100, 30}, {300, 0, 100, 30}, {400, 0, 100, 30}})

	uitest.scroll(&h, {100, 15}, {50, 0})
	uitest.run(&h, &nothing, wrapping_strip_build)
	expect_boxes(t, rects_of(&h, .Tab)[:1], {{-50, 0, 100, 30}})
}

Wrapping_List_App :: struct {
	list: ui.List_State,
}

// A list of 200 by 100 over rows of 20 px, each 80 px wide: two of them would
// fit side by side.
wrapping_list_build :: proc(cx: ^ui.Context, s: ^Wrapping_List_App) {
	if ui.uniform_list(cx, &s.list, 100, row_height = 20, style = {w = ui.px(200), h = ui.px(100), dir = .Row_Wrap}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, style = {w = ui.px(80)}, id = row) {ui.label(cx, "Row")}
		}
	}
}

// A list is a column of its rows whatever direction its style names.
@(test)
a_list_that_is_asked_to_wrap_is_a_column :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Wrapping_List_App
	uitest.run(&h, &s, wrapping_list_build)
	expect_boxes(t, rects_of(&h, .List_Item), {{0, 0, 80, 20}, {0, 20, 80, 20}, {0, 40, 80, 20}, {0, 60, 80, 20}, {0, 80, 80, 20}})
}

// What a debug build stops with when a view that wraps is asked to scroll
// sideways as well.
WRAPPING_VIEW_MESSAGE :: "ui.scroll_view: a view that wraps its children scrolls up and down only; take .X out of its axes"

// A view that wraps its children cannot scroll along their lines, so asking it
// to is a programmer error: a debug build stops at the call. A release build
// scrolls the view up and down only. Its six boxes of 50 px still break into
// three lines at the view's 100 px, a sideways scroll moves nothing, and an
// offset written sideways goes back to zero.
@(test)
a_wrapping_view_that_is_asked_to_scroll_sideways_scrolls_up_and_down_only :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Wrap_View_App{axes = {.X, .Y}, style = {w = ui.px(100), h = ui.px(50), dir = .Row_Wrap}, width = 50}
	when ODIN_DEBUG {testing.expect_assert(t, WRAPPING_VIEW_MESSAGE)}
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 70})
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 50, 40}, {50, 0, 50, 40}, {0, 40, 50, 40}, {50, 40, 50, 40}, {0, 80, 50, 40}, {50, 80, 50, 40}})

	uitest.scroll(&h, {50, 25}, {30, 0})
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 0})

	s.scroll.offset = {40, 30}
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 30})
	expect_boxes(t, rects_of(&h, .Group)[:1], {{0, -30, 50, 40}})

	// A view that is told to scroll sideways only scrolls up and down as well.
	s.axes = {.X}
	s.scroll.offset = {}
	uitest.advance(&h, 600)
	uitest.scroll(&h, {50, 25}, {0, 20})
	uitest.run(&h, &s, wrap_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 20})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 70})
}

Flow_Field :: enum {
	Direction,
	Line_Gap,
	Align_Self,
	Aspect,
	Justify,
}

Flow_Drift_App :: struct {
	field: Flow_Field,
	calls: int,
}

// A box whose style differs in one field between the two builds of a frame.
// Each pair of values lays the box out the same: it has no children, a
// neighbor, or a parent that the field could move it in.
drifting_flow_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Flow_Drift_App)(user)
	s.calls += 1
	again := s.calls % 2 == 0
	style := ui.Style{w = ui.px(100), h = ui.px(40)}
	switch s.field {
	case .Direction:
		style.dir = .Row_Wrap if again else .Row
	case .Line_Gap:
		style.line_gap = 6 if again else 4
	case .Align_Self:
		if again {style.align_self = .Start}
	case .Aspect:
		style.aspect = 2 if again else 0
	case .Justify:
		style.justify = .Space_Evenly if again else .Space_Around
	}
	if ui.div(cx, style) {}
}

// The settle check compares what a build describes, and the fields of this
// unit are part of that: a build that changes one of them between its passes
// is not repeatable, also where the change moves nothing. An align_self of
// Start is not the same description as none.
@(test)
a_build_that_changes_a_flow_field_between_its_passes_is_an_unsettled_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	for field in Flow_Field {
		s := Flow_Drift_App{field = field}
		r := ui.frame(&d.cx, {time_ns = 16_000_000 * i64(field), size = {200, 100}, scale = 1}, drifting_flow_build, &s)
		testing.expectf(t, s.calls == 2, "%v: the settled pass and the check are %d builds", field, s.calls)
		if !testing.expectf(t, len(r.findings) == 1, "%v: %d findings", field, len(r.findings)) {continue}
		finding, ok := r.findings[0].(ui.Unsettled)
		testing.expectf(t, ok && finding.reason == .Content, "%v: the finding is %v", field, r.findings[0])
	}
}

// A white row of 80 px at (20, 20) with 10 px between the boxes of a line and
// 8 px between its lines. The red and the green box, 30 by 10 each, are its
// first line: x = 20 to 50 and 60 to 90, y = 20 to 30. The blue box of 50 by
// 12 does not fit beside them and is the second line: x = 20 to 70, y = 38 to
// 50. So the row spans y = 20 to 50.
wrapping_picture_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	if ui.div(cx, {pad = ui.pad_all(20)}) {
		if ui.div(cx, {w = ui.px(80), dir = .Row_Wrap, gap = 10, line_gap = 8, bg = WHITE}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(10), bg = RED}) {}
			if ui.div(cx, {w = ui.px(30), h = ui.px(10), bg = GREEN}) {}
			if ui.div(cx, {w = ui.px(50), h = ui.px(12), bg = BLUE}) {}
		}
	}
}

@(private = "file")
expect_color :: proc(t: ^testing.T, got, want: draw.Color, what: string, loc := #caller_location) {
	close := true
	for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(want[c])) <= 2}
	testing.expectf(t, close, "%s is %v, expected %v", what, got, want, loc = loc)
}

// The frame of wrapping_picture_build as pixels, on the backend and in the
// reference renderer. The window is the theme's background, (59, 65, 77). The
// row's own fill shows wherever no box covers it: between the two boxes of
// the first line, between the lines, and right of the blue box.
@(test)
a_wrapping_row_paints_its_lines_with_the_line_gap_between_them :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {120, 80}})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, wrapping_picture_build)

	backend, backend_err := gpu.capture_list(uitest.last_draw(&h), nil)
	defer delete(backend.pixels)
	reference, reference_err := gpu.reference_render(uitest.last_draw(&h), nil)
	defer delete(reference.pixels)
	testing.expect_value(t, backend_err, gpu.Error.None)
	testing.expect_value(t, reference_err, gpu.Error.None)
	if len(backend.pixels) != len(reference.pixels) || len(backend.pixels) == 0 {
		testing.expectf(t, false, "the renderers return %d and %d bytes", len(backend.pixels), len(reference.pixels))
		return
	}
	differing := 0
	for i in 0 ..< len(backend.pixels) {
		if abs(int(backend.pixels[i]) - int(reference.pixels[i])) > 2 {differing += 1}
	}
	testing.expectf(t, differing == 0, "%d channels differ by more than 2 between capture_list and reference_render", differing)

	window := draw.Color{59, 65, 77, 255}
	for img in ([2]image.Image{backend, reference}) {
		expect_color(t, canvas_pixel(img, 35, 25), RED, "the red box, first on the first line")
		expect_color(t, canvas_pixel(img, 75, 25), GREEN, "the green box, second on the first line")
		expect_color(t, canvas_pixel(img, 55, 25), WHITE, "the row between the red and the green box")
		expect_color(t, canvas_pixel(img, 95, 25), WHITE, "the row right of the green box")
		expect_color(t, canvas_pixel(img, 35, 34), WHITE, "the row between its two lines, under the red box")
		expect_color(t, canvas_pixel(img, 75, 34), WHITE, "the row between its two lines, under the green box")
		expect_color(t, canvas_pixel(img, 45, 44), BLUE, "the blue box on the second line")
		expect_color(t, canvas_pixel(img, 85, 44), WHITE, "the row right of the blue box")
		expect_color(t, canvas_pixel(img, 45, 49), BLUE, "the last row of pixels of the blue box")
		expect_color(t, canvas_pixel(img, 45, 51), window, "the window under the row, which ends with its second line")
		expect_color(t, canvas_pixel(img, 10, 25), window, "the window left of the row")
	}
}
