package ui_test

import "core:fmt"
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

Nested_Opacity_App :: struct {
	outer: Maybe(f32),
	layer: draw.Retained,
}

// A column at the opacity the test sets holds a canvas at opacity 0.5. On the
// canvas's left is a red square recorded this frame, on its right a red
// square from a retained layer. The canvas is at (10, 10), so the squares'
// centers are at (25, 25) and (55, 25).
nested_opacity_build :: proc(cx: ^ui.Context, s: ^Nested_Opacity_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(10), opacity = s.outer}) {
		if ui.canvas(cx, {w = ui.px(60), h = ui.px(30), opacity = 0.5}) {
			ui.draw_rect(cx, {{5, 5}, {25, 25}}, RED)
			ui.draw_retained(cx, s.layer, draw.XFORM_IDENTITY)
		}
	}
}

// The opacity of the last frame's one retained draw.
retained_opacity :: proc(h: ^uitest.Harness) -> (opacity: f32, found: bool) {
	for cmd in h.last.draw.cmds {
		if c, ok := cmd.(draw.Cmd_Retained); ok {return c.opacity, true}
	}
	return
}

// A box's opacity multiplies with its ancestors' into each instance once,
// whether the instance was recorded this frame or lives in a retained layer,
// and the retained layer's own instances are never faded in place: after 0.25
// and 0, an outer nil shows the squares at 0.5 again.
//
// 0.5 times 0.5 is alpha u8(255 * 0.25) = 63, which puts red over the window
// (59, 65, 77) at (107, 49, 58); alpha 127 puts it at (157, 33, 39).
@(test)
nested_opacity_fades_this_frames_drawing_and_a_retained_layer_once :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, err := draw.retained_create(&store, 1)
	testing.expect_value(t, err, draw.Error.None)
	draw.retained_write(&store, layer, 0, {draw.rect_instance({{35, 5}, {55, 25}}, RED)})

	h: uitest.Harness
	fixtures.init(&h, {size = {100, 60}, store = &store})
	defer uitest.destroy(&h)
	s := Nested_Opacity_App{outer = 0.5, layer = layer}

	Step :: struct {
		outer:    Maybe(f32),
		alpha:    u8, // of the square recorded this frame
		retained: f32, // Cmd_Retained.opacity
		pixel:    draw.Color,
	}
	steps := [?]Step {
		{0.5, 63, 0.25, {107, 49, 58, 255}},
		{0, 0, 0, WINDOW},
		{nil, 127, 0.5, {157, 33, 39, 255}},
	}
	for step in steps {
		s.outer = step.outer
		r := uitest.run(&h, &s, nested_opacity_build)
		testing.expect(t, !r.next.asap, "an opacity is no animation")
		expect_lines(t, dump_lines(&h, "Rect"), {fmt.tprintf("Rect [5 5 20 20] #ff0000%02x xform 1 clip 1", step.alpha)})
		opacity, found := retained_opacity(&h)
		testing.expect(t, found, "the layer is drawn")
		testing.expect_value(t, opacity, step.retained)
		images := render_both(t, &h, &store)
		expect_pixel(t, images, 25, 25, step.pixel)
		expect_pixel(t, images, 55, 25, step.pixel)
		delete_images(images)
	}
}

// Two red squares 20 px wide overlap by 10 under one box at opacity 0.5. Each
// is faded on its own, so where they overlap red at alpha 127 lies over red at
// alpha 127: (206, 17, 20) where one alone shows (157, 33, 39). A box is not
// drawn alone and faded as a whole, as in GPUI.
@(test)
children_that_overlap_under_one_opacity_show_through_each_other :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 40}})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {pad = ui.pad_all(10)}) {
			if ui.div(cx, {w = ui.px(30), h = ui.px(20), opacity = 0.5}) {
				if ui.div(cx, {w = ui.px(20), h = ui.px(20), bg = RED, float = ui.Float_Pin{left = 0, top = 0}}) {}
				if ui.div(cx, {w = ui.px(20), h = ui.px(20), bg = RED, float = ui.Float_Pin{left = 10, top = 0}}) {}
			}
		}
	})
	images := render_both(t, &h)
	defer delete_images(images)
	expect_pixel(t, images, 15, 20, {157, 33, 39, 255})
	expect_pixel(t, images, 25, 20, {206, 17, 20, 255})
	expect_pixel(t, images, 35, 20, {157, 33, 39, 255})
}

Hidden_Button_App :: struct {
	clicks: int,
}

hidden_button_build :: proc(cx: ^ui.Context, s: ^Hidden_Button_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(10)}) {
		if test_button(cx, "Hidden", style = {w = ui.px(60), h = ui.px(22), bg = RED, opacity = 0}).clicked {s.clicks += 1}
	}
}

// Opacity is paint only. A button at 0 is built, laid out, and routed as
// before: it draws nothing over the window and still takes its click.
@(test)
a_button_at_opacity_zero_draws_nothing_and_still_takes_its_click :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s: Hidden_Button_App
	uitest.run(&h, &s, hidden_button_build)
	button, found := uitest.find(&h, {role = .Button, name = "Hidden"})
	testing.expect(t, found, "the button is built")
	testing.expect_value(t, button.rect, ui.Rect{{10, 10}, {70, 32}})
	images := render_both(t, &h)
	expect_pixel(t, images, 40, 21, WINDOW)
	expect_pixel(t, images, 12, 12, WINDOW)
	delete_images(images)

	uitest.click(&h, button)
	uitest.run(&h, &s, hidden_button_build)
	testing.expect_value(t, s.clicks, 1)
}

Faded_Preview_App :: struct {
	dragging: bool,
}

// A red source of 40 by 20 px at the window's corner, and a blue preview of
// 20 by 10 px at opacity 0.5 while it is dragged. The preview's style has a
// hover look, as a style shared with a control has, so the preview owns a
// state slot as the box an overlay opens with does.
faded_preview_build :: proc(cx: ^ui.Context, s: ^Faded_Preview_App) {
	if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = RED}, id = "source") {
		ui.drag_source(cx, Drag.Row, 7)
	}
	_, s.dragging = ui.dragging(cx, Drag)
	if s.dragging {
		if ui.drag_preview(cx, {w = ui.px(20), h = ui.px(10), bg = BLUE, opacity = 0.5, hover = {bg = WHITE}}) {}
	}
}

// A preview shows at once, in the frame its drag starts, where the box an
// overlay opens with fades in over hover_fade_ms (60 here). Its own opacity
// multiplies its alpha and does not make it fade in: alpha u8(255 * 0.5) =
// 127 in that first frame, no frame asked for after it, and the same alpha in
// the next.
@(test)
a_drag_preview_with_an_opacity_shows_at_once_at_that_opacity :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	testing.expect_value(t, h.theme.metrics.hover_fade_ms, 60)
	s: Faded_Preview_App
	uitest.run(&h, &s, faded_preview_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&h, &s, faded_preview_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	r := uitest.run(&h, &s, faded_preview_build)
	testing.expect(t, s.dragging, "the drag started")
	for frame in 0 ..< 2 {
		last := r.draw.instances[len(r.draw.instances) - 1]
		testing.expect_value(t, last.rect, [4]f32{60, 0, 80, 10})
		testing.expect_value(t, last.color, draw.Color{0, 0, 255, 127})
		testing.expectf(t, !r.next.asap, "frame %d of the drag asks for no other", frame)
		r = uitest.run(&h, &s, faded_preview_build)
	}
}
