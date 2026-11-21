package ui_test

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:testing"
import "odgx:gpu"
import "odgx:text"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

Capture_App :: struct {
	field: ui.Text_Field,
}

capture_build :: proc(cx: ^ui.Context, s: ^Capture_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(12), gap = 10, bg = example_style.palette.colors.panel_background}) {
		example_style.field(cx, &s.field, placeholder = "Filter symbols", style = {w = ui.px(240)})
		if ui.h_flex(cx, {gap = 6}) {
			test_button(cx, "Cancel")
			test_button(cx, "Save", style = filled_test_style(cx))
		}
	}
}

// Runs frames until no fade moves and every glyph is drawn, then writes the
// frame to build/captures/<name>.png.
capture_frame :: proc(t: ^testing.T, h: ^uitest.Harness, s: ^Capture_App, name: string) {
	r := uitest.run(h, s, capture_build)
	for i := 0; r.next.asap && i < 100; i += 1 {r = uitest.run(h, s, capture_build)}
	testing.expectf(t, !r.next.asap, "%s: the frame settles", name)
	img, err := gpu.capture_list(uitest.last_draw(h), nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	path := fmt.tprintf("%s/%s.png", CAPTURE_DIR, name)
	testing.expectf(t, png.save_to_file(path, &img) == nil, "cannot write %s", path)
}

// Writes field-empty.png, field-selection.png, field-composing.png, and
// focus-ring.png under build/captures at 100% for a person to look at. The
// composition is Japanese, so this harness falls back to the system's fonts.
@(test)
the_text_field_and_the_focus_ring_render :: proc(t: ^testing.T) {
	os.make_directory_all(CAPTURE_DIR)
	fonts: text.Font_Set
	testing.expect_value(t, text.font_set_load_default(&fonts), text.Error.None)
	defer text.font_set_destroy(&fonts)
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 92}, fonts = &fonts})
	defer uitest.destroy(&h)
	s: Capture_App

	capture_frame(t, &h, &s, "field-empty")

	uitest.key(&h, "tab")
	uitest.type_text(&h, "walk_tree(node)")
	for _ in 0 ..< 6 {uitest.key(&h, "shift-left")}
	capture_frame(t, &h, &s, "field-selection")

	uitest.key(&h, "end")
	uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "にほんご", caret = 12})
	capture_frame(t, &h, &s, "field-composing")

	uitest.key(&h, "tab")
	capture_frame(t, &h, &s, "focus-ring")
	cancel, _ := uitest.find(&h, {role = .Button, name = "Cancel"})
	testing.expect(t, cancel.focused)
}
