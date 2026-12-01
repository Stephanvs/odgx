package ui_test

import "core:image"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// Every box below is pinned inside a 100 by 60 parent with 10 px of padding.
// Insets count from the parent's rect, so the padding moves only the child in
// the flow.
@(test)
a_pinned_box_sits_by_its_insets :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), h = ui.px(60), pad = ui.pad_all(10)}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(20)}) {}
			if ui.div(cx, {w = ui.px(12), h = ui.px(12), float = ui.Float_Pin{top = -4, right = -4}}) {}
			if ui.div(cx, {float = ui.Float_Pin{top = 0, right = 0, bottom = 0, left = 0}}) {}
			if ui.div(cx, {h = ui.px(6), float = ui.Float_Pin{left = 0, right = 0, bottom = 0}}) {}
			if ui.div(cx, {w = ui.px(20), h = ui.px(10), float = ui.Float_Pin{}}) {}
			if ui.div(cx, {w = ui.pct(0.5), h = ui.grow(), float = ui.Float_Pin{top = 10, right = 0}}) {}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 60},
			{10, 10, 30, 20}, // in the flow, inside the padding
			{92, -4, 12, 12}, // a badge across the top right corner
			{0, 0, 100, 60}, // a scrim over the whole parent
			{0, 54, 100, 6}, // a handle along the bottom edge
			{40, 25, 20, 10}, // no edge pinned: centered
			{50, 10, 50, 50}, // half the parent's width, grown from its top inset to the parent's bottom
		},
	)
}

// A parent that fits its content is as large as its child in the flow. The
// scrim and the badge follow that size and add nothing to it.
@(test)
a_pinned_box_takes_no_room :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {pad = ui.pad_all(10)}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(20)}) {}
			if ui.div(cx, {float = ui.Float_Pin{top = 0, right = 0, bottom = 0, left = 0}}) {}
			if ui.div(cx, {w = ui.px(12), h = ui.px(12), float = ui.Float_Pin{top = -4, right = -4}}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 50, 40}, {10, 10, 30, 20}, {0, 0, 50, 40}, {42, -4, 12, 12}})
}

Shift_App :: struct {
	left: f32,
}

// A box `left` px wide pushes the badge's parent to the right.
shift_build :: proc(cx: ^ui.Context, s: ^Shift_App) {
	if ui.div(cx) {
		if ui.div(cx, {w = ui.px(s.left), h = ui.px(10)}) {}
		if ui.div(cx, {w = ui.px(100), h = ui.px(40)}) {
			if ui.div(cx, {w = ui.px(12), h = ui.px(12), float = ui.Float_Pin{top = 0, right = 0}}) {}
		}
	}
}

@(test)
a_pinned_box_moves_with_its_parent_in_the_same_frame :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Shift_App{left = 50}
	uitest.run(&h, &s, shift_build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 150, 40}, {0, 0, 50, 10}, {50, 0, 100, 40}, {138, 0, 12, 12}})

	s.left = 80
	r := uitest.run(&h, &s, shift_build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 180, 40}, {0, 0, 80, 10}, {80, 0, 100, 40}, {168, 0, 12, 12}})
	testing.expect(t, !r.next.asap, "the badge is at its place in the frame its parent moved, with no frame after it")
}

Order_App :: struct {
	scrim_clicks, button_clicks: int,
}

// A clipped parent holds a scrim over all of it, then a button, then a badge
// across its top right corner.
order_build :: proc(cx: ^ui.Context, s: ^Order_App) {
	if ui.div(cx, {w = ui.px(100), h = ui.px(60), clip = true}) {
		if ui.div(cx, {bg = {0, 0, 0, 128}, float = ui.Float_Pin{top = 0, right = 0, bottom = 0, left = 0}}) {
			if ui.interact(cx).clicked {s.scrim_clicks += 1}
		}
		save: ui.Signal
		if ui.button(cx, "Save", &save, {w = ui.px(30), h = ui.px(20), bg = {0, 128, 0, 255}}) {}
		if save.clicked {s.button_clicks += 1}
		if ui.div(cx, {w = ui.px(12), h = ui.px(12), bg = RED, float = ui.Float_Pin{top = -4, right = -4}}) {}
	}
}

