package ui_test

import "core:fmt"
import "core:image"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

VIEW_THUMB_COLOR :: draw.Color{120, 130, 140, 255}
VIEW_THUMB :: ui.Scrollbar{thickness = 6, min_length = 20, inset = 2, style = {bg = VIEW_THUMB_COLOR}}

View_App :: struct {
	scroll: ui.Scroll_State,
	rows:   int,
	h:      ui.Size,
	bars:   ui.Scrollbars,
	reveal: int, // a row to scroll into view once; -1 = none
}

// A view 200 px wide at the window's top left corner, over rows of 40 px. The
// rows are plain boxes, so they are the only Group boxes of the window. No row
// is a tab stop, so the view is one, and has a name as every tab stop does.
view_build :: proc(cx: ^ui.Context, s: ^View_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = s.h, dir = .Column}, bars = s.bars) {
		ui.set_accessible_name(cx, "Rows")
		for i in 0 ..< s.rows {
			if ui.div(cx, {w = ui.grow(), h = ui.px(40)}, id = i) {
				if i == s.reveal {
					ui.scroll_into_view(cx)
					s.reveal = -1
				}
			}
		}
	}
}

// A view 100 px tall.
new_view_app :: proc(rows: int) -> View_App {
	return {rows = rows, h = ui.px(100), reveal = -1}
}

// The rects, in target px, of the instances a frame paints in the thumb's
// color: left, top, right, bottom.
thumb_rects :: proc(r: ui.Frame_Result) -> [][4]f32 {
	rects := make([dynamic][4]f32, context.temp_allocator)
	for inst in r.draw.instances {
		if inst.kind == .Rect && inst.color == VIEW_THUMB_COLOR {append(&rects, inst.rect)}
	}
	return rects[:]
}

// Ten rows are 400 px in a view of 100, so the view can scroll 300.
@(test)
a_scroll_view_clamps_its_offset_to_the_content :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(10)
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 300})
	testing.expect_value(t, s.scroll.viewport, ui.Logical{200, 100})
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 0})

	uitest.scroll(&h, {100, 50}, {0, 120})
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 120})
	rows := rects_of(&h, .Group)
	if !testing.expect_value(t, len(rows), 10) {return}
	expect_boxes(t, rows[:1], {{0, -120, 200, 40}})
	expect_boxes(t, rows[3:4], {{0, 0, 200, 40}})

	// Far past the end: the offset comes back to the end, in the same frame.
	uitest.scroll(&h, {100, 50}, {0, 500})
	r := uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 300})
	expect_boxes(t, rects_of(&h, .Group)[9:], {{0, 60, 200, 40}})
	testing.expect(t, !r.next.asap, "the clamped offset reached the application in this frame")
}

@(test)
content_that_shrinks_is_never_shown_past_its_end :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(10)
	uitest.run(&h, &s, view_build)
	uitest.scroll(&h, {100, 50}, {0, 10_000})
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 300})

	// Five rows are 200 px. The frame that first builds them ends with the
	// last one at the view's bottom edge.
	s.rows = 5
	r := uitest.run(&h, &s, view_build)
	rows := rects_of(&h, .Group)
	if !testing.expect_value(t, len(rows), 5) {return}
	expect_boxes(t, rows[4:], {{0, 60, 200, 40}})
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 100})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 100})
	testing.expect(t, !r.next.asap, "two passes settle it, with no frame after")

	s.rows = 10
	uitest.scroll(&h, {100, 50}, {0, 10_000})
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 300})

	// A view that grows to 250 px shows 150 px more of the 400.
	s.h = ui.px(250)
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 150})
	expect_boxes(t, rects_of(&h, .Group)[9:], {{0, 210, 200, 40}})
	expect_boxes(t, rects_of(&h, .Scroll_View), {{0, 0, 200, 250}})
}

// Five rows of 40 px in 100 px: the view keeps them at 40 and scrolls, and
// the plain column beside it shrinks them to 20. Each row holds a box 10 px
// wide and 40 tall, which gives the row its height.
@(test)
children_keep_their_measured_size_along_the_scrolling_axis :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, s: ^View_App) {
		if ui.div(cx) {
			if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(100), h = ui.px(100), dir = .Column}) {
				ui.set_accessible_name(cx, "Rows")
				for i in 0 ..< 5 {
					if ui.div(cx, {w = ui.grow()}, id = i) {
						if ui.div(cx, {w = ui.px(10), h = ui.px(40)}) {}
					}
				}
			}
			if ui.v_flex(cx, {w = ui.px(100), h = ui.px(100)}) {
				for i in 0 ..< 5 {
					if ui.div(cx, {w = ui.grow()}, id = i) {
						if ui.div(cx, {w = ui.px(10), h = ui.px(40)}) {}
					}
				}
			}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: View_App
	uitest.run(&h, &s, build)
	expect_boxes(
		t,
		rects_of(&h, .Group),
		{
			{0, 0, 200, 100}, // the row that holds the view and the column
			{0, 0, 100, 40}, {0, 0, 10, 40},
			{0, 40, 100, 40}, {0, 40, 10, 40},
			{0, 80, 100, 40}, {0, 80, 10, 40},
			{0, 120, 100, 40}, {0, 120, 10, 40},
			{0, 160, 100, 40}, {0, 160, 10, 40},
			{100, 0, 100, 100}, // the plain column
			{100, 0, 100, 20}, {100, 0, 10, 40},
			{100, 20, 100, 20}, {100, 20, 10, 40},
			{100, 40, 100, 20}, {100, 40, 10, 40},
			{100, 60, 100, 20}, {100, 60, 10, 40},
			{100, 80, 100, 20}, {100, 80, 10, 40},
		},
	)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 100})
}

// Two children of 75 percent each are 150 px in a view of 100. A percent
// child measures nothing bottom-up, so the 150 is known only from the sizes
// layout ends with.
@(test)
a_percent_child_counts_at_its_final_size :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, s: ^View_App) {
		if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(100), h = ui.px(100), dir = .Column}) {
			ui.set_accessible_name(cx, "Rows")
			for i in 0 ..< 2 {
				if ui.div(cx, {w = ui.grow(), h = ui.pct(0.75)}, id = i) {}
			}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: View_App
	uitest.run(&h, &s, build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 100, 75}, {0, 75, 100, 75}})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 50})
}

@(test)
a_view_sized_fit_with_a_max_grows_until_it_scrolls :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(3)
	s.h = ui.fit(max = 150)
	uitest.run(&h, &s, view_build)
	expect_boxes(t, rects_of(&h, .Scroll_View), {{0, 0, 200, 120}})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 0})

	s.rows = 5
	uitest.run(&h, &s, view_build)
	expect_boxes(t, rects_of(&h, .Scroll_View), {{0, 0, 200, 150}})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 50})
}

Nested_Views_App :: struct {
	outer, inner: ui.Scroll_State,
}

