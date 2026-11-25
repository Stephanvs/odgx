package ui_test

import "core:strings"
import "core:testing"
import "odgx:text"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// One frame of draws_world_text for "symbol_42": how many glyphs it drew and
// how many it rasterized.
draw_name :: proc(prepared: bool) -> (drawn, rasterized: int) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	shaper := text.shaper_create(&h.fonts)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "symbol_42", .Mono)
	defer text.shaped_run_destroy(&run)

	for i := 0; prepared && i < 10; i += 1 {
		if text.prepare_sdf_glyphs(&h.text_system, "symbol_42", .Mono, 3) == 0 {break}
	}
	s := Draw_App{run = &run}
	uitest.run(&h, &s, draws_world_text)
	return strings.count(uitest.dump_draw(&h, context.temp_allocator), "Glyph_Sdf "), h.text_system.raster_spent
}

@(test)
a_frame_draws_glyphs_made_ahead_without_rasterizing_them :: proc(t: ^testing.T) {
	drawn, rasterized := draw_name(prepared = true)
	testing.expect_value(t, drawn, 9)
	testing.expect_value(t, rasterized, 0)
}

@(test)
a_frame_draws_every_glyph_not_made_ahead_in_that_frame :: proc(t: ^testing.T) {
	drawn, rasterized := draw_name(prepared = false)
	testing.expect_value(t, drawn, 9)
	testing.expect_value(t, rasterized, 9)
}

Prepare_App :: struct {
	using draw_app: Draw_App,
	prepare:        bool,
}

prepares_then_draws_world_text :: proc(cx: ^ui.Context, s: ^Prepare_App) {
	if s.prepare && !ui.settling(cx) {_ = text.prepare_sdf_glyphs(cx.desc.text_system, "abcdefghjklmnopqrstuvwxyz", .Mono, 100)}
	draws_world_text(cx, &s.draw_app)
}

// The reviewer's case. One page of 72 texels holds "i" and "W". A frame that
// draws "iW" after "i" was drawn draws both, with or without glyphs made ahead
// in it, and asks for no other frame.
draw_after_i :: proc(prepare: bool) -> (drawn: int, asap: bool) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	text.system_destroy(&h.text_system)
	if text.system_init(&h.text_system, &h.fonts, {mono_page_size = 72, mono_pages_max = 1}) != .None {return}
	shaper := text.shaper_create(&h.fonts)
	defer text.shaper_destroy(&shaper)
	i := text.shape(&shaper, "i", .Mono)
	defer text.shaped_run_destroy(&i)
	iw := text.shape(&shaper, "iW", .Mono)
	defer text.shaped_run_destroy(&iw)

	s := Prepare_App{draw_app = {run = &i}}
	uitest.run(&h, &s, prepares_then_draws_world_text)
	s = {draw_app = {run = &iw}, prepare = prepare}
	result := uitest.run(&h, &s, prepares_then_draws_world_text)
	return strings.count(uitest.dump_draw(&h, context.temp_allocator), "Glyph_Sdf "), result.next.asap
}

@(test)
glyphs_made_ahead_cost_a_drawn_name_no_glyph :: proc(t: ^testing.T) {
	drawn, asap := draw_after_i(prepare = false)
	testing.expect_value(t, drawn, 2)
	testing.expect_value(t, asap, false)
	drawn, asap = draw_after_i(prepare = true)
	testing.expect_value(t, drawn, 2)
	testing.expect_value(t, asap, false)
}