@(test)
pinned_boxes_paint_and_take_presses_in_tree_order :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Order_App
	r := uitest.run(&h, &s, order_build)

	// The scrim, the button built after it, and the badge built last.
	instances := r.draw.instances
	if !testing.expect_value(t, len(instances), 3) {return}
	testing.expect_value(t, instances[0].rect, [4]f32{0, 0, 100, 60})
	testing.expect_value(t, instances[0].color, draw.Color{0, 0, 0, 128})
	testing.expect_value(t, instances[1].rect, [4]f32{0, 0, 30, 20})
	testing.expect_value(t, instances[1].color, draw.Color{0, 128, 0, 255})
	testing.expect_value(t, instances[2].rect, [4]f32{92, -4, 104, 8})
	testing.expect_value(t, instances[2].color, RED)
	testing.expect_value(t, r.draw.clips[instances[2].clip], draw.Rect{min = {0, 0}, max = {100, 60}})

	// The button is built after the scrim, so it is above it.
	uitest.click_at(&h, {10, 10})
	uitest.run(&h, &s, order_build)
	testing.expect_value(t, s.button_clicks, 1)
	testing.expect_value(t, s.scrim_clicks, 0)

	uitest.click_at(&h, {80, 40})
	uitest.run(&h, &s, order_build)
	testing.expect_value(t, s.button_clicks, 1)
	testing.expect_value(t, s.scrim_clicks, 1)
}

@(private = "file")
expect_color :: proc(t: ^testing.T, got, want: draw.Color, what: string, loc := #caller_location) {
	close := true
	for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(want[c])) <= 2}
	testing.expectf(t, close, "%s is %v, expected %v", what, got, want, loc = loc)
}

// The frame of order_build as pixels, on the backend and in the reference
// renderer. The window is the theme's background, (59, 65, 77).
@(test)
a_scrim_a_button_and_a_badge_are_drawn_in_tree_order_inside_their_parents_clip :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {120, 80}})
	defer uitest.destroy(&h)
	s: Order_App
	uitest.run(&h, &s, order_build)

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

	for img in ([2]image.Image{backend, reference}) {
		// The button covers the scrim under it.
		expect_color(t, canvas_pixel(img, 10, 10), {0, 128, 0, 255}, "the button")
		// Black at alpha 128 over the window: each channel times 127 / 255.
		expect_color(t, canvas_pixel(img, 50, 40), {29, 32, 38, 255}, "the scrim")
		// The badge spans x 92 to 104 and y -4 to 8, above the scrim.
		expect_color(t, canvas_pixel(img, 96, 4), RED, "the badge inside its parent")
		// Its parent ends at x 100 and clips it there.
		expect_color(t, canvas_pixel(img, 102, 4), {59, 65, 77, 255}, "the window where the parent clips the badge")
	}
}

// A margin adds to the inset on its side: the box spans 10 + 2 to 120 - 20 - 2
// across and 5 + 2 to 80 - 15 - 2 down.
@(test)
a_pinned_box_keeps_its_margins_inside_its_insets :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(120), h = ui.px(80)}) {
			if ui.div(cx, {w = ui.grow(), h = ui.grow(), margin = ui.pad_all(2), float = ui.Float_Pin{top = 5, right = 20, bottom = 15, left = 10}}) {}
		}
	}
	expect_boxes(t, layout_of(build, .Group), {{0, 0, 120, 80}, {12, 7, 86, 56}})
}

// The margins are 1 above, 2 to the right, 3 below, and 4 to the left.
@(test)
a_margin_counts_at_one_pinned_edge_for_a_growing_box_and_for_a_centered_one :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(120), h = ui.px(80)}) {
			if ui.div(cx, {w = ui.px(20), h = ui.px(10), margin = {1, 2, 3, 4}, float = ui.Float_Pin{right = 20, bottom = 15}}) {}
			if ui.div(cx, {w = ui.grow(), h = ui.px(10), margin = {1, 2, 3, 4}, float = ui.Float_Pin{top = 5, left = 10}}) {}
			if ui.div(cx, {w = ui.px(20), h = ui.px(10), margin = {1, 2, 3, 4}, float = ui.Float_Pin{}}) {}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 120, 80},
			{78, 52, 20, 10}, // ends 20 + 2 before the right edge and 15 + 3 above the bottom
			{14, 6, 104, 10}, // starts at 10 + 4 and grows until 2 before the right edge
			{51, 34, 20, 10}, // centered in what the margins leave: 4 to 118 across, 1 to 77 down
		},
	)
}

