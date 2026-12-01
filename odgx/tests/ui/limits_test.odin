package ui_test

import "core:testing"
import "odgx:draw"
import "odgx:text"
import "odgx:ui"
import example_style "odgx:examples"

// A Context driven by hand, without uitest: the tests here need Context_Desc
// fields that the harness does not expose.
Direct :: struct {
	fonts: text.Font_Set,
	ts:    text.System,
	theme: ui.Theme,
	cx:    ui.Context,
}

direct_init :: proc(t: ^testing.T, d: ^Direct, limits: ui.Limits) {
	testing.expect_value(t, text.font_set_load_default(&d.fonts, system_fallbacks = false), text.Error.None)
	testing.expect_value(t, text.system_init(&d.ts, &d.fonts), text.Error.None)
	d.theme = example_style.one_dark()
	testing.expect_value(t, ui.context_init(&d.cx, {text_system = &d.ts, theme = &d.theme, limits = limits, checks = true}), ui.Error.None)
}

// What a debug build panics with at max_boxes.
BOX_LIMIT_MESSAGE :: "ODGX: box limit; use uniform_list for long lists or raise Limits.max_boxes"

direct_destroy :: proc(d: ^Direct) {
	ui.context_destroy(&d.cx)
	text.system_destroy(&d.ts)
	text.font_set_destroy(&d.fonts)
}

twenty_filled_boxes :: proc(cx: ^ui.Context, _: rawptr) {
	if ui.v_flex(cx, {gap = 2}) {
		for i in 0 ..< 20 {
			if ui.div(cx, {w = ui.px(40), h = ui.px(10), bg = {255, 0, 0, 255}}, id = i) {}
		}
	}
}

@(test)
a_build_past_max_boxes_reports_it_and_still_draws_what_fit :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {max_boxes = 10})
	defer direct_destroy(&d)

	// A debug build stops at the limit instead, with a message that names it.
	when ODIN_DEBUG {testing.expect_assert(t, BOX_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {size = {200, 300}, scale = 1}, twenty_filled_boxes, nil)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Boxes})
	// The root and the column take two of the ten boxes; eight filled boxes fit.
	testing.expect_value(t, len(r.draw.instances), 8)
	testing.expect_value(t, r.draw.size_px, [2]i32{200, 300})
	testing.expect(t, r.present, "a frame over a limit is still a frame to show")
	testing.expect_value(t, len(r.findings), 0)
}

// What a debug build panics with when the draw list's clip table is full.
CLIP_LIMIT_MESSAGE :: "ODGX: clip limit; a frame holds 65,535 clips, and each label that overflows its box needs one of its own"

// 33,000 filled labels, each 2 x 1 px, so its text overflows it. A label's
// fill takes the column's clip and its ellipsis the label's own, so the
// frame asks for 66,001 clips.
overflowing_labels :: proc(cx: ^ui.Context, _: rawptr) {
	if ui.v_flex(cx) {
		for _ in 0 ..< 33_000 {ui.label(cx, "abc", {w = ui.px(2), h = ui.px(1), bg = {255, 0, 0, 255}})}
	}
}

@(test)
a_frame_past_the_clip_table_reports_it_and_still_draws_what_fit :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {max_boxes = 40_000, frame_arena_mib = 256})
	defer direct_destroy(&d)

	when ODIN_DEBUG {testing.expect_assert(t, CLIP_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {size = {10, 40_000}, scale = 1}, overflowing_labels, nil)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Clips})
	// The window's clip is the column's, and each label then adds its own and
	// the column's again: 32,767 labels fill the table to one entry short, and
	// the next label's fill takes that entry.
	testing.expect_value(t, len(r.draw.clips), 65_535)
	testing.expect_value(t, len(r.draw.instances), 2 * 32_767 + 1)
	testing.expect(t, r.present, "a frame over a limit is still a frame to show")
}

Hide_App :: struct {
	shown: bool,
}

// The first pass builds twenty labels; the scroll it delivers hides them, so
// the pass after it fits.
hide_on_scroll :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Hide_App)(user)
	if ui.div(cx, {w = ui.px(100), h = ui.px(100)}) {
		scrolled := ui.interact(cx, {.Scroll}).scroll != 0
		if s.shown {
			for _ in 0 ..< 20 {ui.label(cx, "row")}
		}
		if scrolled {s.shown = false}
	}
}