// The outer view is 100 px tall over 160 px: a box of 40, the inner view of
// 80, and a box of 40. The inner view holds ten rows of 40, and (100, 60) is
// inside it. The inner view holds no tab stop, so it is one and has a name.
// The outer view holds that one, so it is none and needs no name.
nested_views_build :: proc(cx: ^ui.Context, s: ^Nested_Views_App) {
	if ui.scroll_view(cx, &s.outer, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		if ui.div(cx, {w = ui.grow(), h = ui.px(40)}) {}
		if ui.scroll_view(cx, &s.inner, {.Y}, {w = ui.grow(), h = ui.px(80), dir = .Column}) {
			ui.set_accessible_name(cx, "Inner rows")
			for i in 0 ..< 10 {
				if ui.div(cx, {w = ui.grow(), h = ui.px(40)}, id = i) {}
			}
		}
		if ui.div(cx, {w = ui.grow(), h = ui.px(40)}) {}
	}
}

@(test)
nested_views_chain_through_scroll_room :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Nested_Views_App
	uitest.run(&h, &s, nested_views_build)
	testing.expect_value(t, s.outer.max_offset, ui.Logical{0, 60})
	testing.expect_value(t, s.inner.max_offset, ui.Logical{0, 320})

	uitest.scroll(&h, {100, 60}, {0, 10_000})
	uitest.run(&h, &s, nested_views_build)
	testing.expect_value(t, s.inner.offset, ui.Logical{0, 320})
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 0})

	// The next run of scrolls starts with the inner view at its end.
	uitest.advance(&h, 600)
	uitest.scroll(&h, {100, 60}, {0, 40})
	uitest.run(&h, &s, nested_views_build)
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 40})
	testing.expect_value(t, s.inner.offset, ui.Logical{0, 320})
}

// The inner view is 60 px tall and scrolls a box 600 px wide sideways. Under
// it the outer view holds a box of 100 px, so it can scroll 60 down.
sideways_build :: proc(cx: ^ui.Context, s: ^Nested_Views_App) {
	if ui.scroll_view(cx, &s.outer, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		if ui.scroll_view(cx, &s.inner, {.X}, {w = ui.grow(), h = ui.px(60)}) {
			ui.set_accessible_name(cx, "Wide box")
			if ui.div(cx, {w = ui.px(600), h = ui.px(60)}) {}
		}
		if ui.div(cx, {w = ui.grow(), h = ui.px(100)}) {}
	}
}

@(test)
a_vertical_wheel_over_a_sideways_view_goes_to_the_view_around_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Nested_Views_App
	uitest.run(&h, &s, sideways_build)
	testing.expect_value(t, s.inner.max_offset, ui.Logical{400, 0})
	testing.expect_value(t, s.outer.max_offset, ui.Logical{0, 60})

	uitest.scroll(&h, {100, 30}, {0, 30})
	uitest.run(&h, &s, sideways_build)
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 30})
	testing.expect_value(t, s.inner.offset, ui.Logical{0, 0})
}

@(test)
scroll_into_view_reveals_a_row_in_the_frame_that_asks :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(10)
	uitest.run(&h, &s, view_build)

	// Row 7 spans 280 to 320 of the content: its end comes to the view's end.
	s.reveal = 7
	r := uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 220})
	expect_boxes(t, rects_of(&h, .Group)[7:8], {{0, 60, 200, 40}})
	testing.expect_value(t, s.reveal, -1)
	testing.expect(t, !r.next.asap, "the row is in view in the frame that asked, with no frame after")

	// Row 1 starts above the view: its start comes to the view's start.
	s.reveal = 1
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 40})
	expect_boxes(t, rects_of(&h, .Group)[1:2], {{0, 0, 200, 40}})

	// Row 2 spans 80 to 120, and the view shows 40 to 140: nothing moves.
	s.reveal = 2
	r = uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 40})
	testing.expect_value(t, s.reveal, -1)
	testing.expect(t, !r.next.asap)
}

Nested_Reveal_App :: struct {
	outer, inner: ui.Scroll_State,
	reveal:       int, // a row of the inner view to scroll into view once; -1 = none
}

// The views of nested_views_build: the inner one starts 40 px down the outer
// one's content and shows 80 px of ten rows of 40.
nested_reveal_build :: proc(cx: ^ui.Context, s: ^Nested_Reveal_App) {
	if ui.scroll_view(cx, &s.outer, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		if ui.div(cx, {w = ui.grow(), h = ui.px(40)}) {}
		if ui.scroll_view(cx, &s.inner, {.Y}, {w = ui.grow(), h = ui.px(80), dir = .Column}) {
			ui.set_accessible_name(cx, "Inner rows")
			for i in 0 ..< 10 {
				if ui.div(cx, {w = ui.grow(), h = ui.px(40)}, id = i) {
					if i == s.reveal {
						ui.scroll_into_view(cx)
						s.reveal = -1
					}
				}
			}
		}
		if ui.div(cx, {w = ui.grow(), h = ui.px(40)}) {}
	}
}

// The inner view moves first, and the outer one then shows the row where the
// inner one put it. Row 9 ends at the inner view's end, which is 120 px down
// the outer content: 20 px past the outer view. Row 0 comes to the inner
// view's start, 40 px down the outer content, which the outer view shows as
// it is. The Group boxes are the box above the inner view, its ten rows, and
// the box under it.
@(test)
a_row_in_a_view_inside_a_view_is_revealed_in_both :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Nested_Reveal_App{reveal = -1}
	uitest.run(&h, &s, nested_reveal_build)

	s.reveal = 9
	r := uitest.run(&h, &s, nested_reveal_build)
	testing.expect_value(t, s.inner.offset, ui.Logical{0, 320})
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 20})
	expect_boxes(t, rects_of(&h, .Group)[10:11], {{0, 60, 200, 40}})
	testing.expect(t, !r.next.asap)

	s.reveal = 0
	uitest.run(&h, &s, nested_reveal_build)
	testing.expect_value(t, s.inner.offset, ui.Logical{0, 0})
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 20})
	expect_boxes(t, rects_of(&h, .Group)[1:2], {{0, 20, 200, 40}})
}

// Fifteen rows are 600 px. The end is measured in the frame that first
// builds them.
@(test)
scroll_to_end_follows_content_that_grew_in_the_same_frame :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(10)
	uitest.run(&h, &s, view_build)

	s.rows = 15
	ui.scroll_to_end(&s.scroll)
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 500})
	expect_boxes(t, rects_of(&h, .Group)[14:], {{0, 60, 200, 40}})
}

// The view shows 100 of 400 px, so its thumb is 25 px of a 100 px track and
// travels 75 px while the content scrolls 300. It is 6 px wide and sits 2 px
// inside the view's right edge, from x = 192 to 198.
@(test)
a_thumb_tracks_the_offset_and_drags_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(10)
	s.bars = {y = VIEW_THUMB}
	uitest.run(&h, &s, view_build)
	uitest.scroll(&h, {100, 50}, {0, 120})
	r := uitest.run(&h, &s, view_build)
	thumbs := thumb_rects(r)
	if !testing.expect_value(t, len(thumbs), 1) {return}
	testing.expect_value(t, thumbs[0], [4]f32{192, 30, 198, 55})

	// 30 px of thumb are 120 px of content.
	uitest.advance(&h, 600)
	drag(&h, {195, 42}, {195, 72})
	r = uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 240})
	thumbs = thumb_rects(r)
	if !testing.expect_value(t, len(thumbs), 1) {return}
	testing.expect_value(t, thumbs[0], [4]f32{192, 60, 198, 85})
}

