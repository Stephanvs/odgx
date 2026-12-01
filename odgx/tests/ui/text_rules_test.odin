package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import example_style "odgx:examples"
import fixtures "odgx:tests"

// The labels here are Mono at size 12, where a character advances 7.2 px.
// Size P is 12, 18, and 24 target px at 100, 150, and 200 percent, where the
// face's ascent A and descent D are 12.3 and 3.3, 18.45 and 4.95, and 24.6
// and 6.6. So a rule is max(1, round(P / 14)) = 1, 1, and 2 rows tall, an
// underline starts max(1, round(D / 3)) = 1, 2, and 2 rows under the
// baseline, and a strikethrough starts round(baseline - A / 3 - t / 2), which
// is 5, 7, and 9 rows above it.
//
// A label at (10, 10) has its first baseline at round(10 * scale + A): 22,
// 33, and 45. Its second, one line height of 15.6 lower, is at
// round(25.6 * scale + A): 38, 57, and 76.

Rules_App :: struct {
	text: string,
	wrap: bool,
}

rules_build :: proc(cx: ^ui.Context, s: ^Rules_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		ui.label(cx, s.text, {w = ui.px(30), font = .Mono, text_size = 12, text_color = WHITE, wrap = s.wrap, underline = true, strikethrough = true})
	}
}

// "aa aa" wraps at 30 px into "aa " and "aa": each line is underlined and
// struck through on its own, across the 14.4 px of its two letters. The space
// that hangs at the end of the first line gets no rule. Each line's
// underline comes before its strikethrough, after its glyphs.
@(test)
each_wrapped_line_has_its_own_underline_and_strikethrough_at_every_scale :: proc(t: ^testing.T) {
	Case :: struct {
		scale: f32,
		rules: [4][4]f32, // underline and strikethrough of the first line, then of the second
	}
	cases := [?]Case {
		{1, {{10, 23, 24, 24}, {10, 17, 24, 18}, {10, 39, 24, 40}, {10, 33, 24, 34}}},
		{1.5, {{15, 35, 37, 36}, {15, 26, 37, 27}, {15, 59, 37, 60}, {15, 50, 37, 51}}},
		{2, {{20, 47, 49, 49}, {20, 36, 49, 38}, {20, 78, 49, 80}, {20, 67, 49, 69}}},
	}
	for c in cases {
		h: uitest.Harness
		fixtures.init(&h, {size = {60, 60}, scale = c.scale})
		defer uitest.destroy(&h)
		s := Rules_App{text = "aa aa", wrap = true}
		uitest.run(&h, &s, rules_build)
		rules := c.rules
		expect_rects(t, rects_colored(&h, WHITE), rules[:])
	}
}

// "aaaaaa" truncated in 30 px keeps "aaa" and the ellipsis, 28.8 px, and its
// rules run under and through both.
@(test)
a_truncated_line_is_underlined_and_struck_through_to_the_end_of_its_ellipsis :: proc(t: ^testing.T) {
	Case :: struct {
		scale: f32,
		rules: [2][4]f32,
	}
	cases := [?]Case {
		{1, {{10, 23, 39, 24}, {10, 17, 39, 18}}},
		{1.5, {{15, 35, 58, 36}, {15, 26, 58, 27}}},
		{2, {{20, 47, 78, 49}, {20, 36, 78, 38}}},
	}
	for c in cases {
		h: uitest.Harness
		fixtures.init(&h, {size = {60, 40}, scale = c.scale})
		defer uitest.destroy(&h)
		s := Rules_App{text = "aaaaaa"}
		uitest.run(&h, &s, rules_build)
		rules := c.rules
		expect_rects(t, rects_colored(&h, WHITE), rules[:])
	}
}

// At 200 percent the underline of "aa aa"'s first line fills rows 47 and 48
// from x = 20 to 49 and the strikethrough rows 36 and 37. Below the underline,
// and beside it where the space hangs, is the window.
@(test)
rules_are_drawn_where_their_rects_say :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 60}, scale = 2})
	defer uitest.destroy(&h)
	s := Rules_App{text = "aa aa", wrap = true}
	uitest.run(&h, &s, rules_build)
	images := render_both(t, &h)
	defer delete_images(images)
	expect_pixel(t, images, 30, 47, WHITE)
	expect_pixel(t, images, 30, 48, WHITE)
	expect_pixel(t, images, 30, 50, WINDOW)
	expect_pixel(t, images, 54, 47, WINDOW)
	expect_pixel(t, images, 30, 36, WHITE)
	expect_pixel(t, images, 30, 37, WHITE)
}

Styled_Field_App :: struct {
	field:  ui.Text_Field,
	styled: bool,
}

styled_field_build :: proc(cx: ^ui.Context, s: ^Styled_Field_App) {
	style := ui.Style{w = ui.px(200)}
	if s.styled {style.text_align, style.underline, style.strikethrough = .Center, true, true}
	if ui.v_flex(cx, {pad = ui.pad_all(10)}) {
		example_style.field(cx, &s.field, name = "Name", style = style)
	}
}

// A text field's label takes none of the label fields of its style: its text
// stays at the start, where its caret, selection, and composition are, and
// the composition's underline is the field's only rule. So a field draws the
// same with them as without.
@(test)
a_text_field_ignores_alignment_and_rules_in_its_style :: proc(t: ^testing.T) {
	dumps: [2]string
	for styled, i in ([2]bool{false, true}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {240, 60}})
		defer uitest.destroy(&h)
		s := Styled_Field_App{styled = styled}
		uitest.run(&h, &s, styled_field_build)
		uitest.key(&h, "tab")
		uitest.type_text(&h, "abc")
		uitest.run(&h, &s, styled_field_build)
		dumps[i] = uitest.dump_draw(&h, context.temp_allocator)
	}
	testing.expect_value(t, dumps[1], dumps[0])
}