// Between opposite insets a box is as long as the space, within its limits.
// Where they do not allow that, its left edge stays and the other one moves.
@(test)
a_minimum_wins_over_opposite_insets_and_the_left_edge_keeps_its_place :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(100), h = ui.px(60)}) {
			if ui.div(cx, {w = ui.fit(min = 120), float = ui.Float_Pin{top = 0, right = 0, bottom = 0, left = 0}}) {}
			if ui.div(cx, {w = ui.fit(max = 40), float = ui.Float_Pin{top = 0, right = 0, bottom = 0, left = 0}}) {}
			if ui.div(cx, {w = ui.fit(min = 120, max = 40), float = ui.Float_Pin{top = 0, right = 0, bottom = 0, left = 0}}) {}
			if ui.div(cx, {w = ui.px(30), float = ui.Float_Pin{top = 0, right = 70, bottom = 0, left = 50}}) {}
		}
	}
	expect_boxes(
		t,
		layout_of(build, .Group),
		{
			{0, 0, 100, 60},
			{0, 0, 120, 60}, // a minimum of 120 passes the right edge
			{0, 0, 40, 60}, // a maximum of 40 stops short of it
			{0, 0, 120, 60}, // the minimum wins over the maximum
			{50, 0, 0, 60}, // insets that cross leave no space, and the fixed 30 is not used
		},
	)
}

Beside_App :: struct {
	popup: ui.Popup,
	at:    ui.Logical, // the button's top left corner
	side:  ui.Side,
	align: ui.Align,
}

// A 60 by 20 button at `at`, and a 100 by 80 menu beside it with a 4 px gap.
beside_build :: proc(cx: ^ui.Context, s: ^Beside_App) {
	info: ui.Signal
	if ui.div(cx, {pad = {s.at.y, 0, 0, s.at.x}}) {
		if ui.button(cx, "Info", &info, {w = ui.px(60), h = ui.px(20)}) {}
	}
	if ui.context_menu(cx, &s.popup, ui.Float_Beside{anchor = info.id, side = s.side, align = s.align, gap = 4}, {w = ui.px(100), h = ui.px(80)}) {}
}

Beside_Case :: struct {
	side:  ui.Side,
	align: ui.Align,
	want:  Box,
}

expect_beside :: proc(t: ^testing.T, at: ui.Logical, cases: []Beside_Case, loc := #caller_location) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Beside_App{popup = ui.Popup_Open{}, at = at}
	for c in cases {
		s.side, s.align = c.side, c.align
		uitest.run(&h, &s, beside_build)
		expect_boxes(t, rects_of(&h, .Menu), {c.want}, loc)
	}
}

// The button spans 300 to 360 across and 250 to 270 down, near the bottom
// right corner of a 400 by 300 window.
@(test)
float_beside_opens_on_a_side_flips_and_stretches :: proc(t: ^testing.T) {
	expect_beside(
		t,
		{300, 250},
		{
			{.Bottom, .Start, {300, 166, 100, 80}}, // below it would end at 354, past 300, and above has more room
			{.Bottom, .Stretch, {300, 166, 60, 80}}, // as wide as the button
			{.Right, .Center, {196, 220, 100, 80}}, // to the right it would end at 464: left, centered on the button's height
			{.Top, .End, {260, 166, 100, 80}}, // it fits above, and the right edges line up
		},
	)
}

// The button spans 20 to 80 across and 10 to 30 down, near the top left
// corner.
@(test)
float_beside_stays_on_a_side_with_room_and_is_moved_back_inside_the_window :: proc(t: ^testing.T) {
	expect_beside(
		t,
		{20, 10},
		{
			{.Bottom, .Start, {20, 34, 100, 80}}, // it fits below
			{.Top, .Start, {20, 34, 100, 80}}, // above it would start at -74, and below has more room
			{.Left, .Start, {84, 10, 100, 80}}, // to the left it would start at -84: right
			{.Right, .End, {84, 0, 100, 80}}, // lining up the bottom edges puts its top at -50: moved back to 0
			{.Right, .Stretch, {84, 10, 100, 20}}, // as tall as the button
		},
	)
}

