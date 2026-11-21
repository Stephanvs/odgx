package ui_test

import "core:testing"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

// A harness whose looks change at once (hover_fade_ms = 0), so a look can be
// read from the frame that changed it.
Instant :: struct {
	theme: ui.Theme,
	h:     uitest.Harness,
}

instant_init :: proc(f: ^Instant, size: ui.Logical) {
	f.theme = example_style.one_dark()
	f.theme.metrics.hover_fade_ms = 0
	fixtures.init(&f.h, {size = size, theme = &f.theme})
}

center :: proc(n: uitest.Node) -> ui.Logical {
	return (n.rect.min + n.rect.max) / 2
}

Row_App :: struct {
	row_clicks, button_clicks: int,
}

ROW_HOVER :: ui.Color{200, 0, 0, 255}

row_build :: proc(cx: ^ui.Context, s: ^Row_App) {
	if ui.h_flex(cx, {w = ui.px(200), h = ui.px(40), pad = ui.pad_all(9), hover = {bg = ROW_HOVER}}) {
		if ui.interact(cx).clicked {s.row_clicks += 1}
		if test_button(cx, "Inner", style = {hover = {bg = example_style.palette.colors.ghost_element_hover}}).clicked {s.button_clicks += 1}
	}
}

@(test)
a_button_inside_a_clickable_row_takes_the_click_while_the_row_shows_its_hover_look :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {300, 100})
	defer uitest.destroy(&f.h)
	s: Row_App
	uitest.run(&f.h, &s, row_build)
	button, _ := uitest.find(&f.h, {role = .Button, name = "Inner"})

	uitest.click(&f.h, button)
	uitest.run(&f.h, &s, row_build)
	testing.expect_value(t, s.button_clicks, 1)
	testing.expect_value(t, s.row_clicks, 0)
	row, _ := uitest.find(&f.h, {role = .Group, contains = "Inner"})
	button, _ = uitest.find(&f.h, {role = .Button, name = "Inner"})
	testing.expect(t, row.hovered && button.hovered, "both boxes are under the pointer")
	// The row's fill in its hover look, then the subtle button's in its own.
	instances := f.h.last.draw.instances
	testing.expect_value(t, instances[0].rect, [4]f32{0, 0, 200, 40})
	testing.expect_value(t, instances[0].color, ROW_HOVER)
	testing.expect_value(t, instances[1].color, example_style.palette.colors.ghost_element_hover)

	uitest.click_at(&f.h, {4, 20}) // the row's padding, beside the button
	uitest.run(&f.h, &s, row_build)
	testing.expect_value(t, s.row_clicks, 1)
	testing.expect_value(t, s.button_clicks, 1)
}

Pair_App :: struct {
	clicks: [2]int,
}

pair_build :: proc(cx: ^ui.Context, s: ^Pair_App) {
	if ui.h_flex(cx, {gap = 10}) {
		if test_button(cx, "One").clicked {s.clicks[0] += 1}
		if test_button(cx, "Two").clicked {s.clicks[1] += 1}
	}
}

@(test)
a_press_on_one_box_and_a_release_on_another_is_no_click :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Pair_App
	uitest.run(&h, &s, pair_build)
	one, _ := uitest.find(&h, {role = .Button, name = "One"})
	two, _ := uitest.find(&h, {role = .Button, name = "Two"})

	uitest.pointer_move(&h, center(one))
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(one)})
	uitest.pointer_move(&h, center(two))
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = center(two)})
	uitest.run(&h, &s, pair_build)
	testing.expect_value(t, s.clicks, [2]int{0, 0})

	// A press that leaves its box and comes back before the release still clicks.
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(two)})
	uitest.pointer_move(&h, center(one))
	uitest.pointer_move(&h, center(two))
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = center(two)})
	uitest.run(&h, &s, pair_build)
	testing.expect_value(t, s.clicks, [2]int{0, 1})
}

Drag_App :: struct {
	clicks:  int,
	moved:   ui.Logical,
	dragged: bool,
}

