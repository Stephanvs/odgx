package ui_test

import "core:testing"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"

@(test)
transparent_ink_and_border_override_the_window_defaults :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {w = ui.px(70), h = ui.px(24), border_w = 2, border = ui.Color{}}) {
			ui.label(cx, "Hidden", {text_color = ui.Color{}})
		}
		if ui.v_flex(cx, {w = ui.px(70), h = ui.px(24), border_w = 2}) {
			ui.label(cx, "Visible")
		}
	}
	settings := ui.Theme{colors = {background = {12, 24, 36, 255}, text = {255, 255, 255, 255}, border = {210, 30, 40, 255}}, metrics = {text_base = 14}}
	h: uitest.Harness
	uitest.init(&h, {size = {70, 48}, theme = &settings})
	defer uitest.destroy(&h)
	state: Nothing
	r := uitest.run(&h, &state, build)
	for i := 0; r.next.asap && i < 100; i += 1 {r = uitest.run(&h, &state, build)}
	img, err := gpu.reference_render(r.draw, nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	ink := 0
	for y in 0 ..< 24 {
		for x in 0 ..< 70 {
			if canvas_pixel(img, x, y) != settings.colors.background {
				testing.expectf(t, false, "unexpected paint at (%d, %d)", x, y)
				return
			}
			if canvas_pixel(img, x, y + 24) == settings.colors.text {ink += 1}
		}
	}
	testing.expect(t, ink > 0)
	testing.expect_value(t, canvas_pixel(img, 69, 42), settings.colors.border)
}
