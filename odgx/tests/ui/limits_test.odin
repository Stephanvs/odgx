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

	r := ui.frame(&d.cx, {size = {200, 300}, scale = 1}, twenty_filled_boxes, nil)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Boxes})
	// The root and the column take two of the ten boxes; eight filled boxes fit.
	testing.expect_value(t, len(r.draw.instances), 8)
	testing.expect_value(t, r.draw.size_px, [2]i32{200, 300})
	testing.expect(t, r.present, "a frame over a limit is still a frame to show")
	testing.expect_value(t, len(r.findings), 0)
}
