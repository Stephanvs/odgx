package ui_test

import "core:image"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:text"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// Every canvas below sits 10 px into the window, inside a padded box, so
// a canvas origin that paint forgot to add shows in the numbers.
CANVAS_STYLE :: ui.Style{w = {kind = .Fixed, value = 100}, h = {kind = .Fixed, value = 50}}
INSET :: ui.Style{pad = {10, 10, 10, 10}}

RED :: draw.Color{255, 0, 0, 255}
GREEN :: draw.Color{0, 255, 0, 255}
BLUE :: draw.Color{0, 0, 255, 255}
WHITE :: draw.Color{255, 255, 255, 255}

// The color of pixel (x, y) of an RGBA8 image.
canvas_pixel :: proc(img: image.Image, x, y: int) -> draw.Color {
	i := (y * img.width + x) * 4
	return {img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
}

Draw_App :: struct {
	run: ^text.Shaped_Run,
}

draws_in_canvas_coordinates :: proc(cx: ^ui.Context, s: ^Draw_App) {
	if ui.div(cx, INSET) {
		if ui.canvas(cx, CANVAS_STYLE) {
			ui.draw_rect(cx, {{5, 5}, {25, 15}}, RED, radius = 2, border = BLUE, border_w = 1)
			// Ends far right of the canvas: the canvas clips it.
			ui.draw_line(cx, {0, 0}, {150, 40}, 1, WHITE)
			ui.draw_text_run(cx, s.run, {4, 40}, 10, GREEN)
		}
	}
}

@(test)
a_rect_a_line_and_a_text_run_land_at_their_canvas_place_clipped_to_the_canvas :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}, scale = 2})
	defer uitest.destroy(&h)
	shaper := text.shaper_create(&h.fonts)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "ab", .Mono)
	defer text.shaped_run_destroy(&run)
	s := Draw_App{run = &run}
	r := uitest.run(&h, &s, draws_in_canvas_coordinates)
	for i := 0; r.next.asap && i < 10; i += 1 {r = uitest.run(&h, &s, draws_in_canvas_coordinates)}

	// The canvas is at (10, 10) logical, (20, 20) target. Canvas coordinates
	// are one transform: the window scale, then the canvas origin. The glyphs
	// are coverage bitmaps placed in target pixels, so they need none: "a"
	// starts its pen at (10 + 4) * 2 = 28, "b" 0.6 em later, at 40, and both
	// sit on the baseline at (10 + 40) * 2 = 100.
	testing.expect_value(
		t,
		uitest.dump_draw(&h, context.temp_allocator),
		"List 400x200 clear #3b414dff\n" +
		"Clip 0 [0 0 400 200]\n" +
		"Clip 1 [20 20 200 100]\n" +
		"Xform 1 scale 2 offset 20 20\n" +
		"Rect [5 5 20 10] #ff0000ff border #0000ffff 1 radius 2 xform 1 clip 1\n" +
		"Line [0 0 150 40] #ffffffff width 2 xform 1 clip 1\n" +
		"Glyph [29 89 10 12] #00ff00ff page 0 clip 1\n" +
		"Glyph [41 85 10 16] #00ff00ff page 0 clip 1\n",
	)

	img, err := gpu.reference_render(uitest.last_draw(&h), nil)
	defer delete(img.pixels)
	testing.expect_value(t, err, gpu.Error.None)
	clear := draw.Color{0x3b, 0x41, 0x4d, 0xff}
	testing.expect_value(t, canvas_pixel(img, 50, 40), RED) // inside the rect at target (30, 30) to (70, 50)
	testing.expect_value(t, canvas_pixel(img, 30, 40), BLUE) // its 1 px border, 2 px at this scale
	testing.expect_value(t, canvas_pixel(img, 100, 41), WHITE) // the line, inside the canvas
	testing.expect_value(t, canvas_pixel(img, 300, 95), clear) // the line's path, past the canvas
}

draws_world_text :: proc(cx: ^ui.Context, s: ^Draw_App) {
	if ui.div(cx, INSET) {
		if ui.canvas(cx, {w = ui.px(180), h = ui.px(80)}) {
			ui.draw_text_run(cx, s.run, {2, 14}, 10, WHITE, xf = draw.Xform{scale = 4})
		}
	}
}

