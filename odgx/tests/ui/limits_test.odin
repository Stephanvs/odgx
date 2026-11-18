package ui_test

import "core:testing"
import "trellis:text"
import "trellis:ui"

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
	d.theme = ui.theme_one_dark()
	testing.expect_value(t, ui.context_init(&d.cx, {text_system = &d.ts, theme = &d.theme, limits = limits, checks = true}), ui.Error.None)
}

// What a debug build panics with at max_boxes.
BOX_LIMIT_MESSAGE :: "TRELLIS: box limit; use uniform_list for long lists or raise Limits.max_boxes"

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
