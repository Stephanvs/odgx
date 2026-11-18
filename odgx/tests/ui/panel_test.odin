package ui_test

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:testing"
import "trellis:gpu"
import "trellis:ui"
import "trellis:uitest"

ICON_FONT :: #load("../../examples/workbench/icons.ttf")
ICON_TREE :: ui.Icon(0xE2F3) // Lucide tree-deciduous

CAPTURE_DIR :: "build/captures"

// One fixed build with every kind of box the core paints.
panel_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	th := ui.theme(cx)
	c, m := th.colors, th.metrics
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(16)}) {
		if ui.v_flex(cx, {w = ui.px(320), bg = c.panel_background, border_w = 1, radius = m.radius_lg, elevation = .Raised}) {
			if ui.h_flex(cx, {w = ui.grow(), h = ui.px(m.tab_bar_height), pad = ui.pad_xy(12, 0), gap = 6}) {
				ui.icon(cx, ICON_TREE, {text_color = c.icon_accent})
				ui.label(cx, "Symbols", {font = .Ui_Semibold})
				ui.spacer(cx)
				ui.label(cx, "12 items", {text_size = m.text_sm, text_color = c.text_muted})
			}
			ui.divider(cx)
			if ui.v_flex(cx, {w = ui.grow(), pad = ui.pad_all(12), gap = 8}) {
				ui.label(cx, "IBM Plex Sans sets the interface")
				ui.label(cx, "fn walk_tree(node: ^Node) -> int", {font = .Mono, text_size = 13})
				ui.label(cx, "A semibold label for emphasis", {font = .Ui_Semibold})
				ui.label(cx, "A wrapped paragraph keeps the width of its column and takes the height of the lines it breaks into.", {w = ui.grow(), wrap = true, text_color = c.text_muted})
				if ui.div(cx, {w = ui.px(180)}) {
					ui.label(cx, "This label is too long for the box it sits in")
				}
				if ui.div(cx, {w = ui.grow(), pad = ui.pad_all(10), bg = c.elevated_surface_background, border_w = 1, radius = m.radius_md, elevation = .Raised}) {
					ui.label(cx, "Bordered, rounded, raised")
				}
			}
		}
	}
}

@(test)
the_panel_outline_matches_the_checked_in_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {352, 300}, icon_font = ICON_FONT})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, panel_build)
	got := uitest.dump_tree(&h, context.temp_allocator)
	want, _ := strings.replace_all(#load("outlines/panel.txt", string), "\r\n", "\n", context.temp_allocator)
	if got != want {
		os.make_directory_all(CAPTURE_DIR)
		path := "build/panel-outline.txt"
		_ = os.write_entire_file(path, transmute([]u8)got)
		testing.expectf(t, false, "the outline differs from tests/ui/outlines/panel.txt; this frame's is in %s", path)
	}
}

// Writes build/captures/ui-core-100.png and ui-core-150.png for a person to
// look at.
@(test)
the_panel_renders_at_100_and_150_percent :: proc(t: ^testing.T) {
	os.make_directory_all(CAPTURE_DIR)
	for scale in ([2]f32{1, 1.5}) {
		h: uitest.Harness
		uitest.init(&h, {size = {352, 300}, scale = scale, icon_font = ICON_FONT})
		defer uitest.destroy(&h)
		nothing: Nothing
		r := uitest.run(&h, &nothing, panel_build)
		for i := 0; r.next.asap && i < 8; i += 1 {r = uitest.run(&h, &nothing, panel_build)}
		testing.expect(t, !r.next.asap, "every glyph is drawn")

		img, err := gpu.capture_list(uitest.last_draw(&h), nil)
		if !testing.expect_value(t, err, gpu.Error.None) {return}
		defer delete(img.pixels)
		testing.expect_value(t, [2]int{img.width, img.height}, [2]int{int(352 * scale), int(300 * scale)})
		path := fmt.tprintf("%s/ui-core-%d.png", CAPTURE_DIR, int(scale * 100))
		testing.expectf(t, png.save_to_file(path, &img) == nil, "cannot write %s", path)
	}
}
