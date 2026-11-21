package ui_test

import "core:testing"
import "odgx:draw"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// Lilex at 10 px advances every glyph by 6 px and has a 13 px line, so text
// widths below are exact.
MONO_10 :: ui.Style{font = .Mono, text_size = 10}

@(test)
fit_wraps_children_with_padding_and_gap :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {pad = ui.pad_all(4), gap = 2}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.px(20), h = ui.px(16)}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 60, 24}, {4, 4, 30, 10}, {36, 4, 20, 16}})
}

@(test)
grow_splits_the_leftover_by_weight :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(310), gap = 10}) {
			if ui.div(cx, {w = ui.px(50), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.grow(1), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.grow(2), h = ui.px(10)}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 310, 10}, {0, 0, 50, 10}, {60, 0, 80, 10}, {150, 0, 160, 10}})
}

@(test)
percent_takes_a_share_of_the_content_box :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(200), pad = ui.pad_xy(10, 0)}) {
			if ui.div(cx, {w = ui.pct(0.25), h = ui.px(10)}) {}
			if ui.div(cx, {w = ui.pct(0.5), h = ui.px(10)}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 200, 10}, {10, 0, 45, 10}, {55, 0, 90, 10}})
}

@(test)
min_and_max_bound_every_kind :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx) {
			if ui.div(cx, {w = ui.px(300)}) {
				if ui.div(cx, {w = ui.grow(max = 40), h = ui.px(10)}) {}
				if ui.div(cx, {w = ui.grow(), h = ui.px(10)}) {}
			}
			// The minimum wins over the room there is: these overflow their row.
			if ui.div(cx, {w = ui.px(100)}) {
				if ui.div(cx, {w = ui.grow(min = 80), h = ui.px(10)}) {}
				if ui.div(cx, {w = ui.grow(min = 80), h = ui.px(10)}) {}
			}
			if ui.div(cx, {w = ui.fit(min = 120), h = ui.px(10)}) {}
			ui.label(cx, "abcdefghij", {font = .Mono, text_size = 10, w = ui.fit(max = 30)})
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{{0, 0, 300, 43}, {0, 0, 300, 10}, {0, 0, 40, 10}, {40, 0, 260, 10}, {0, 10, 100, 10}, {0, 10, 80, 10}, {80, 10, 80, 10}, {0, 20, 120, 10}},
	)
	expect_boxes(t, layout_of(build, .Label), {{0, 30, 30, 13}})
}

@(test)
align_and_justify_place_children_on_both_axes :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(100), h = ui.px(60), align = .Center, justify = .End}) {
			if ui.div(cx, {w = ui.px(20), h = ui.px(10)}) {}
		}
		if ui.div(cx, {w = ui.px(100), h = ui.px(30), justify = .Space_Between, align = .End}) {
			for i in 0 ..< 3 {
				if ui.div(cx, {w = ui.px(10), h = ui.px(10)}, id = i) {}
			}
		}
		if ui.v_flex(cx, {w = ui.px(100), align = .Stretch}) {
			if ui.div(cx, {h = ui.px(10)}) {}
		}
		if ui.h_flex(cx, {w = ui.px(100), h = ui.px(30), justify = .Center}) {
			if ui.div(cx, {w = ui.px(20), h = ui.px(10)}) {}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 60},
			{40, 50, 20, 10},
			{0, 60, 100, 30},
			{0, 80, 10, 10},
			{45, 80, 10, 10},
			{90, 80, 10, 10},
			{0, 90, 100, 10},
			{0, 90, 100, 10},
			{0, 100, 100, 30},
			{40, 110, 20, 10},
		},
	)
}

@(test)
rows_and_columns_nest :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {gap = 4, pad = ui.pad_all(2)}) {
			if ui.v_flex(cx, {gap = 2}) {
				if ui.div(cx, {w = ui.px(10), h = ui.px(10)}) {}
				if ui.div(cx, {w = ui.px(20), h = ui.px(5)}) {}
			}
			if ui.v_flex(cx) {
				if ui.div(cx, {w = ui.px(5), h = ui.px(30)}) {}
			}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 33, 34}, {2, 2, 20, 17}, {2, 2, 10, 10}, {2, 14, 20, 5}, {26, 2, 5, 30}, {26, 2, 5, 30}})
}