// Two rows fit the view, so it paints no thumb. The frame that first builds
// ten rows paints it, where a view scrolled to the start has it.
@(test)
a_thumb_shows_in_the_frame_where_the_content_first_overflows :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(2)
	s.bars = {y = VIEW_THUMB}
	r := uitest.run(&h, &s, view_build)
	testing.expect_value(t, len(thumb_rects(r)), 0)

	s.rows = 10
	r = uitest.run(&h, &s, view_build)
	thumbs := thumb_rects(r)
	if !testing.expect_value(t, len(thumbs), 1) {return}
	testing.expect_value(t, thumbs[0], [4]f32{192, 0, 198, 25})
	testing.expect(t, !r.next.asap, "the thumb is at its place in the frame the content grew, with no frame after")
}

Wide_App :: struct {
	scroll: ui.Scroll_State,
}

// A view 200 by 100 that scrolls a box 600 by 400 both ways, with both thumbs.
wide_build :: proc(cx: ^ui.Context, s: ^Wide_App) {
	if ui.scroll_view(cx, &s.scroll, {.X, .Y}, {w = ui.px(200), h = ui.px(100)}, bars = {x = VIEW_THUMB, y = VIEW_THUMB}) {
		ui.set_accessible_name(cx, "Wide box")
		if ui.div(cx, {w = ui.px(600), h = ui.px(400)}) {}
	}
}

// Each thumb takes 8 px at the far edge of the other's axis: 6 of thickness
// and 2 of inset. So the track across is 192 px and the one down is 92. The
// thumb across is 192 * 200 / 600 = 64 px and the one down is 92 * 100 / 400
// = 23 px.
@(test)
two_thumbs_stop_short_of_each_other :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Wide_App
	r := uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{400, 300})
	thumbs := thumb_rects(r)
	if !testing.expect_value(t, len(thumbs), 2) {return}
	testing.expect_value(t, thumbs[0], [4]f32{0, 92, 64, 98})
	testing.expect_value(t, thumbs[1], [4]f32{192, 0, 198, 23})

	// At the end each thumb ends where its track does: at 192 across, at 92 down.
	ui.scroll_to_end(&s.scroll, {.X, .Y})
	r = uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{400, 300})
	thumbs = thumb_rects(r)
	if !testing.expect_value(t, len(thumbs), 2) {return}
	testing.expect_value(t, thumbs[0], [4]f32{128, 92, 192, 98})
	testing.expect_value(t, thumbs[1], [4]f32{192, 69, 198, 92})

	// The thumb across travels 128 px while the content scrolls 400.
	uitest.advance(&h, 600)
	drag(&h, {160, 95}, {96, 95})
	uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{200, 300})
}

Overlay_View_App :: struct {
	overlay: ui.Popup,
	modal:   bool,
	scroll:  ui.Scroll_State,
}

// A view 100 by 80 over ten rows of 20 px, in an open menu or an open modal.
overlay_view_build :: proc(cx: ^ui.Context, s: ^Overlay_View_App) {
	rows :: proc(cx: ^ui.Context, s: ^Overlay_View_App) {
		if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(100), h = ui.px(80), dir = .Column}) {
			ui.set_accessible_name(cx, "Rows")
			for i in 0 ..< 10 {
				if ui.div(cx, {w = ui.grow(), h = ui.px(20)}, id = i) {}
			}
		}
	}
	if s.modal {
		if ui.modal(cx, &s.overlay, ui.Float_Window_Top_Center{}, style = {pad = ui.pad_all(4)}) {rows(cx, s)}
	} else if ui.context_menu(cx, &s.overlay, ui.Float_At_Point{ui.popup_anchor(s.overlay)}, {pad = ui.pad_all(4)}) {rows(cx, s)}
}

// The second scroll lands 2 px left of the view, on the padding of the menu or
// the dialog that holds it. That box blocks the pointer, but it is painted
// below the view, so the run of scrolls stays with the view.
@(test)
a_scroll_view_scrolls_inside_a_menu_and_a_modal :: proc(t: ^testing.T) {
	for modal in ([2]bool{false, true}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}})
		defer uitest.destroy(&h)
		s := Overlay_View_App {
			overlay = ui.Popup_Open{anchor = {10, 10}},
			modal   = modal,
		}
		uitest.run(&h, &s, overlay_view_build)
		view, found := uitest.find(&h, {role = .Scroll_View})
		if !testing.expectf(t, found, "modal=%v: the overlay holds the view", modal) {return}
		testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 120})

		uitest.scroll(&h, view.rect.min + {1, 16}, {0, 20})
		uitest.run(&h, &s, overlay_view_build)
		testing.expectf(t, s.scroll.offset == {0, 20}, "modal=%v: the first scroll moves the view to 20, not %v", modal, s.scroll.offset.y)
		uitest.scroll(&h, view.rect.min + {-2, 16}, {0, 20})
		uitest.run(&h, &s, overlay_view_build)
		testing.expectf(t, s.scroll.offset == {0, 40}, "modal=%v: the second scroll of the run moves the view to 40, not %v", modal, s.scroll.offset.y)
	}
}

Strip_App :: struct {
	active: int,
}

// A strip 200 px wide over five tabs of 100 px.
strip_build :: proc(cx: ^ui.Context, s: ^Strip_App) {
	if ui.tab_bar(cx, {w = ui.px(200), h = ui.px(30)}) {
		for i in 0 ..< 5 {
			tab: ui.Signal
			if ui.tab(cx, fmt.tprintf("Tab %d", i), i == s.active, &tab, {w = ui.px(100), h = ui.grow()}, id = i) {}
			if tab.clicked {s.active = i}
		}
	}
}

// The last tab spans 400 to 500 of the strip, so the strip scrolls 300 to
// show it. A vertical wheel moves a row of tabs sideways.
@(test)
a_tab_strip_still_reveals_its_selection :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Strip_App{active = 4}
	uitest.run(&h, &s, strip_build)
	expect_boxes(t, rects_of(&h, .Tab)[4:], {{100, 0, 100, 30}})

	uitest.scroll(&h, {100, 15}, {0, -100})
	uitest.run(&h, &s, strip_build)
	expect_boxes(t, rects_of(&h, .Tab)[3:4], {{100, 0, 100, 30}})
}

Strip_In_View_App :: struct {
	scroll: ui.Scroll_State,
}

// A view 200 by 100 holds the strip of strip_build, which can scroll 300
// sideways, and under it a box 200 px tall, so the view can scroll 130 down.
strip_in_view_build :: proc(cx: ^ui.Context, s: ^Strip_In_View_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		if ui.tab_bar(cx, {w = ui.px(200), h = ui.px(30)}) {
			for i in 0 ..< 5 {
				tab: ui.Signal
				if ui.tab(cx, fmt.tprintf("Tab %d", i), i == 0, &tab, {w = ui.px(100), h = ui.grow()}, id = i) {}
			}
		}
		if ui.div(cx, {w = ui.grow(), h = ui.px(200)}) {}
	}
}