drag_build :: proc(cx: ^ui.Context, s: ^Drag_App) {
	if ui.div(cx, {w = ui.px(100), h = ui.px(100)}) {
		sig := ui.interact(cx, {.Click, .Drag})
		if sig.clicked {s.clicks += 1}
		s.moved += sig.drag_delta
		if sig.dragging {s.dragged = true}
	}
}

@(test)
a_press_becomes_a_drag_only_past_the_drag_threshold :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 200}})
	defer uitest.destroy(&h)
	s: Drag_App
	uitest.run(&h, &s, drag_build)

	// 3 px is within the default threshold of 4: still a click.
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {50, 50}})
	uitest.pointer_move(&h, {53, 50})
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {53, 50}})
	uitest.run(&h, &s, drag_build)
	testing.expect_value(t, s.clicks, 1)
	testing.expect_value(t, s.moved, ui.Logical{0, 0})
	testing.expect(t, !s.dragged)

	// 6 px crosses it. The crossing move reports all 6 px, and the next one its own.
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {50, 50}})
	uitest.pointer_move(&h, {56, 50})
	uitest.run(&h, &s, drag_build)
	testing.expect_value(t, s.moved, ui.Logical{6, 0})
	uitest.pointer_move(&h, {60, 52})
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {60, 52}})
	uitest.run(&h, &s, drag_build)
	testing.expect(t, s.dragged)
	testing.expect_value(t, s.moved, ui.Logical{10, 2})
	testing.expect_value(t, s.clicks, 1) // a drag is no click
}

Double_App :: struct {
	clicks, doubles: int,
}

double_build :: proc(cx: ^ui.Context, s: ^Double_App) {
	b := test_button(cx, "Open")
	if b.clicked {s.clicks += 1}
	if b.double_clicked {s.doubles += 1}
}

@(test)
a_second_click_within_the_double_click_time_is_a_double_click :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Double_App
	uitest.run(&h, &s, double_build)
	open, _ := uitest.find(&h, {role = .Button, name = "Open"})

	uitest.click(&h, open)
	uitest.click(&h, open)
	uitest.run(&h, &s, double_build)
	testing.expect_value(t, s, Double_App{clicks = 2, doubles = 1})

	// 600 ms is past the default 500.
	uitest.advance(&h, 600)
	uitest.click(&h, open)
	uitest.run(&h, &s, double_build)
	uitest.advance(&h, 600)
	uitest.click(&h, open)
	uitest.run(&h, &s, double_build)
	testing.expect_value(t, s, Double_App{clicks = 4, doubles = 1})
}

Scroll_App :: struct {
	inner, outer, top, bottom: ui.Logical,
	swapped:                   bool,
}

nested_scroll_build :: proc(cx: ^ui.Context, s: ^Scroll_App) {
	if ui.div(cx, {w = ui.px(200), h = ui.px(200), pad = ui.pad_all(50)}) {
		s.outer += ui.interact(cx, {.Scroll}).scroll
		if ui.div(cx, {w = ui.px(100), h = ui.px(100), pad = ui.pad_all(30)}) {
			s.inner += ui.interact(cx, {.Scroll}).scroll
			test_button(cx, "On top")
		}
	}
}

@(test)
a_scroll_goes_to_the_first_box_under_the_pointer_that_scrolls :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s: Scroll_App
	uitest.run(&h, &s, nested_scroll_build)

	uitest.scroll(&h, {100, 100}, {0, 40}) // over the button, which does not scroll
	uitest.scroll(&h, {100, 100}, {0, 25}) // the same run: the deltas sum
	uitest.run(&h, &s, nested_scroll_build)
	testing.expect_value(t, s.inner, ui.Logical{0, 65})
	testing.expect_value(t, s.outer, ui.Logical{0, 0})

	uitest.advance(&h, 600)
	uitest.scroll(&h, {20, 20}, {0, 40}) // outside the inner box
	uitest.run(&h, &s, nested_scroll_build)
	testing.expect_value(t, s.outer, ui.Logical{0, 40})
	testing.expect_value(t, s.inner, ui.Logical{0, 65})
}

