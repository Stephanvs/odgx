package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

@(test)
margins_space_siblings_outside_their_paint_and_hit_rects :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, clicks: ^[2]int) {
		if ui.div(cx, {pad = {2, 3, 4, 5}, gap = 7}) {
			if ui.interact(cx).clicked {clicks[0] += 1}
			if ui.div(cx, {w = ui.px(20), h = ui.px(10), margin = {1, 2, 3, 4}, bg = {255, 0, 0, 255}}) {
				if ui.interact(cx).clicked {clicks[1] += 1}
			}
			if ui.div(cx, {w = ui.px(30), h = ui.px(16), margin = {5, 6, 7, 8}}) {}
		}
	}
	h: uitest.Harness
	fixtures.init(&h)
	defer uitest.destroy(&h)
	clicks: [2]int
	result := uitest.run(&h, &clicks, build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 85, 34}, {9, 3, 20, 10}, {46, 7, 30, 16}})
	if testing.expect_value(t, len(result.draw.instances), 1) {
		testing.expect_value(t, result.draw.instances[0].rect, [4]f32{9, 3, 29, 13})
	}
	uitest.click_at(&h, {8, 8}) // the first child's left margin
	uitest.run(&h, &clicks, build)
	testing.expect_value(t, clicks, [2]int{1, 0})
	uitest.click_at(&h, {10, 8})
	uitest.run(&h, &clicks, build)
	testing.expect_value(t, clicks, [2]int{1, 1})
}

@(test)
margins_reserve_space_when_children_grow_stretch_or_shrink :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(180), h = ui.px(50), gap = 6, align = .End}) {
			if ui.div(cx, {w = ui.pct(0.5), h = ui.pct(0.5), margin = {1, 3, 4, 5}}) {}
			if ui.div(cx, {w = ui.grow(), h = ui.grow(), margin = {3, 7, 5, 9}}) {}
		}
		if ui.v_flex(cx, {w = ui.px(80), h = ui.px(90), align = .Stretch}) {
			if ui.div(cx, {margin = {2, 3, 5, 7}}) {
				if ui.div(cx, {w = ui.px(20), h = ui.px(100)}) {}
			}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {
		{0, 0, 180, 50}, {5, 21, 90, 25}, {113, 3, 60, 42},
		{0, 50, 80, 90}, {7, 52, 70, 83}, {7, 52, 20, 100},
	})
}

@(test)
alignment_and_justification_place_the_margin_box :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(100), h = ui.px(80), align = .Center, justify = .Space_Between}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(15), margin = {3, 7, 5, 11}}) {}
			if ui.div(cx, {w = ui.px(16), h = ui.px(20), margin = {4, 3, 6, 1}}) {}
		}
		if ui.div(cx, {w = ui.px(100), justify = .Center}) {
			if ui.div(cx, {w = ui.px(20), h = ui.px(5), margin = {0, 4, 0, 12}}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {
		{0, 0, 100, 80}, {37, 3, 30, 15}, {41, 54, 16, 20},
		{0, 80, 100, 5}, {44, 80, 20, 5},
	})
}
