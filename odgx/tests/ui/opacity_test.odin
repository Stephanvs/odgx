package ui_test

import "core:image"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Faded_Canvas_App :: struct {
	menu:  ui.Popup,
	layer: draw.Retained,
}

// A context menu that holds a canvas: on the left a square recorded this
// frame, on the right a square of the same color from a retained layer.
faded_canvas_build :: proc(cx: ^ui.Context, s: ^Faded_Canvas_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(10)}) {
		opener := test_button(cx, "Open", style = {w = ui.px(120)})
		if opener.right_clicked {ui.popup_open(cx, &s.menu)}
		if ui.context_menu(cx, &s.menu, ui.Float_At_Point{ui.popup_anchor(s.menu)}, painted_menu()) {
			if ui.canvas(cx, {w = ui.px(60), h = ui.px(30)}) {
				ui.draw_rect(cx, {{5, 5}, {25, 25}}, RED)
				ui.draw_retained(cx, s.layer, draw.XFORM_IDENTITY)
			}
		}
	}
}

// The pixel at the center of each square, in both renderers, after both
// renderers were found to agree on the whole frame within 2 per channel.
@(private = "file")
square_pixels :: proc(t: ^testing.T, h: ^uitest.Harness, store: ^draw.Retained_Store, loc := #caller_location) -> (squares: [2][2]draw.Color) {
	canvas, found := uitest.find(h, {role = .Canvas})
	if !testing.expect(t, found, "the menu holds the canvas", loc = loc) {return}
	backend, backend_err := gpu.capture_list(uitest.last_draw(h), store)
	defer delete(backend.pixels)
	reference, reference_err := gpu.reference_render(uitest.last_draw(h), store)
	defer delete(reference.pixels)
	testing.expect_value(t, backend_err, gpu.Error.None, loc = loc)
	testing.expect_value(t, reference_err, gpu.Error.None, loc = loc)
	if len(backend.pixels) != len(reference.pixels) || len(backend.pixels) == 0 {
		testing.expectf(t, false, "the renderers return %d and %d bytes", len(backend.pixels), len(reference.pixels), loc = loc)
		return
	}
	differing := 0
	for i in 0 ..< len(backend.pixels) {
		if abs(int(backend.pixels[i]) - int(reference.pixels[i])) > 2 {differing += 1}
	}
	testing.expectf(t, differing == 0, "%d channels differ by more than 2 between capture_list and reference_render", differing, loc = loc)
	for img, renderer in ([2]image.Image{backend, reference}) {
		for offset, square in ([2]ui.Logical{{15, 15}, {45, 15}}) {
			at := canvas.rect.min + offset
			squares[renderer][square] = canvas_pixel(img, int(at.x), int(at.y))
		}
	}
	return
}

@(private = "file")
expect_color :: proc(t: ^testing.T, got, want: draw.Color, what: string, loc := #caller_location) {
	close := true
	for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(want[c])) <= 2}
	testing.expectf(t, close, "%s is %v, expected %v", what, got, want, loc = loc)
}

// Whatever a box paints is multiplied by the opacity of the overlay it is in,
// whether it comes from this frame's instances or from a retained layer.
@(test)
a_retained_layer_fades_in_with_the_menu_it_is_in :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, err := draw.retained_create(&store, 1)
	testing.expect_value(t, err, draw.Error.None)
	draw.retained_write(&store, layer, 0, {draw.rect_instance({{35, 5}, {55, 25}}, RED)})

	h: uitest.Harness
	fixtures.init(&h, {size = {300, 200}, store = &store})
	defer uitest.destroy(&h)
	s := Faded_Canvas_App{layer = layer}
	uitest.run(&h, &s, faded_canvas_build)
	opener, _ := uitest.find(&h, {role = .Button, name = "Open"})
	uitest.click(&h, opener, .Right)
	uitest.run(&h, &s, faded_canvas_build)

	clear := draw.Color{0x3b, 0x41, 0x4d, 0xff}
	names := [2]string{"the square recorded this frame", "the retained square"}
	opened := square_pixels(t, &h, &store)
	for renderer in opened {
		for color, square in renderer {expect_color(t, color, clear, names[square])}
	}

	// One 60 Hz frame later the menu is 17.5 percent opaque, and so is each
	// square: red at alpha 44 over the menu's fill at alpha 44 over the window.
	uitest.run(&h, &s, faded_canvas_build)
	fading := square_pixels(t, &h, &store)
	for renderer in fading {
		for color, square in renderer {expect_color(t, color, {90, 50, 60, 255}, names[square])}
	}

	uitest.advance(&h, 1000)
	uitest.run(&h, &s, faded_canvas_build)
	shown := square_pixels(t, &h, &store)
	for renderer in shown {
		for color, square in renderer {expect_color(t, color, RED, names[square])}
	}
}