Below_App :: struct {
	popup:  ui.Popup,
	beside: bool, // place the popup with Float_Beside on the bottom side, not with Float_Below
}

// The anchor is 60 by 20 at (30, 20), so it spans y 20 to 40. The popup is 100
// tall.
below_build :: proc(cx: ^ui.Context, s: ^Below_App) {
	anchor: ui.Signal
	if ui.div(cx, {pad = {20, 0, 0, 30}}) {
		if ui.button(cx, "Anchor", &anchor, {w = ui.px(60), h = ui.px(20)}) {}
	}
	placement: ui.Float = ui.Float_Below{anchor.id}
	if s.beside {placement = ui.Float_Beside{anchor = anchor.id, side = .Bottom}}
	if ui.context_menu(cx, &s.popup, placement, {w = ui.px(80), h = ui.px(100)}) {}
}

// In a window 120 tall the popup fits on neither side. Below the anchor it
// would end at 140. Float_Below flips whenever the bottom overflows, so it
// goes above, where it would start at -80, and is moved back to the window's
// top. Float_Beside flips only toward more room, and the 80 px below are more
// than the 20 above: it stays below and is moved up until it ends at 120.
@(test)
float_below_flips_whenever_the_bottom_overflows_and_float_beside_only_toward_more_room :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 120}})
	defer uitest.destroy(&h)
	s := Below_App{popup = ui.Popup_Open{}}
	uitest.run(&h, &s, below_build)
	expect_boxes(t, rects_of(&h, .Button), {{30, 20, 60, 20}})
	expect_boxes(t, rects_of(&h, .Menu), {{30, 0, 80, 100}})

	s.beside = true
	uitest.run(&h, &s, below_build)
	expect_boxes(t, rects_of(&h, .Menu), {{30, 20, 80, 100}})
}

Anchor_App :: struct {
	shown:  bool,
	anchor: ui.Id, // of the box the red one goes under, as the build last saw it
}

// A red box under a 60 by 20 box at (30, 30), which is built before it while
// `shown` is set.
anchored_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Anchor_App)(user)
	if ui.div(cx, {pad = ui.pad_all(30)}) {
		if s.shown {
			if ui.div(cx, {w = ui.px(60), h = ui.px(20)}) {s.anchor = ui.interact(cx, {.Hover}).id}
		}
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = RED, float = ui.Float_Beside{anchor = s.anchor, side = .Bottom}}) {}
	}
}

@(test)
an_anchor_that_is_not_built_is_one_finding_and_its_box_goes_to_the_windows_corner :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s := Anchor_App{shown = true}
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, anchored_build, &s)
	testing.expect_value(t, len(r.findings), 0)
	if !testing.expect_value(t, len(r.draw.instances), 1) {return}
	testing.expect_value(t, r.draw.instances[0].rect, [4]f32{30, 50, 70, 70})

	// The anchor of the last frame is gone, and the red box still names it.
	s.shown = false
	r = ui.frame(&d.cx, {time_ns = 16_000_000, size = {200, 100}, scale = 1}, anchored_build, &s)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok := r.findings[0].(ui.Unanchored_Float)
	testing.expect(t, ok)
	testing.expect_value(t, finding.reason, ui.Unanchored_Reason.Not_Built)
	testing.expect_value(t, finding.anchor, s.anchor)
	testing.expect_value(t, finding.loc.line, 354)
	if !testing.expect_value(t, len(r.draw.instances), 1) {return}
	testing.expect_value(t, r.draw.instances[0].rect, [4]f32{0, 0, 40, 20})

	// No anchor at all: the Id of a signal that no box filled in.
	s.anchor = 0
	r = ui.frame(&d.cx, {time_ns = 32_000_000, size = {200, 100}, scale = 1}, anchored_build, &s)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok = r.findings[0].(ui.Unanchored_Float)
	testing.expect(t, ok)
	testing.expect_value(t, finding.reason, ui.Unanchored_Reason.Not_Built)
	testing.expect_value(t, finding.anchor, ui.Id(0))
}