@(test)
a_limit_hit_in_the_first_pass_is_reported_though_the_last_pass_fits :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {max_boxes = 6})
	defer direct_destroy(&d)
	s: Hide_App
	ui.frame(&d.cx, {size = {200, 200}, scale = 1}, hide_on_scroll, &s)

	s.shown = true
	events := []ui.Event{ui.Scroll_Event{pos = {50, 50}, delta = {0, 3}}}
	when ODIN_DEBUG {testing.expect_assert(t, BOX_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {time_ns = 16_000_000, events = events, size = {200, 200}, scale = 1}, hide_on_scroll, &s)
	testing.expect(t, !s.shown)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Boxes})
}

// What a debug build panics with when a transform table is full.
TRANSFORM_LIMIT_MESSAGE :: "ODGX: transform limit; a frame and each canvas hold 65,535 transforms, and a transform that differs from the one before takes one"

Canvases_App :: struct {
	canvases, rects: int,
}

// `canvases` canvases of `rects` rects each, under two transforms that
// alternate, so every rect takes a transform of its own.
alternating_transforms :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Canvases_App)(user)
	if ui.h_flex(cx) {
		for c in 0 ..< s.canvases {
			if ui.canvas(cx, {w = ui.px(10), h = ui.px(10)}, id = c) {
				for i in 0 ..< s.rects {
					ui.draw_rect(cx, {{0, 0}, {1, 1}}, {255, 0, 0, 255}, xf = draw.Xform{scale = 1, offset = {f32(i % 2), 0}})
				}
			}
		}
	}
}

@(test)
a_canvas_past_its_transform_table_reports_it_and_keeps_what_fit :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {frame_arena_mib = 256})
	defer direct_destroy(&d)
	s := Canvases_App{canvases = 1, rects = 70_000}

	when ODIN_DEBUG {testing.expect_assert(t, TRANSFORM_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, alternating_transforms, &s)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Transforms})
	// The canvas's table holds canvas coordinates and the transforms of the
	// first 65,534 rects. Of the 4,466 rects after them, the 2,233 whose
	// transform equals the last one recorded share its entry.
	testing.expect_value(t, len(r.draw.instances), 65_534 + 2_233)
}

Menu_Canvases_App :: struct {
	menu:  ui.Popup,
	app:  Canvases_App,
}

// The canvases of alternating_transforms, in an open context menu.
canvases_in_a_menu :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Menu_Canvases_App)(user)
	if ui.context_menu(cx, &s.menu, ui.Float_At_Point{ui.popup_anchor(s.menu)}, painted_menu()) {alternating_transforms(cx, &s.app)}
}

// A menu fades in from an opacity of 0 in the frame it opens. The second
// canvas fills the draw list's transform table, and what it drew before that
// fades with the menu like everything else in it.
@(test)
what_a_full_table_stopped_in_a_fading_overlay_takes_the_overlays_opacity :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {frame_arena_mib = 256})
	defer direct_destroy(&d)
	s := Menu_Canvases_App {
		menu = ui.Popup_Open{anchor = {10, 10}},
		app  = {canvases = 2, rects = 40_000},
	}

	when ODIN_DEBUG {testing.expect_assert(t, TRANSFORM_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, canvases_in_a_menu, &s)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Transforms})
	visible := 0
	for inst in r.draw.instances {
		if inst.color.a > 0 {visible += 1}
	}
	// The menu's two shadows and its fill, the first canvas's 40,000 rects,
	// each under a transform of its own after the identity, and the 25,534 of
	// the second's that the rest of the table holds.
	testing.expect_value(t, len(r.draw.instances), 3 + 40_000 + 25_534)
	testing.expect_value(t, visible, 0)
}

// What a debug build panics with at max_instances, or when a canvas
// recording runs out of frame arena.
INSTANCE_LIMIT_MESSAGE :: "ODGX: instance limit; raise Limits.max_instances"

Same_Rects_App :: struct {
	rects: int,
}

// The same `rects` rects in every pass.
same_rects :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Same_Rects_App)(user)
	if ui.canvas(cx, {w = ui.px(100), h = ui.px(100)}) {
		for _ in 0 ..< s.rects {ui.draw_rect(cx, {{0, 0}, {1, 1}}, {255, 0, 0, 255})}
	}
}