@(test)
world_text_draws_distance_field_glyphs_with_a_clear_counter_and_clear_corners :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	shaper := text.shaper_create(&h.fonts)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "o", .Mono)
	defer text.shaped_run_destroy(&run)
	s := Draw_App{run = &run}
	r := uitest.run(&h, &s, draws_world_text)
	for i := 0; r.next.asap && i < 10; i += 1 {r = uitest.run(&h, &s, draws_world_text)}

	// One glyph, a 4x zoom of 10 world units: 40 px of text from one field.
	testing.expect_value(
		t,
		uitest.dump_draw(&h, context.temp_allocator),
		"List 200x100 clear #3b414dff\n" +
		"Clip 0 [0 0 200 100]\n" +
		"Clip 1 [10 10 180 80]\n" +
		"Xform 1 scale 4 offset 10 10\n" +
		"Glyph_Sdf [1.79 7.75 6.46 7.29] #ffffffff page 0 range 4 xform 1 clip 1\n",
	)

	// The quad covers target (17, 41) to (43, 70).
	img, err := gpu.reference_render(uitest.last_draw(&h), nil)
	defer delete(img.pixels)
	testing.expect_value(t, err, gpu.Error.None)
	clear := draw.Color{0x3b, 0x41, 0x4d, 0xff}
	testing.expect_value(t, canvas_pixel(img, 18, 42), clear) // a corner of the quad
	testing.expect_value(t, canvas_pixel(img, 30, 55), clear) // the counter
	// Across the left stroke at mid height: background, a one-pixel edge, the
	// solid stroke, and background again.
	row: [7]draw.Color
	for &c, i in row {c = canvas_pixel(img, 19 + i, 55)}
	testing.expect_value(t, row, [7]draw.Color{clear, {111, 115, 124, 255}, WHITE, WHITE, WHITE, clear, clear})
}

Layer_App :: struct {
	layer:  draw.Retained,
	camera: draw.Camera,
}

draws_a_layer :: proc(cx: ^ui.Context, s: ^Layer_App) {
	if ui.div(cx, INSET) {
		if ui.canvas(cx, CANVAS_STYLE) {
			ui.draw_retained(cx, s.layer, draw.camera_xform(s.camera))
		}
	}
}

@(test)
a_retained_layer_is_one_command_under_the_camera_composed_with_the_canvas :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, err := draw.retained_create(&store, 2)
	testing.expect_value(t, err, draw.Error.None)
	// World units. The second square sits past the canvas's right edge once the
	// camera maps it, but inside the window.
	draw.retained_write(&store, layer, 0, {draw.rect_instance({{0, 0}, {10, 10}}, RED), draw.rect_instance({{50, 0}, {60, 10}}, GREEN)})

	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}, scale = 2, store = &store})
	defer uitest.destroy(&h)
	s := Layer_App{layer = layer, camera = {offset = {5, 6}, zoom_log2 = 1}}
	uitest.run(&h, &s, draws_a_layer)

	// Camera scale 2 times window scale 2; offset (camera 5 + canvas 10) * 2
	// and (6 + 10) * 2.
	testing.expect_value(
		t,
		uitest.dump_draw(&h, context.temp_allocator),
		"List 400x200 clear #3b414dff\n" +
		"Clip 0 [0 0 400 200]\n" +
		"Clip 1 [20 20 200 100]\n" +
		"Xform 1 scale 4 offset 30 32\n" +
		"Retained layer 10000 count 2 xform 1 clip 1\n",
	)

	img, render_err := gpu.reference_render(h.last.draw, &store)
	defer delete(img.pixels)
	testing.expect_value(t, render_err, gpu.Error.None)
	clear := draw.Color{0x3b, 0x41, 0x4d, 0xff}
	testing.expect_value(t, canvas_pixel(img, 50, 50), RED) // world (5, 4.5)
	testing.expect_value(t, canvas_pixel(img, 75, 50), clear) // world (11.25, 4.5), right of the square
	testing.expect_value(t, canvas_pixel(img, 250, 50), clear) // world (55, 4.5): the green square, clipped

	// Panning changes the transform, not the layer.
	s.camera.offset += {10, 0}
	uitest.run(&h, &s, draws_a_layer)
	testing.expect_value(t, h.last.draw.xforms[1], draw.Xform{scale = 4, offset = {50, 32}})
	testing.expect_value(t, draw.retained_layer(&store, layer).version, 1)
}