// A row of tabs moves sideways by the vertical wheel, so it takes that wheel
// from the view around it for as long as it can still move that way. A run
// that starts with the strip at its end goes to the view.
@(test)
a_row_of_tabs_in_a_view_takes_the_vertical_wheel_while_it_can_move :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Strip_In_View_App
	uitest.run(&h, &s, strip_in_view_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 130})

	uitest.scroll(&h, {100, 15}, {0, 50})
	uitest.run(&h, &s, strip_in_view_build)
	expect_boxes(t, rects_of(&h, .Tab)[:1], {{-50, 0, 100, 30}})
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 0})

	uitest.scroll(&h, {100, 15}, {0, 10_000})
	uitest.run(&h, &s, strip_in_view_build)
	expect_boxes(t, rects_of(&h, .Tab)[:1], {{-300, 0, 100, 30}})
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 0})

	uitest.advance(&h, 600)
	uitest.scroll(&h, {100, 15}, {0, 50})
	uitest.run(&h, &s, strip_in_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 50})
	expect_boxes(t, rects_of(&h, .Tab)[:1], {{-300, -50, 100, 30}})
}

// The view scrolls up and down only. An offset the application writes
// sideways is not one the view can show, so it goes back to zero like any
// offset outside the content, and the rows stay where they are across.
@(test)
an_offset_on_an_axis_the_view_does_not_scroll_goes_back_to_zero :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(10)
	s.scroll.offset = {50, 20}
	uitest.run(&h, &s, view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 20})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 300})
	expect_boxes(t, rects_of(&h, .Group)[:1], {{0, -20, 200, 40}})
}

Overflow_App :: struct {
	scroll: ui.Scroll_State,
	clip:   bool,
}

// A view 100 by 100 holds one child 40 px tall, which holds a box 400 px
// tall.
overflow_build :: proc(cx: ^ui.Context, s: ^Overflow_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(100), h = ui.px(100), dir = .Column}) {
		ui.set_accessible_name(cx, "Tall box")
		if ui.div(cx, {w = ui.grow(), h = ui.px(40), clip = s.clip}) {
			if ui.div(cx, {w = ui.px(10), h = ui.px(400)}) {}
		}
	}
}

// The view scrolls what it shows. The tall box shows past its parent's 40 px,
// unless that parent clips it.
@(test)
a_child_that_overflows_its_own_size_counts_in_the_view_around_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Overflow_App
	uitest.run(&h, &s, overflow_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 300})

	s.clip = true
	uitest.run(&h, &s, overflow_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 0})
}

Offset_Label_App :: struct {
	scroll: ui.Scroll_State,
}

// A view 100 px tall over 110 px, and under it a label of the offset.
offset_label_build :: proc(cx: ^ui.Context, s: ^Offset_Label_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(100), h = ui.px(100), dir = .Column}) {
		ui.set_accessible_name(cx, "Tall box")
		if ui.div(cx, {w = ui.grow(), h = ui.px(110)}) {}
	}
	ui.label(cx, fmt.tprintf("%.2f", s.scroll.offset.y))
}

// The view rests at its end, 10. An offset the application writes a quarter
// of a pixel past it is a correction too small to see, and still one the
// label must show: the frame is built again, and the build that is shown and
// the one the settle check adds read the same offset.
@(test)
a_clamp_smaller_than_half_a_pixel_reaches_the_application :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Offset_Label_App
	ui.scroll_to_end(&s.scroll)
	uitest.run(&h, &s, offset_label_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 10})

	s.scroll.offset.y = 10.25
	r := uitest.run(&h, &s, offset_label_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 10})
	label, _ := uitest.find(&h, {role = .Label})
	testing.expect_value(t, label.text, "10.00")
	testing.expect_value(t, len(r.findings), 0)
	testing.expect(t, !r.next.asap)
}

Padded_App :: struct {
	scroll: ui.Scroll_State,
	reveal: int, // a row to scroll into view once; -1 = none
}

// A view 200 by 100 with 10 px of padding over ten rows of 40 px.
padded_build :: proc(cx: ^ui.Context, s: ^Padded_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column, pad = ui.pad_all(10)}) {
		ui.set_accessible_name(cx, "Rows")
		for i in 0 ..< 10 {
			if ui.div(cx, {w = ui.grow(), h = ui.px(40)}, id = i) {
				if i == s.reveal {
					ui.scroll_into_view(cx)
					s.reveal = -1
				}
			}
		}
	}
}

// The padding scrolls with the rows: 10 + 400 + 10 px in a view of 100. A
// revealed row comes to lie inside the padding: row 7 spans 290 to 330, and
// its end goes 10 px above the view's bottom edge.
@(test)
a_view_scrolls_its_padding_and_reveals_a_box_inside_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Padded_App{reveal = -1}
	uitest.run(&h, &s, padded_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 320})
	expect_boxes(t, rects_of(&h, .Group)[:1], {{10, 10, 180, 40}})

	s.reveal = 7
	uitest.run(&h, &s, padded_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 240})
	expect_boxes(t, rects_of(&h, .Group)[7:8], {{10, 50, 180, 40}})

	ui.scroll_to_end(&s.scroll)
	uitest.run(&h, &s, padded_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 320})
	expect_boxes(t, rects_of(&h, .Group)[9:], {{10, 50, 180, 40}})
}

Pinned_View_App :: struct {
	scroll: ui.Scroll_State,
	rows:   int,
}

// A view 200 by 100 over rows of 40 px, with a panel 400 px tall pinned at
// its top right corner. A box inside the panel asks to be revealed in every
// frame.
pinned_view_build :: proc(cx: ^ui.Context, s: ^Pinned_View_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		ui.set_accessible_name(cx, "Rows")
		for i in 0 ..< s.rows {
			if ui.div(cx, {w = ui.grow(), h = ui.px(40)}, id = i) {}
		}
		if ui.div(cx, {w = ui.px(20), h = ui.px(400), float = ui.Float_Pin{top = 0, right = 0}}) {
			if ui.div(cx, {w = ui.px(20), h = ui.px(20)}) {ui.scroll_into_view(cx)}
		}
	}
}

// A floating box is not part of what its view scrolls: the panel adds nothing
// to the two rows, which fit, and the box inside it does not pull ten rows
// back to the start.
@(test)
a_floating_child_takes_no_part_in_what_a_view_scrolls :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Pinned_View_App{rows = 2}
	uitest.run(&h, &s, pinned_view_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 0})

	s.rows = 10
	s.scroll.offset = {0, 100}
	uitest.run(&h, &s, pinned_view_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{0, 300})
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 100})
	// The rows are the first ten Group boxes. The panel stays at the view's corner.
	groups := rects_of(&h, .Group)
	if !testing.expect_value(t, len(groups), 12) {return}
	expect_boxes(t, groups[:1], {{0, -100, 200, 40}})
	expect_boxes(t, groups[10:], {{180, 0, 20, 400}, {180, 0, 20, 20}})
}

Spread_App :: struct {
	scroll: ui.Scroll_State,
	rows:   int,
}

// A view 100 by 100 that centers its rows both ways. Each row is 20 px tall,
// and row 0 is 300 px wide.
spread_build :: proc(cx: ^ui.Context, s: ^Spread_App) {
	if ui.scroll_view(cx, &s.scroll, {.X, .Y}, {w = ui.px(100), h = ui.px(100), dir = .Column, justify = .Center, align = .Center}) {
		ui.set_accessible_name(cx, "Rows")
		for i in 0 ..< s.rows {
			if ui.div(cx, {w = ui.px(300 if i == 0 else 40), h = ui.px(20)}, id = i) {}
		}
	}
}