// An 8 MiB frame arena holds fewer rects in the check's extra pass than in
// the pass before it, because both passes' boxes share the arena. The two
// recordings then differ only where the limit cut them, and over_limit says
// so already: the build is repeatable.
@(test)
a_recording_that_a_limit_cut_short_is_no_unsettled_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {frame_arena_mib = 8})
	defer direct_destroy(&d)
	s := Same_Rects_App{rects = 50_000}

	when ODIN_DEBUG {testing.expect_assert(t, INSTANCE_LIMIT_MESSAGE)}
	for frame in 0 ..< 2 {
		r := ui.frame(&d.cx, {time_ns = i64(frame) * 16_000_000, size = {200, 200}, scale = 1}, same_rects, &s)
		testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Instances})
		testing.expectf(t, len(r.findings) == 0, "frame %d: %v", frame, r.findings)
	}
}

Long_Recording_App :: struct {
	rects:       int,
	xform_every: int, // a transform of its own for every this many rects; 0 = none
}

// A canvas of `rects` rects, and after it 200 green boxes, 4 by 1 px each.
// A new transform is an allocation between two rects, so the recording that
// grows after it cannot grow where it is: it is moved.
boxes_after_a_recording :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Long_Recording_App)(user)
	if ui.v_flex(cx) {
		if ui.canvas(cx, {w = ui.px(100), h = ui.px(100)}) {
			for i in 0 ..< s.rects {
				xf: Maybe(draw.Xform)
				if s.xform_every > 0 {xf = draw.Xform{scale = 1, offset = {f32(i / s.xform_every), 0}}}
				ui.draw_rect(cx, {{0, 0}, {1, 1}}, {255, 0, 0, 255}, xf = xf)
			}
		}
		for i in 0 ..< 200 {
			if ui.div(cx, {w = ui.px(4), h = ui.px(1), bg = {0, 255, 0, 255}}, id = i) {}
		}
	}
}

// A recording stops while an eighth of the frame arena is free. So the boxes
// built after a recording that the arena cannot hold are still laid out and
// painted, in every pass that shares the arena: the 50,000 rects of the first
// pass take more than half of the 8 MiB, and the passes after it find less.
// That holds for a recording that grows where it is, and for one that is
// moved each time it grows, which takes room for both for a moment.
@(test)
a_recording_that_the_arena_cannot_hold_leaves_room_for_the_rest_of_the_frame :: proc(t: ^testing.T) {
	when ODIN_DEBUG {testing.expect_assert(t, INSTANCE_LIMIT_MESSAGE)}
	for xform_every in ([2]int{0, 100}) {
		d: Direct
		direct_init(t, &d, {frame_arena_mib = 8})
		defer direct_destroy(&d)
		s := Long_Recording_App{rects = 50_000, xform_every = xform_every}
		for frame in 0 ..< 3 {
			r := ui.frame(&d.cx, {time_ns = i64(frame) * 16_000_000, size = {200, 400}, scale = 1}, boxes_after_a_recording, &s)
			testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Instances})
			green := 0
			for inst in r.draw.instances {
				if inst.color == (draw.Color{0, 255, 0, 255}) {green += 1}
			}
			testing.expectf(t, green == 200, "a transform every %d rects, frame %d: %d of the 200 boxes built after the canvas are painted", xform_every, frame, green)
			testing.expectf(t, len(r.findings) == 0, "frame %d: %v", frame, r.findings)
		}
	}
}

@(test)
a_frame_past_the_draw_lists_transform_table_reports_it_and_draws_what_fit :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {frame_arena_mib = 256})
	defer direct_destroy(&d)
	s := Canvases_App{canvases = 2, rects = 40_000}

	when ODIN_DEBUG {testing.expect_assert(t, TRANSFORM_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, alternating_transforms, &s)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Transforms})
	// The list's table holds 65,535 transforms. The first canvas's first rect
	// draws under the identity at index 0 and its other 39,999 take 39,999
	// more; the second canvas's first 25,535 rects take the rest.
	testing.expect_value(t, len(r.draw.xforms), 65_535)
	testing.expect_value(t, len(r.draw.instances), 40_000 + 25_535)
}
