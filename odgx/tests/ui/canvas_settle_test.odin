package ui_test

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "odgx:draw"
import "odgx:text"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Recording_App :: struct {
	at:   runtime.Source_Code_Location, // where the build opens its canvas
	warm: bool, // from now on, the extra pass of the settle check records something else
}

// What uitest stops a test with when the canvas built at `at` describes
// different pixels when the settle check builds it again.
@(private = "file")
unsettled_canvas :: proc(h: ^uitest.Harness, at: runtime.Source_Code_Location) -> string {
	canvas, _ := uitest.find(h, {role = .Canvas})
	return fmt.tprintf("uitest: the build is not repeatable (Content): box %x built at %v describes the window differently when built again", canvas.id, at)
}

recolors_in_the_check :: proc(cx: ^ui.Context, s: ^Recording_App) {
	s.at = #location()
	if ui.canvas(cx, CANVAS_STYLE, loc = s.at) {
		ui.draw_rect(cx, {{5, 5}, {25, 15}}, GREEN if s.warm && ui.settling(cx) else RED)
	}
}

@(test)
a_canvas_that_records_red_and_then_green_in_the_check_is_an_unsettled_finding :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Recording_App
	uitest.run(&h, &s, recolors_in_the_check)

	s.warm = true
	testing.expect_assert(t, unsettled_canvas(&h, s.at))
	uitest.run(&h, &s, recolors_in_the_check)
}

// The item is the same in both passes; the transform it is recorded under is not.
moves_its_camera_in_the_check :: proc(cx: ^ui.Context, s: ^Recording_App) {
	s.at = #location()
	if ui.canvas(cx, CANVAS_STYLE, loc = s.at) {
		offset: f32 = 10 if s.warm && ui.settling(cx) else 0
		ui.draw_rect(cx, {{5, 5}, {25, 15}}, RED, xf = draw.Xform{scale = 2, offset = {offset, 0}})
	}
}

@(test)
a_canvas_whose_transform_moves_in_the_check_is_an_unsettled_finding :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Recording_App
	uitest.run(&h, &s, moves_its_camera_in_the_check)

	s.warm = true
	testing.expect_assert(t, unsettled_canvas(&h, s.at))
	uitest.run(&h, &s, moves_its_camera_in_the_check)
}

Reshaping_App :: struct {
	shaper: text.Shaper,
	warm:   bool, // from now on, the extra pass of the settle check shapes other text
}

// Shapes its text again in every pass, into the frame arena: the run only has
// to live through paint.
shapes_in_every_pass :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Reshaping_App)(user)
	if ui.canvas(cx, CANVAS_STYLE) {
		run := new(text.Shaped_Run, cx.curr.allocator)
		run^ = text.shape(&s.shaper, "other text" if s.warm && ui.settling(cx) else "same text", .Mono, cx.curr.allocator)
		ui.draw_text_run(cx, run, {5, 25}, 14, WHITE)
	}
}

// Two runs at different addresses with the same glyphs are the same text.
// Runs with other glyphs are not.
@(test)
text_shaped_again_in_each_pass_with_the_same_glyphs_is_no_unsettled_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s := Reshaping_App{shaper = text.shaper_create(&d.fonts)}
	defer text.shaper_destroy(&s.shaper)
	for frame in 0 ..< 3 {
		r := ui.frame(&d.cx, {time_ns = i64(frame) * 16_000_000, size = {200, 100}, scale = 1}, shapes_in_every_pass, &s)
		testing.expectf(t, len(r.findings) == 0, "frame %d: %v", frame, r.findings)
	}

	s.warm = true
	r := ui.frame(&d.cx, {time_ns = 48_000_000, size = {200, 100}, scale = 1}, shapes_in_every_pass, &s)
	testing.expect_value(t, len(r.findings), 1)
	if len(r.findings) == 1 {testing.expect_value(t, r.findings[0].(ui.Unsettled).reason, ui.Unsettled_Reason.Content)}
}

Steady_App :: struct {
	run:   ^text.Shaped_Run,
	layer: draw.Retained,
}

// Every kind of item, recorded the same way in every pass.
records_the_same_in_every_pass :: proc(cx: ^ui.Context, s: ^Steady_App) {
	if ui.canvas(cx, CANVAS_STYLE) {
		camera := draw.Xform{scale = 2, offset = {3, 4}}
		ui.draw_rect(cx, {{5, 5}, {25, 15}}, RED)
		ui.draw_line(cx, {0, 0}, {50, 20}, 1, WHITE)
		ui.draw_text_run(cx, s.run, {4, 40}, 10, GREEN)
		ui.draw_text_run(cx, s.run, {4, 10}, 10, GREEN, xf = camera)
		ui.draw_rect(cx, {{0, 0}, {4, 4}}, BLUE, xf = camera)
		ui.draw_retained(cx, s.layer, camera)
	}
}

@(test)
a_canvas_that_records_the_same_in_both_passes_has_no_finding :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, err := draw.retained_create(&store, 1)
	testing.expect_value(t, err, draw.Error.None)
	draw.retained_write(&store, layer, 0, {draw.rect_instance({{30, 0}, {40, 10}}, GREEN)})

	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}, store = &store})
	defer uitest.destroy(&h)
	shaper := text.shaper_create(&h.fonts)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "ab", .Mono)
	defer text.shaped_run_destroy(&run)
	s := Steady_App{run = &run, layer = layer}
	r := uitest.run(&h, &s, records_the_same_in_every_pass)
	for i := 0; r.next.asap && i < 10; i += 1 {r = uitest.run(&h, &s, records_the_same_in_every_pass)}
	r = uitest.run(&h, &s, records_the_same_in_every_pass)

	testing.expect_value(t, len(r.findings), 0)
	dump := uitest.dump_draw(&h, context.temp_allocator)
	testing.expect(t, strings.contains(dump, "Rect [5 5 20 10] #ff0000ff clip 1"), dump)
	testing.expect(t, strings.contains(dump, "Retained layer 10000 count 1 xform 1 clip 1"), dump)
}