Gesture_App :: struct {
	drag:      ui.Logical,
	scroll:    ui.Logical,
	pinch:     f32,
	zoom_mods: ui.Mods,
	pointer:   ui.Logical, // in canvas coordinates
}

reads_gestures :: proc(cx: ^ui.Context, s: ^Gesture_App) {
	if ui.div(cx, INSET) {
		if ui.canvas(cx, CANVAS_STYLE) {
			sig := ui.interact(cx, {.Hover, .Drag, .Scroll})
			s.drag += sig.drag_delta
			s.scroll += sig.scroll
			s.pinch += sig.pinch
			if sig.scroll != 0 {s.zoom_mods = sig.mods}
			if sig.hovered {s.pointer = sig.pointer - sig.rect.min}
		}
	}
}

@(test)
a_canvas_reports_a_drag_a_scroll_and_a_pinch :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Gesture_App
	uitest.run(&h, &s, reads_gestures)

	uitest.pointer_move(&h, {40, 30})
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {40, 30}})
	uitest.pointer_move(&h, {52, 30})
	uitest.pointer_move(&h, {60, 35})
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {60, 35}})
	uitest.run(&h, &s, reads_gestures)
	testing.expect_value(t, s.drag, ui.Logical{20, 5})
	testing.expect_value(t, s.pointer, ui.Logical{50, 25})

	uitest.scroll(&h, {40, 30}, {0, 120})
	uitest.run(&h, &s, reads_gestures)
	testing.expect_value(t, s.scroll, ui.Logical{0, 120})
	testing.expect_value(t, s.zoom_mods, ui.Mods{})

	// Windows sends a touchpad pinch as Ctrl+scroll; macOS as a pinch.
	uitest.send(&h, ui.Scroll_Event{pos = {40, 30}, delta = {0, -40}, mods = {.Ctrl}})
	uitest.run(&h, &s, reads_gestures)
	testing.expect_value(t, s.scroll, ui.Logical{0, 80})
	testing.expect_value(t, s.zoom_mods, ui.Mods{.Ctrl})

	uitest.send(&h, ui.Pinch_Event{pos = {40, 30}, delta_log2 = 0.5})
	uitest.send(&h, ui.Pinch_Event{pos = {40, 30}, delta_log2 = 0.25})
	uitest.run(&h, &s, reads_gestures)
	testing.expect_value(t, s.pinch, 0.75)
	testing.expect_value(t, s.drag, ui.Logical{20, 5}) // each gesture was reported once
}

Size_App :: struct {
	built_against: ui.Logical, // the canvas size its last build saw
}

fills_the_window :: proc(cx: ^ui.Context, s: ^Size_App) {
	if ui.canvas(cx, {w = ui.grow(), h = ui.grow()}) {
		sig := ui.interact(cx, {.Hover})
		s.built_against = sig.rect.max - sig.rect.min
	}
}

@(test)
a_resized_canvas_is_rebuilt_against_its_new_size_before_it_is_shown :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Size_App
	uitest.run(&h, &s, fills_the_window)
	testing.expect_value(t, s.built_against, ui.Logical{200, 100})

	uitest.resize(&h, {300, 150})
	uitest.run(&h, &s, fills_the_window)
	testing.expect_value(t, s.built_against, ui.Logical{300, 150})
}

draws_outside_a_canvas :: proc(cx: ^ui.Context, _: ^Nothing) {
	if ui.div(cx, CANVAS_STYLE) {
		ui.draw_rect(cx, {{0, 0}, {10, 10}}, RED)
	}
}

@(test)
drawing_outside_a_canvas_is_a_programmer_error :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	nothing: Nothing
	testing.expect_assert(t, "ui: a canvas drawing procedure was called outside ui.canvas")
	uitest.run(&h, &nothing, draws_outside_a_canvas)
}
