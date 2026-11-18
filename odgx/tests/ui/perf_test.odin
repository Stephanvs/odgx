package ui_test

import "core:fmt"
import "core:log"
import "core:testing"
import "core:time"
import "trellis:ui"

// 100 rows, each a row box, a label, and 98 filled boxes: 10,000 boxes under
// the root and its column.
ten_thousand_boxes :: proc(cx: ^ui.Context, _: rawptr) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow()}) {
		for row in 0 ..< 100 {
			if ui.div(cx, {h = ui.px(8), gap = 1}, id = row) {
				ui.label(cx, fmt.tprint("row", row), {text_size = 6, w = ui.px(40)})
				for column in 0 ..< 98 {
					if ui.div(cx, {w = ui.px(11), h = ui.px(6), bg = {u8(column * 2), u8(row * 2), 160, 255}}, id = column) {}
				}
			}
		}
	}
}

@(test)
a_frame_of_ten_thousand_boxes :: proc(t: ^testing.T) {
	for checks in ([2]bool{false, true}) {
		d: Direct
		direct_init(t, &d, {})
		defer direct_destroy(&d)
		d.cx.desc.checks = checks

		input := ui.Frame_Input{size = {1280, 800}, scale = 1}
		r: ui.Frame_Result
		for _ in 0 ..< 3 {r = ui.frame(&d.cx, input, ten_thousand_boxes, nil)}
		rects := 0
		for inst in r.draw.instances {
			if inst.kind == .Rect {rects += 1}
		}
		testing.expect_value(t, rects, 9_800)
		testing.expect_value(t, r.over_limit, ui.Limits_Hit{})

		FRAMES :: 20
		fastest := max(time.Duration)
		start := time.tick_now()
		for _ in 0 ..< FRAMES {
			frame_start := time.tick_now()
			ui.frame(&d.cx, input, ten_thousand_boxes, nil)
			fastest = min(fastest, time.tick_since(frame_start))
			free_all(context.temp_allocator)
		}
		mean := time.tick_since(start) / FRAMES
		log.infof("10,000 boxes, checks %v: mean %v, fastest %v per frame", checks, mean, fastest)
	}
}