// Space that is left over is spread as in any box: three rows are 60 px, so
// they start 20 px down, and a row 40 px wide starts 30 px in. Content that
// overflows starts at the view's corner, where an offset of zero shows its
// start: a plain box would start ten rows 50 px above its top and the wide
// row 100 px left of it.
@(test)
a_view_centers_only_the_space_that_is_left_over :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Spread_App{rows = 3}
	uitest.run(&h, &s, spread_build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 20, 300, 20}, {30, 40, 40, 20}, {30, 60, 40, 20}})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{200, 0})

	s.rows = 10
	uitest.run(&h, &s, spread_build)
	expect_boxes(t, rects_of(&h, .Group)[:2], {{0, 0, 300, 20}, {30, 20, 40, 20}})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{200, 100})
}

// A view 100 by 100 that scrolls both ways. Its first row grows across it
// around a box 300 px wide, and its second around a box 10 px wide.
@(test)
across_a_scrolling_axis_a_growing_child_is_at_least_as_wide_as_the_view :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, s: ^View_App) {
		if ui.scroll_view(cx, &s.scroll, {.X, .Y}, {w = ui.px(100), h = ui.px(100), dir = .Column}) {
			ui.set_accessible_name(cx, "Rows")
			for width, i in ([2]f32{300, 10}) {
				if ui.div(cx, {w = ui.grow()}, id = i) {
					if ui.div(cx, {w = ui.px(width), h = ui.px(20)}) {}
				}
			}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: View_App
	uitest.run(&h, &s, build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 300, 20}, {0, 0, 300, 20}, {0, 20, 100, 20}, {0, 20, 10, 20}})
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{200, 0})
}

Late_Below_App :: struct {
	scroll: ui.Scroll_State,
	anchor: ui.Id, // of the box built last, as the last build saw it
}

// The red box goes under an anchor that is built after it, inside a scroll
// view that layout reaches later. The anchor sits 10 px inside that view.
late_below_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Late_Below_App)(user)
	if ui.div(cx, {w = ui.px(100), h = ui.px(30)}) {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = RED, float = ui.Float_Below{s.anchor}}) {}
	}
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(100), h = ui.px(40), pad = ui.pad_all(10)}) {
		ui.set_accessible_name(cx, "Anchor")
		if ui.div(cx, {w = ui.px(60), h = ui.px(20)}) {s.anchor = ui.interact(cx, {.Hover}).id}
	}
}

// Layout measures the boxes inside a scroll view from their parent's corner
// first, and puts every rect into the window afterwards, parents first. When
// the red box is placed, its anchor's rect is still the one measured from the
// view: (10, 10) to (70, 30), which is nowhere in the window. So the red box
// goes to the window's corner, as Float_Below says, and not under that rect
// at (10, 30).
@(test)
a_box_below_an_anchor_that_is_laid_out_later_goes_to_the_windows_corner :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s: Late_Below_App
	// The first frame learns the anchor's Id.
	ui.frame(&d.cx, {size = {200, 100}, scale = 1}, late_below_build, &s)
	r := ui.frame(&d.cx, {time_ns = 16_000_000, size = {200, 100}, scale = 1}, late_below_build, &s)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok := r.findings[0].(ui.Unanchored_Float)
	testing.expect(t, ok)
	testing.expect_value(t, finding.reason, ui.Unanchored_Reason.Laid_Out_Later)
	if !testing.expect_value(t, len(r.draw.instances), 1) {return}
	testing.expect_value(t, r.draw.instances[0].rect, [4]f32{0, 0, 40, 20})
}

Sibling_In_View_App :: struct {
	scroll: ui.Scroll_State,
	anchor: ui.Id, // of the box built last, as the last build saw it
}

// A view 200 by 100, scrolled by 10 px over a box 300 px tall. In that box
// the red box is built before the anchor it goes under, which sits 30 px
// inside it.
sibling_in_view_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Sibling_In_View_App)(user)
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		ui.set_accessible_name(cx, "Tall box")
		if ui.div(cx, {w = ui.grow(), h = ui.px(300), pad = ui.pad_all(30)}) {
			if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = RED, float = ui.Float_Beside{anchor = s.anchor, side = .Bottom}}) {}
			if ui.div(cx, {w = ui.px(60), h = ui.px(20)}) {s.anchor = ui.interact(cx, {.Hover}).id}
		}
	}
}

// Inside a scroll view too, a box gives its children in the flow their rects
// in the window before layout reaches any of them. So the red box finds its
// anchor where the scrolled view shows it, at y = 20 to 40, and goes under it.
@(test)
a_box_inside_a_view_is_placed_by_a_sibling_that_is_built_after_it :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s := Sibling_In_View_App{scroll = {offset = {0, 10}}}
	ui.frame(&d.cx, {size = {200, 100}, scale = 1}, sibling_in_view_build, &s)
	r := ui.frame(&d.cx, {time_ns = 16_000_000, size = {200, 100}, scale = 1}, sibling_in_view_build, &s)
	testing.expect_value(t, len(r.findings), 0)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 10})
	if !testing.expect_value(t, len(r.draw.instances), 1) {return}
	testing.expect_value(t, r.draw.instances[0].rect, [4]f32{30, 40, 70, 60})
}

PICTURE_THUMB_COLOR :: draw.Color{250, 200, 0, 255}

Picture_App :: struct {
	scroll: ui.Scroll_State,
}

// A view 80 by 40 at (20, 20), over four rows of 20 px: red, green, blue, and
// white. Its thumb is 6 px wide, 2 px inside the right edge: x = 92 to 98.
picture_build :: proc(cx: ^ui.Context, s: ^Picture_App) {
	if ui.div(cx, {pad = ui.pad_all(20)}) {
		bars := ui.Scrollbars{y = {thickness = 6, min_length = 10, inset = 2, style = {bg = PICTURE_THUMB_COLOR}}}
		if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(80), h = ui.px(40), dir = .Column}, bars = bars) {
			ui.set_accessible_name(cx, "Rows")
			for color, i in ([4]draw.Color{RED, GREEN, BLUE, WHITE}) {
				if ui.div(cx, {w = ui.grow(), h = ui.px(20), bg = color}, id = i) {}
			}
		}
	}
}

@(private = "file")
expect_color :: proc(t: ^testing.T, got, want: draw.Color, what: string, loc := #caller_location) {
	close := true
	for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(want[c])) <= 2}
	testing.expectf(t, close, "%s is %v, expected %v", what, got, want, loc = loc)
}

