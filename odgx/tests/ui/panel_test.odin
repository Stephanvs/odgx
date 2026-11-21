package ui_test

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:testing"
import "odgx:gpu"
import example_style "odgx:examples"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

ICON_FONT :: #load("../../examples/workbench/icons.ttf")
ICON_TREE :: ui.Icon(0xE2F3) // Lucide tree-deciduous

CAPTURE_DIR :: "build/captures"

// One fixed build with every kind of box the core paints.
panel_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	th := &example_style.palette
	c, m := th.colors, th.metrics
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(16)}) {
		if ui.v_flex(cx, {w = ui.px(320), bg = c.panel_background, border_w = 1, radius = m.radius_lg, shadows = example_style.palette.metrics.raised_shadows[:]}) {
			if ui.h_flex(cx, {w = ui.grow(), h = ui.px(m.tab_bar_height), pad = ui.pad_xy(12, 0), gap = 6}) {
				ui.icon(cx, ICON_TREE, {text_color = c.icon_accent})
				ui.label(cx, "Symbols", {font = .Ui_Semibold})
				ui.spacer(cx)
				ui.label(cx, "12 items", {text_size = m.text_sm, text_color = c.text_muted})
			}
			ui.divider(cx, {w = ui.grow(), h = ui.px(1), border = example_style.palette.colors.border_variant, border_w = 1, sides = {.Top}})
			if ui.v_flex(cx, {w = ui.grow(), pad = ui.pad_all(12), gap = 8}) {
				ui.label(cx, "IBM Plex Sans sets the interface")
				ui.label(cx, "fn walk_tree(node: ^Node) -> int", {font = .Mono, text_size = 13})
				ui.label(cx, "A semibold label for emphasis", {font = .Ui_Semibold})
				ui.label(cx, "A wrapped paragraph keeps the width of its column and takes the height of the lines it breaks into.", {w = ui.grow(), wrap = true, text_color = c.text_muted})
				if ui.div(cx, {w = ui.px(180)}) {
					ui.label(cx, "This label is too long for the box it sits in")
				}
				if ui.div(cx, {w = ui.grow(), pad = ui.pad_all(10), bg = c.elevated_surface_background, border_w = 1, radius = m.radius_md, shadows = example_style.palette.metrics.raised_shadows[:]}) {
					ui.label(cx, "Bordered, rounded, raised")
				}
			}
		}
	}
}

@(test)
the_panel_outline_matches_the_checked_in_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {352, 300}, icon_font = ICON_FONT})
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
		fixtures.init(&h, {size = {352, 300}, scale = scale, icon_font = ICON_FONT})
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

		// Points in logical px: the window, the panel's fill beside "12 items",
		// its left border, and the divider under the tab row.
		probes := [?]struct {
			at:   [2]f32,
			want: [4]u8,
		} {
			{{4, 4}, {0x3b, 0x41, 0x4d, 0xff}},
			{{330, 30}, {0x2f, 0x34, 0x3e, 0xff}},
			{{16, 100}, {0x46, 0x4b, 0x57, 0xff}},
			{{100, 48}, {0x36, 0x3c, 0x46, 0xff}},
		}
		for p in probes {
			x, y := int(p.at.x * scale), int(p.at.y * scale)
			testing.expectf(t, pixel_at(img, x, y) == p.want, "pixel %v at %v%%: %v, want %v", p.at, scale * 100, pixel_at(img, x, y), p.want)
		}
		label, _ := uitest.find(&h, {role = .Label, name = "IBM Plex Sans sets the interface"})
		testing.expectf(t, holds(img, label.rect, scale, {0xdc, 0xe0, 0xe5, 0xff}), "the label at %v%% has a pixel in the text color", scale * 100)
	}
}

// The color of target pixel (x, y) of an RGBA8 capture.
pixel_at :: proc(img: image.Image, x, y: int) -> [4]u8 {
	i := (y * img.width + x) * 4
	return {img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
}

// Whether a pixel inside `rect` (logical px) has exactly `color`.
holds :: proc(img: image.Image, rect: ui.Rect, scale: f32, color: [4]u8) -> bool {
	for y in int(rect.min.y * scale) ..< int(rect.max.y * scale) {
		for x in int(rect.min.x * scale) ..< int(rect.max.x * scale) {
			if pixel_at(img, x, y) == color {return true}
		}
	}
	return false
}
