package ui_test

import "core:testing"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"

@(test)
shadow_paint_keeps_the_values_given_when_each_box_was_opened :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		layers := [2]ui.Shadow{
			{offset = {6, 0}, color = {200, 10, 20, 255}},
			{offset = {12, 0}, color = {20, 160, 30, 255}},
		}
		if ui.div(cx, {w = ui.px(4), h = ui.px(4), shadows = layers[:]}) {}
		layers[0].color = {0, 0, 0, 255}
		layers[1].offset = {}
	}
	h: uitest.Harness
	uitest.init(&h, {size = {20, 8}})
	defer uitest.destroy(&h)
	state: Nothing
	frame := uitest.run(&h, &state, build)
	img, err := gpu.reference_render(frame.draw, nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	testing.expect_value(t, canvas_pixel(img, 8, 2), ui.Color{200, 10, 20, 255})
	testing.expect_value(t, canvas_pixel(img, 14, 2), ui.Color{20, 160, 30, 255})
}
