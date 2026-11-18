package text_render_test

import "core:log"
import "core:testing"
import "trellis:draw"
import specimen "trellis:examples/text"
import "trellis:gpu"
import "trellis:text"

// Milestone M2: the captures of the text specimen match the reference
// renderer. At each scale of the goldens, the specimen drawn by this OS's
// backend on the software adapter and by gpu.reference_render on the CPU
// agrees within GOLDEN_TOLERANCE in every channel.
@(test)
the_specimen_draws_alike_on_the_backend_and_on_the_reference :: proc(t: ^testing.T) {
	fonts: text.Font_Set
	load_fonts(t, &fonts)
	defer text.font_set_destroy(&fonts)
	for scale in ([?]f32{1, 1.25, 1.5, 2}) {
		expect_specimen_renderers_agree(t, &fonts, scale)
	}
}

expect_specimen_renderers_agree :: proc(t: ^testing.T, fonts: ^text.Font_Set, scale: f32) {
	sys: text.System
	testing.expect_value(t, text.system_init(&sys, fonts), text.Error.None)
	defer text.system_destroy(&sys)
	list: draw.List
	testing.expect_value(t, draw.list_init(&list, specimen.MAX_INSTANCES), nil)
	defer draw.list_destroy(&list)

	size_px := specimen.specimen_size_px(scale)
	tally: specimen.Tally
	for _ in 0 ..< specimen.SETTLE_FRAMES {
		text.begin_frame(&sys)
		tally = specimen.specimen(&list, &sys, size_px, scale, false)
		text.end_frame(&sys)
		if tally.deferred == 0 {break}
	}
	testing.expectf(t, tally.deferred == 0 && tally.failed == 0 && tally.drawn > 0, "scale %v: %v", scale, tally)
	// Both renderers read the atlas from the list's uploads alone.
	text.atlas_mark_all_dirty(&sys)
	text.flush_uploads(&sys, &list)

	backend, backend_err := gpu.capture_list(&list, nil)
	testing.expect_value(t, backend_err, gpu.Error.None)
	defer delete(backend.pixels)
	reference, reference_err := gpu.reference_render(&list, nil)
	testing.expect_value(t, reference_err, gpu.Error.None)
	defer delete(reference.pixels)
	if len(backend.pixels) != len(reference.pixels) || len(backend.pixels) == 0 {
		testing.expectf(t, false, "scale %v: the renderers return %d and %d bytes", scale, len(backend.pixels), len(reference.pixels))
		return
	}

	worst, worst_at, differing := 0, 0, 0
	for i in 0 ..< len(backend.pixels) {
		delta := abs(int(backend.pixels[i]) - int(reference.pixels[i]))
		if delta > worst {worst, worst_at = delta, i}
		if delta > GOLDEN_TOLERANCE {differing += 1}
	}
	at := [2]int{worst_at / 4 % backend.width, worst_at / 4 / backend.width}
	texel := worst_at - worst_at % 4
	log.infof("scale %v: %v glyphs; largest difference %d, at pixel %v: capture_list %v, reference_render %v", scale, tally.drawn, worst, at, backend.pixels[texel:][:4], reference.pixels[texel:][:4])
	testing.expectf(t, differing == 0, "scale %v: %d channels differ by more than %d; the largest, %d, at pixel %v", scale, differing, GOLDEN_TOLERANCE, worst, at)
}
