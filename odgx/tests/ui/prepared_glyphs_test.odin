package ui_test

import "core:strings"
import "core:testing"
import "odgx:text"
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