// The view scrolled by 10 px, as pixels, on the backend and in the reference
// renderer. The window is the theme's background, (59, 65, 77). The red row
// spans y = 10 to 30, the green one 30 to 50, and the blue one 50 to 70, and
// the view shows y = 20 to 60 of them. The thumb is 40 * 40 / 80 = 20 px
// long and 5 px down its track: y = 25 to 45.
@(test)
a_scrolled_view_clips_its_rows_and_paints_its_thumb_above_them :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {120, 80}})
	defer uitest.destroy(&h)
	s := Picture_App{scroll = {offset = {0, 10}}}
	uitest.run(&h, &s, picture_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 10})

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
		expect_color(t, canvas_pixel(img, 40, 25), RED, "the red row inside the view")
		expect_color(t, canvas_pixel(img, 40, 40), GREEN, "the green row inside the view")
		expect_color(t, canvas_pixel(img, 40, 55), BLUE, "the blue row inside the view")
		expect_color(t, canvas_pixel(img, 40, 15), window, "the window above the view, where the view clips the red row")
		expect_color(t, canvas_pixel(img, 40, 65), window, "the window below the view, where the view clips the blue row")
		expect_color(t, canvas_pixel(img, 95, 27), PICTURE_THUMB_COLOR, "the thumb above the red row")
		expect_color(t, canvas_pixel(img, 95, 40), PICTURE_THUMB_COLOR, "the thumb above the green row")
		expect_color(t, canvas_pixel(img, 95, 50), BLUE, "the blue row under the thumb's track, past the thumb")
		expect_color(t, canvas_pixel(img, 99, 40), GREEN, "the green row between the thumb and the view's edge")
	}
}

// The first scroll is the vertical one of the test above, which moves the
// outer view by 30, so the inner view spans y = -30 to 30 and (100, 10) is
// inside it. A wheel notch with Shift held is a sideways scroll: the inner
// view takes it, and the outer one stays where it is.
@(test)
shift_turns_a_wheel_notch_sideways :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Nested_Views_App
	uitest.run(&h, &s, sideways_build)
	uitest.scroll(&h, {100, 30}, {0, 30})
	uitest.run(&h, &s, sideways_build)
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 30})

	uitest.advance(&h, 600)
	uitest.send(&h, ui.Scroll_Event{pos = {100, 10}, delta = {0, 30}, mods = {.Shift}})
	uitest.run(&h, &s, sideways_build)
	testing.expect_value(t, s.inner.offset, ui.Logical{30, 0})
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 30})

	// A touchpad reports both axes itself, so its scroll is not turned.
	uitest.advance(&h, 600)
	uitest.send(&h, ui.Scroll_Event{pos = {100, 10}, delta = {0, 20}, precise = true, mods = {.Shift}})
	uitest.run(&h, &s, sideways_build)
	testing.expect_value(t, s.inner.offset, ui.Logical{30, 0})
	testing.expect_value(t, s.outer.offset, ui.Logical{0, 50})
}

Shift_List_App :: struct {
	list: ui.List_State,
}

// A list 200 by 100 of 100 rows of 20 px.
shift_list_build :: proc(cx: ^ui.Context, s: ^Shift_List_App) {
	if ui.uniform_list(cx, &s.list, 100, row_height = 20, style = {w = ui.px(200), h = ui.px(100)}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
		}
	}
}

// Shift turns the notch sideways for every box it could go to, and a list
// does not scroll sideways. The same notch without Shift moves it two rows.
@(test)
shift_with_the_wheel_does_not_scroll_a_list :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Shift_List_App
	uitest.run(&h, &s, shift_list_build)

	uitest.send(&h, ui.Scroll_Event{pos = {100, 50}, delta = {0, 40}, mods = {.Shift}})
	uitest.run(&h, &s, shift_list_build)
	testing.expect_value(t, s.list.top_row, 0)
	testing.expect_value(t, s.list.top_offset, 0)

	uitest.scroll(&h, {100, 50}, {0, 40})
	uitest.run(&h, &s, shift_list_build)
	testing.expect_value(t, s.list.top_row, 2)
}

Wide_List_App :: struct {
	scroll: ui.Scroll_State,
	list:   ui.List_State,
}

// A view 200 by 100 that scrolls sideways over a list 600 px wide of 100 rows
// of 20 px.
wide_list_build :: proc(cx: ^ui.Context, s: ^Wide_List_App) {
	if ui.scroll_view(cx, &s.scroll, {.X}, {w = ui.px(200), h = ui.px(100)}) {
		if ui.uniform_list(cx, &s.list, 100, row_height = 20, style = {w = ui.px(600), h = ui.px(100)}) {
			for row in s.list.visible.first ..< s.list.visible.end {
				if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
			}
		}
	}
}

// The notch that Shift turned sideways goes to the box that can move that
// way: the view around the list. The next run, a plain notch, is the list's.
@(test)
shift_with_the_wheel_over_a_list_scrolls_the_sideways_view_around_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Wide_List_App
	uitest.run(&h, &s, wide_list_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{400, 0})

	uitest.send(&h, ui.Scroll_Event{pos = {100, 50}, delta = {0, 40}, mods = {.Shift}})
	uitest.run(&h, &s, wide_list_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{40, 0})
	testing.expect_value(t, s.list.top_row, 0)

	uitest.advance(&h, 600)
	uitest.scroll(&h, {100, 50}, {0, 40})
	uitest.run(&h, &s, wide_list_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{40, 0})
	testing.expect_value(t, s.list.top_row, 2)
}

// The view of wide_build can scroll 400 across and 300 down. The run begins
// downward, so it holds to that axis, and the 5 px across of its second
// scroll are dropped. Its third leads across by more than 1.9 times and is
// longer than 6 px, so the run turns and keeps only that part.
@(test)
a_run_over_a_two_way_view_holds_to_its_first_axis :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Wide_App
	uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.max_offset, ui.Logical{400, 300})

	uitest.send(&h, ui.Scroll_Event{pos = {100, 50}, delta = {0, 20}, precise = true})
	uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 20})

	uitest.send(&h, ui.Scroll_Event{pos = {100, 50}, delta = {5, 20}, precise = true})
	uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 40})

	uitest.send(&h, ui.Scroll_Event{pos = {100, 50}, delta = {40, 2}, precise = true})
	uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{40, 40})

	// The next run picks its own axis. Its scroll is too short to turn a run
	// that held across, so it shows that this one began downward.
	uitest.advance(&h, 600)
	uitest.send(&h, ui.Scroll_Event{pos = {100, 50}, delta = {3, 5}, precise = true})
	uitest.run(&h, &s, wide_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{40, 45})
}

// The rows of view_build are no tab stops, so the view is one. An arrow key
// moves it by a line of 40 px, and a page key by its 100 px less one line.
@(test)
a_view_with_no_tab_stop_inside_is_one_and_scrolls_by_key :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_view_app(10)
	uitest.run(&h, &s, view_build)

	uitest.key(&h, "tab")
	uitest.run(&h, &s, view_build)
	view, _ := uitest.find(&h, {role = .Scroll_View})
	testing.expect(t, view.focused, "Tab reaches the view")
	testing.expect_value(t, view.name, "Rows")

	for step in ([?]struct{key: string, want: ui.Logical}{
		{"down", {0, 40}}, {"pagedown", {0, 100}}, {"end", {0, 300}},
		{"pageup", {0, 240}}, {"up", {0, 200}}, {"home", {0, 0}},
	}) {
		uitest.key(&h, step.key)
		uitest.run(&h, &s, view_build)
		testing.expectf(t, s.scroll.offset == step.want, "%s moves the view to %v, not %v", step.key, step.want, s.scroll.offset)
	}
}