@(test)
wrapped_text_knows_its_width_before_its_height :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(60)}) {
			ui.label(cx, "aaaa bbbb cccc dddd", {font = .Mono, text_size = 10, wrap = true})
			if ui.div(cx, {w = ui.px(10), h = ui.px(10)}) {}
		}
	}
	// Two lines of 13 px: "aaaa bbbb" and "cccc dddd". The box after the
	// paragraph starts below both.
	expect_boxes(t, layout_of(build, .Label), {{0, 0, 60, 26}})
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 60, 36}, {0, 26, 10, 10}})
}

@(test)
a_label_too_wide_for_its_box_ends_in_an_ellipsis :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(60)}) {
			ui.label(cx, "abcdefghijklmnop", MONO_10)
		}
		ui.label(cx, "abcdefghijklmnop", MONO_10)
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	nothing: Nothing
	r := uitest.run(&h, &nothing, build)
	expect_boxes(t, rects_of(&h, .Label), {{0, 0, 60, 13}, {0, 13, 96, 13}})

	// The narrow label draws nine letters and the ellipsis inside its 60 px;
	// the wide one draws all sixteen letters.
	narrow, wide, outside := 0, 0, 0
	for inst in r.draw.instances {
		if inst.kind != .Glyph {continue}
		if inst.rect[1] < 13 {
			narrow += 1
			if inst.rect[2] > 60 {outside += 1}
		} else {
			wide += 1
		}
	}
	testing.expect_value(t, narrow, 10)
	testing.expect_value(t, wide, 16)
	testing.expect_value(t, outside, 0)
}

// The ellipsis alone is wider than the label, and still nothing of it shows
// past the label's right edge.
@(test)
a_label_narrower_than_its_ellipsis_draws_nothing_outside_its_box :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		ui.label(cx, "abc", {font = .Mono, text_size = 10, w = ui.px(2)})
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	nothing: Nothing
	r := uitest.run(&h, &nothing, build)
	for i := 0; r.next.asap && i < 8; i += 1 {r = uitest.run(&h, &nothing, build)}
	glyphs := 0
	for inst in r.draw.instances {
		if inst.kind != .Glyph {continue}
		glyphs += 1
		right := min(inst.rect[2], r.draw.clips[inst.clip].max.x)
		testing.expectf(t, right <= 2, "a glyph shows up to x %v, past the label's 2 px", right)
	}
	testing.expect_value(t, glyphs, 1) // the ellipsis
}

// In a 180 px row the third child stops at its minimum of 90 and the first at
// 50, and the second, which may go down to 10, gives the rest.
@(test)
fit_children_shrink_until_the_row_fits_while_one_can_still_give :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(180)}) {
			for c in ([3][2]f32{{120, 50}, {130, 10}, {160, 90}}) {
				if ui.div(cx, {w = ui.fit(min = c[1])}) {
					if ui.div(cx, {w = ui.px(c[0]), h = ui.px(10)}) {}
				}
			}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{{0, 0, 180, 10}, {0, 0, 50, 10}, {0, 0, 120, 10}, {50, 0, 40, 10}, {50, 0, 130, 10}, {90, 0, 90, 10}, {90, 0, 160, 10}},
	)
}

@(test)
clip_keeps_children_inside_and_skips_what_is_outside :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(50), h = ui.px(20), clip = true}) {
			if ui.div(cx, {w = ui.px(100), h = ui.px(10), bg = {255, 0, 0, 255}}) {}
			if ui.div(cx, {w = ui.px(10), h = ui.px(10), bg = {0, 255, 0, 255}}) {}
			if ui.div(cx, {w = ui.px(10), h = ui.px(10), bg = {0, 0, 255, 255}}) {}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	nothing: Nothing
	r := uitest.run(&h, &nothing, build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 50, 20}, {0, 0, 100, 10}, {0, 10, 10, 10}, {0, 20, 10, 10}})

	// The third child lies wholly below the clip, so it is not drawn at all.
	testing.expect_value(t, len(r.draw.instances), 2)
	for inst in r.draw.instances {
		testing.expect_value(t, r.draw.clips[inst.clip], draw.Rect{min = {0, 0}, max = {50, 20}})
	}
}