// Two scrolling boxes stacked in a column; `swapped` changes their order, so
// the one under a still pointer changes without the pointer moving.
swap_build :: proc(cx: ^ui.Context, s: ^Scroll_App) {
	if ui.v_flex(cx) {
		for k in 0 ..< 2 {
			top := (k == 0) != s.swapped
			if ui.div(cx, {w = ui.px(100), h = ui.px(50)}, id = "top" if top else "bottom") {
				delta := ui.interact(cx, {.Scroll}).scroll
				if top {s.top += delta} else {s.bottom += delta}
			}
		}
	}
}

@(test)
a_run_of_scrolls_keeps_its_target_until_the_latch_time_passes :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 200}})
	defer uitest.destroy(&h)
	s: Scroll_App
	uitest.run(&h, &s, swap_build)

	uitest.scroll(&h, {50, 25}, {0, 10})
	uitest.run(&h, &s, swap_build)
	testing.expect_value(t, s.top, ui.Logical{0, 10})

	// The content moves under the pointer: "bottom" is at (50, 25) now.
	s.swapped = true
	uitest.run(&h, &s, swap_build)
	uitest.scroll(&h, {50, 25}, {0, 10})
	uitest.run(&h, &s, swap_build)
	testing.expect_value(t, s.top, ui.Logical{0, 20})
	testing.expect_value(t, s.bottom, ui.Logical{0, 0})

	uitest.advance(&h, 600) // past SCROLL_LATCH_MS: a new run starts
	uitest.scroll(&h, {50, 25}, {0, 10})
	uitest.run(&h, &s, swap_build)
	testing.expect_value(t, s.bottom, ui.Logical{0, 10})
	testing.expect_value(t, s.top, ui.Logical{0, 20})
}

Burst_App :: struct {
	count, frames: int,
	pointer:       ui.Logical,
}

burst_build :: proc(cx: ^ui.Context, s: ^Burst_App) {
	if !ui.settling(cx) {s.frames += 1}
	if ui.v_flex(cx, {w = ui.px(200), h = ui.px(100)}) {
		s.pointer = ui.interact(cx, {.Hover}).pointer
		if test_button(cx, "Add").clicked {s.count += 1}
	}
}

@(test)
two_clicks_queued_in_one_run_take_a_frame_per_press_and_per_release :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Burst_App
	uitest.run(&h, &s, burst_build)
	add, _ := uitest.find(&h, {role = .Button, name = "Add"})

	s.frames = 0
	uitest.click(&h, add)
	uitest.click(&h, add)
	uitest.run(&h, &s, burst_build)
	testing.expect_value(t, s.count, 2)
	testing.expect_value(t, s.frames, 4)
}

@(test)
moves_queued_in_one_run_coalesce_into_one_frame_at_the_last_position :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Burst_App
	uitest.run(&h, &s, burst_build)

	s.frames = 0
	uitest.pointer_move(&h, {10, 10})
	uitest.pointer_move(&h, {120, 40})
	uitest.pointer_move(&h, {150, 60})
	uitest.run(&h, &s, burst_build)
	testing.expect_value(t, s.frames, 1)
	testing.expect_value(t, s.pointer, ui.Logical{150, 60})
}

Deep_App :: struct {
	clicks: int,
}

// `depth` nested boxes that sense only hover, filling their parent.
hover_nest :: proc(cx: ^ui.Context, depth: int) {
	if depth == 0 {return}
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		ui.interact(cx, {.Hover})
		hover_nest(cx, depth - 1)
	}
}

deep_build :: proc(cx: ^ui.Context, s: ^Deep_App) {
	if ui.div(cx, {w = ui.px(100), h = ui.px(100)}) {
		if ui.interact(cx).clicked {s.clicks += 1}
		hover_nest(cx, ui.MAX_HOVER_DEPTH + 1)
	}
}

@(test)
a_click_reaches_a_clickable_box_under_more_hover_boxes_than_the_hover_stack_holds :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 200}})
	defer uitest.destroy(&h)
	s: Deep_App
	uitest.run(&h, &s, deep_build)
	uitest.click_at(&h, {50, 50})
	r := uitest.run(&h, &s, deep_build)
	testing.expect_value(t, s.clicks, 1)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{})
}