// The view of wide_build scrolls both ways and holds no tab stop, so Tab
// reaches it and each arrow key moves it 40 px along its own axis. The view
// of view_build scrolls up and down only, and does nothing with a sideways
// key.
@(test)
the_arrow_keys_scroll_a_focused_view_along_the_axes_it_scrolls :: proc(t: ^testing.T) {
	{
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}})
		defer uitest.destroy(&h)
		s: Wide_App
		uitest.run(&h, &s, wide_build)
		uitest.key(&h, "tab")
		for step in ([?]struct{key: string, want: ui.Logical}{{"right", {40, 0}}, {"down", {40, 40}}, {"left", {0, 40}}, {"up", {0, 0}}}) {
			uitest.key(&h, step.key)
			uitest.run(&h, &s, wide_build)
			testing.expectf(t, s.scroll.offset == step.want, "%s moves the view to %v, not %v", step.key, step.want, s.scroll.offset)
		}
	}
	{
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}})
		defer uitest.destroy(&h)
		s := new_view_app(10)
		uitest.run(&h, &s, view_build)
		uitest.key(&h, "tab")
		for step in ([?]struct{key: string, want: ui.Logical}{{"right", {0, 0}}, {"down", {0, 40}}, {"left", {0, 40}}}) {
			uitest.key(&h, step.key)
			uitest.run(&h, &s, view_build)
			testing.expectf(t, s.scroll.offset == step.want, "%s leaves the view at %v, not %v", step.key, step.want, s.scroll.offset)
		}
	}
}

Buttons_App :: struct {
	scroll: ui.Scroll_State,
}

// A view 200 by 100 over ten buttons of 40 px, "Row 0" to "Row 9".
buttons_build :: proc(cx: ^ui.Context, s: ^Buttons_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		for i in 0 ..< 10 {
			row: ui.Signal
			if ui.button(cx, fmt.tprintf("Row %d", i), &row, {w = ui.grow(), h = ui.px(40)}, id = i) {}
		}
	}
}

// Tab goes from button to button, and the view shows each one it reaches.
// Rows 0 and 1 are in view. Row 2 spans 80 to 120 of the content and row 3
// spans 120 to 160: each comes to lie at the view's bottom edge.
@(test)
tab_scrolls_the_focused_control_into_view :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Buttons_App
	uitest.run(&h, &s, buttons_build)

	for want, presses in ([4]f32{0, 0, 20, 60}) {
		uitest.key(&h, "tab")
		uitest.run(&h, &s, buttons_build)
		testing.expectf(t, s.scroll.offset == {0, want}, "Tab %d leaves the view at %v, not at %v", presses + 1, s.scroll.offset.y, want)
	}
	row, _ := uitest.find(&h, {role = .Button, name = "Row 3"})
	testing.expect(t, row.focused)
	testing.expect_value(t, row.rect, ui.Rect{{0, 60}, {200, 100}})

	// The view holds tab stops, so it is none itself.
	for i in 4 ..= 8 {
		uitest.key(&h, "tab")
		uitest.run(&h, &s, buttons_build)
		row, _ = uitest.find(&h, {role = .Button, name = fmt.tprintf("Row %d", i)})
		testing.expectf(t, row.focused, "Tab reaches Row %d", i)
		view, _ := uitest.find(&h, {role = .Scroll_View})
		testing.expect(t, !view.focused, "Tab never reaches the view")
	}
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 260})

	// Back up: row 7 is in view, and row 6, at 240, comes to the top edge.
	uitest.key(&h, "shift-tab")
	uitest.run(&h, &s, buttons_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 260})
	uitest.key(&h, "shift-tab")
	uitest.run(&h, &s, buttons_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 240})
}

List_In_View_App :: struct {
	scroll: ui.Scroll_State,
	list:   ui.List_State,
}

// A view 200 by 100 over a box of 60 px and a list 80 px tall of 100 rows of
// 20 px. The view has no name.
list_in_view_build :: proc(cx: ^ui.Context, s: ^List_In_View_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		if ui.div(cx, {w = ui.grow(), h = ui.px(60)}) {}
		if ui.uniform_list(cx, &s.list, 100, row_height = 20, style = {w = ui.grow(), h = ui.px(80)}) {
			for row in s.list.visible.first ..< s.list.visible.end {
				if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
			}
		}
	}
}

// The list is a tab stop, so the view around it is none: Tab goes to the list
// and, since that is the only stop, to the list again. The list spans 60 to
// 140 of the content, and the view shows the box that focus moved to. The
// keys of the focused list are the list's: Down selects its next row and
// scrolls nothing.
@(test)
a_view_with_a_list_inside_is_no_tab_stop :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: List_In_View_App
	uitest.run(&h, &s, list_in_view_build)

	for _ in 0 ..< 2 {
		uitest.key(&h, "tab")
		uitest.run(&h, &s, list_in_view_build)
		view, _ := uitest.find(&h, {role = .Scroll_View})
		list, _ := uitest.find(&h, {role = .List})
		testing.expect(t, list.focused, "Tab reaches the list")
		testing.expect(t, !view.focused, "Tab never reaches the view")
	}
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 40})

	uitest.key(&h, "down")
	uitest.run(&h, &s, list_in_view_build)
	testing.expect_value(t, s.list.selected, 1)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 40})
}

Choice_View_App :: struct {
	scroll: ui.Scroll_State,
	choice: int,
}

// A view 200 by 100 over a radio group of ten options of 40 px, "Row 0" to
// "Row 9".
choice_view_build :: proc(cx: ^ui.Context, s: ^Choice_View_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		if ui.radio_group(cx, "Rows", &s.choice, {w = ui.grow(), dir = .Column}) {
			for i in 0 ..< 10 {
				row: ui.Signal
				if ui.radio_option(cx, fmt.tprintf("Row %d", i), i, &row, {w = ui.grow(), h = ui.px(40)}) {}
			}
		}
	}
}

// An arrow key in a radio group does not move focus itself: the group asks
// for focus on its next option, at the priority of the keyboard. That request
// is answered like Tab. Row 7 spans 280 to 320 of the content, so the view
// goes to 220 and shows it at its bottom edge.
@(test)
focus_that_a_request_of_the_keyboard_moves_is_scrolled_into_view :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Choice_View_App{choice = 6}
	uitest.run(&h, &s, choice_view_build)

	// Tab enters the group at its chosen option, row 6, at 240 to 280.
	uitest.key(&h, "tab")
	uitest.run(&h, &s, choice_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 180})

	// The view shows the focused box once. The wheel takes it away again, and
	// a frame with no input leaves it there.
	uitest.scroll(&h, {100, 50}, {0, -180})
	uitest.run(&h, &s, choice_view_build)
	uitest.run(&h, &s, choice_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 0})

	// The frame that takes the key shows row 7 in view.
	uitest.send(&h, ui.Key_Event{key = .Down, down = true})
	uitest.run(&h, &s, choice_view_build)
	testing.expect_value(t, s.choice, 7)
	row, _ := uitest.find(&h, {role = .Radio, name = "Row 7"})
	testing.expect(t, row.focused)
	testing.expect_value(t, row.rect, ui.Rect{{0, 60}, {200, 100}})

	// The request is answered after the first build of that frame, so its
	// second and last build is the one that scrolls. The application's state
	// has the offset in the frame after, which that frame asks for.
	uitest.send(&h, ui.Key_Event{key = .Down})
	r := uitest.run(&h, &s, choice_view_build)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 220})
	testing.expect(t, !r.next.asap)

	// A press moves focus without showing its look, and scrolls nothing. Row
	// 5 spans 200 to 240, so its lower half shows at the view's top edge.
	uitest.click_at(&h, {100, 10})
	uitest.run(&h, &s, choice_view_build)
	row, _ = uitest.find(&h, {role = .Radio, name = "Row 5"})
	testing.expect(t, row.focused)
	testing.expect_value(t, row.rect, ui.Rect{{0, -20}, {200, 20}})
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 220})
}