Late_App :: struct {
	anchor: ui.Id, // of the box built last, as the last build saw it
}

// The red box is built before its anchor, in a part of the tree that layout
// places first: the anchor has no rect yet when the red box is placed.
late_anchor_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Late_App)(user)
	if ui.div(cx, {w = ui.px(100), h = ui.px(30)}) {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = RED, float = ui.Float_Beside{anchor = s.anchor, side = .Bottom}}) {}
	}
	if ui.div(cx, {w = ui.px(100), h = ui.px(30)}) {
		if ui.div(cx, {w = ui.px(60), h = ui.px(20)}) {s.anchor = ui.interact(cx, {.Hover}).id}
	}
}

@(test)
an_anchor_built_after_the_box_that_names_it_is_one_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s: Late_App
	// The first frame learns the anchor's Id.
	ui.frame(&d.cx, {size = {200, 100}, scale = 1}, late_anchor_build, &s)
	r := ui.frame(&d.cx, {time_ns = 16_000_000, size = {200, 100}, scale = 1}, late_anchor_build, &s)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok := r.findings[0].(ui.Unanchored_Float)
	testing.expect(t, ok)
	testing.expect_value(t, finding.reason, ui.Unanchored_Reason.Laid_Out_Later)
	testing.expect_value(t, finding.anchor, s.anchor)
	testing.expect_value(t, finding.loc.line, 400)
	if !testing.expect_value(t, len(r.draw.instances), 1) {return}
	testing.expect_value(t, r.draw.instances[0].rect, [4]f32{0, 0, 40, 20})
}

Sibling_App :: struct {
	anchor: ui.Id, // of the box built last, as the last build saw it
}

// The red box is built before its anchor again, and this time both are
// children of one box. That box gives each child in its flow a rect before
// layout reaches the red one, so the anchor has its rect in time.
sibling_anchor_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Sibling_App)(user)
	if ui.div(cx, {pad = ui.pad_all(30)}) {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = RED, float = ui.Float_Beside{anchor = s.anchor, side = .Bottom}}) {}
		if ui.div(cx, {w = ui.px(60), h = ui.px(20)}) {s.anchor = ui.interact(cx, {.Hover}).id}
	}
}

@(test)
a_box_is_placed_by_a_sibling_in_the_flow_that_is_built_after_it :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s: Sibling_App
	ui.frame(&d.cx, {size = {200, 100}, scale = 1}, sibling_anchor_build, &s)
	r := ui.frame(&d.cx, {time_ns = 16_000_000, size = {200, 100}, scale = 1}, sibling_anchor_build, &s)
	testing.expect_value(t, len(r.findings), 0)
	if !testing.expect_value(t, len(r.draw.instances), 1) {return}
	testing.expect_value(t, r.draw.instances[0].rect, [4]f32{30, 50, 70, 70})
}

Pinned_List_App :: struct {
	list: ui.List_State,
}

// A 200 by 240 list of 24 px rows, with a box pinned 8 px inside its bottom
// right corner.
pinned_in_list_build :: proc(cx: ^ui.Context, s: ^Pinned_List_App) {
	if ui.uniform_list(cx, &s.list, 100, row_height = 24, style = {w = ui.px(200), h = ui.px(240)}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
		}
		if ui.div(cx, {w = ui.px(40), h = ui.px(16), float = ui.Float_Pin{right = 8, bottom = 8}}) {}
	}
}

@(test)
a_pinned_box_stays_in_place_while_its_parent_scrolls :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s: Pinned_List_App
	uitest.run(&h, &s, pinned_in_list_build)
	expect_boxes(t, rects_of(&h, .Group), {{152, 216, 40, 16}})
	testing.expect_value(t, len(uitest.find_all(&h, {role = .List_Item})), 10)

	// 30 px down: the first row built is row 1, 6 px above the list's top.
	uitest.scroll(&h, {100, 100}, {0, 30})
	uitest.run(&h, &s, pinned_in_list_build)
	expect_boxes(t, rects_of(&h, .List_Item)[:1], {{0, -6, 200, 24}})
	expect_boxes(t, rects_of(&h, .Group), {{152, 216, 40, 16}})
}