Dialog_View_App :: struct {
	dialog: ui.Popup,
	scroll: ui.Scroll_State,
}

// A dialog holds the view of buttons_build. The button that opens it is built
// after it.
dialog_view_build :: proc(cx: ^ui.Context, s: ^Dialog_View_App) {
	if ui.modal(cx, &s.dialog, ui.Float_Window_Top_Center{}) {
		ui.set_accessible_name(cx, "Rows")
		if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
			for i in 0 ..< 10 {
				row: ui.Signal
				if ui.button(cx, fmt.tprintf("Row %d", i), &row, {w = ui.grow(), h = ui.px(40)}, id = i) {}
			}
		}
	}
	open: ui.Signal
	if ui.button(cx, "Open", &open) {ui.label(cx, "Open")}
	if open.clicked {ui.popup_open(cx, &s.dialog)}
}

// A dialog that opens gives focus to its first control, and the view shows
// it: the view was left at its end, 300, and goes back to its start. The
// dialog is 200 by 100, so it sits at (100, 40) in the window.
//
// The dialog is built before the button that opens it, so it is first built
// in the second build of the frame of the press, which is that frame's last.
// The focus it asks for moves after that build, and the next frame scrolls.
@(test)
a_dialog_that_opens_shows_the_control_it_focuses :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Dialog_View_App{scroll = {offset = {0, 300}}}
	uitest.run(&h, &s, dialog_view_build)

	uitest.key(&h, "tab")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, dialog_view_build)
	testing.expect(t, ui.popup_is_open(s.dialog))
	row, _ := uitest.find(&h, {role = .Button, name = "Row 0"})
	testing.expect(t, row.focused, "the dialog focuses its first button")
	testing.expect_value(t, row.rect, ui.Rect{{100, 40}, {300, 80}})
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 0})
}

Pinned_Button_App :: struct {
	scroll: ui.Scroll_State,
	reveal: int, // a row to scroll into view once; -1 = none
}

// A view 200 by 100 over ten rows of 40 px. A panel pinned at its top right
// corner holds the window's only button.
pinned_button_build :: proc(cx: ^ui.Context, s: ^Pinned_Button_App) {
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		for i in 0 ..< 10 {
			if ui.div(cx, {w = ui.grow(), h = ui.px(40)}, id = i) {
				if i == s.reveal {
					ui.scroll_into_view(cx)
					s.reveal = -1
				}
			}
		}
		if ui.div(cx, {w = ui.px(60), h = ui.px(30), float = ui.Float_Pin{top = 0, right = 0}}) {
			pin: ui.Signal
			if ui.button(cx, "Pin", &pin, {w = ui.grow(), h = ui.grow()}) {}
		}
	}
}

// The panel floats, so it is no part of what the view scrolls, and focus on
// the button inside it asks nothing of the view. Row 7 asks in the same frame
// and is built before the button: it is the box the view shows.
@(test)
keyboard_focus_inside_a_floating_box_asks_nothing_of_the_view_around_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Pinned_Button_App{reveal = -1}
	uitest.run(&h, &s, pinned_button_build)

	s.reveal = 7
	uitest.key(&h, "tab")
	uitest.run(&h, &s, pinned_button_build)
	pin, _ := uitest.find(&h, {role = .Button, name = "Pin"})
	testing.expect(t, pin.focused)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 220})
	expect_boxes(t, rects_of(&h, .Group)[7:8], {{0, 60, 200, 40}})
}

// The strip of strip_build shows its last tab, which is the chosen one, and
// the wheel takes it back to its start. Tab enters a strip at its chosen tab,
// and the strip shows the box that focus moved to: it scrolls 300 again.
@(test)
tab_into_a_strip_scrolls_its_focused_tab_into_view :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Strip_App{active = 4}
	uitest.run(&h, &s, strip_build)
	uitest.scroll(&h, {100, 15}, {0, -300})
	uitest.run(&h, &s, strip_build)
	expect_boxes(t, rects_of(&h, .Tab)[4:], {{400, 0, 100, 30}})

	uitest.key(&h, "tab")
	uitest.run(&h, &s, strip_build)
	last, _ := uitest.find(&h, {role = .Tab, name = "Tab 4"})
	testing.expect(t, last.focused)
	testing.expect_value(t, last.rect, ui.Rect{{100, 0}, {200, 30}})
}

Unnamed_View_App :: struct {
	scroll: ui.Scroll_State,
	button: bool, // whether the view holds a button
}

// A view 100 by 100 with no name, over a plain box or over a button.
unnamed_view_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Unnamed_View_App)(user)
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(100), h = ui.px(100), dir = .Column}) {
		if s.button {
			row: ui.Signal
			if ui.button(cx, "Row", &row, {w = ui.grow(), h = ui.px(40)}) {}
		} else if ui.div(cx, {w = ui.grow(), h = ui.px(40)}) {}
	}
}

// A view that is a tab stop is announced by its name, like every control the
// keyboard reaches. A view that holds a tab stop is none, and needs no name.
@(test)
a_view_that_is_a_tab_stop_without_a_name_is_a_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s: Unnamed_View_App
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, unnamed_view_build, &s)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok := r.findings[0].(ui.Unnamed_Control)
	testing.expect(t, ok)
	testing.expect_value(t, finding.role, ui.Role.Scroll_View)

	s.button = true
	r = ui.frame(&d.cx, {time_ns = 16_000_000, size = {200, 100}, scale = 1}, unnamed_view_build, &s)
	testing.expect_value(t, len(r.findings), 0)
}

Counted_App :: struct {
	scroll: ui.Scroll_State,
	builds: int, // how often counted_build has run
}

// A view 200 by 100 over ten rows of 40 px.
counted_build :: proc(cx: ^ui.Context, s: ^Counted_App) {
	s.builds += 1
	if ui.scroll_view(cx, &s.scroll, {.Y}, {w = ui.px(200), h = ui.px(100), dir = .Column}) {
		ui.set_accessible_name(cx, "Rows")
		for i in 0 ..< 10 {
			if ui.div(cx, {w = ui.grow(), h = ui.px(40)}, id = i) {}
		}
	}
}

// Layout keeps an offset inside the content as it comes, so the build has
// nothing to take back: the frame is built once, and once more by the settle
// check, which every frame of a test adds.
@(test)
an_offset_written_inside_the_content_settles_in_one_build :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Counted_App
	uitest.run(&h, &s, counted_build)

	s.scroll.offset.y = 120
	before := s.builds
	r := uitest.run(&h, &s, counted_build)
	testing.expect_value(t, s.builds - before, 2)
	testing.expect_value(t, s.scroll.offset, ui.Logical{0, 120})
	testing.expect(t, !r.next.asap)
	expect_boxes(t, rects_of(&h, .Group)[:1], {{0, -120, 200, 40}})
}
