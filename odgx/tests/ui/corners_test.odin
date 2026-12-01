package ui_test

import "core:image"
import "core:strings"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// One Dark's window background, behind every picture below.
WINDOW :: draw.Color{0x3b, 0x41, 0x4d, 0xff}
BLACK :: draw.Color{0, 0, 0, 255}

// Renders the last frame with the backend and with the reference renderer,
// expects the two to agree within 2 per channel at every pixel, and returns
// both images, backend first. The caller deletes their pixels.
render_both :: proc(t: ^testing.T, h: ^uitest.Harness, store: ^draw.Retained_Store = nil, loc := #caller_location) -> (images: [2]image.Image) {
	backend, backend_err := gpu.capture_list(uitest.last_draw(h), store)
	reference, reference_err := gpu.reference_render(uitest.last_draw(h), store)
	testing.expect_value(t, backend_err, gpu.Error.None, loc = loc)
	testing.expect_value(t, reference_err, gpu.Error.None, loc = loc)
	images = {backend, reference}
	if len(backend.pixels) != len(reference.pixels) || len(backend.pixels) == 0 {
		testing.expectf(t, false, "the renderers return %d and %d bytes", len(backend.pixels), len(reference.pixels), loc = loc)
		return
	}
	differing := 0
	for i in 0 ..< len(backend.pixels) {
		if abs(int(backend.pixels[i]) - int(reference.pixels[i])) > 2 {differing += 1}
	}
	testing.expectf(t, differing == 0, "%d channels differ by more than 2 between capture_list and reference_render", differing, loc = loc)
	return
}

// Expects pixel (x, y), in target px, to be `want` within 2 per channel in
// both images that render_both returned.
expect_pixel :: proc(t: ^testing.T, images: [2]image.Image, x, y: int, want: draw.Color, loc := #caller_location) {
	renderers := [2]string{"backend", "reference"}
	for img, i in images {
		if len(img.pixels) == 0 {continue}
		got := canvas_pixel(img, x, y)
		close := true
		for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(want[c])) <= 2}
		testing.expectf(t, close, "%s pixel (%d, %d) is %v, expected %v", renderers[i], x, y, got, want, loc = loc)
	}
}

delete_images :: proc(images: [2]image.Image) {
	for img in images {delete(img.pixels)}
}

// The lines of the last frame's dump that start with `kind`, in paint order.
dump_lines :: proc(h: ^uitest.Harness, kind: string) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	for line in strings.split_lines(uitest.dump_draw(h, context.temp_allocator), context.temp_allocator) {
		if strings.has_prefix(line, kind) {append(&lines, line)}
	}
	return lines[:]
}

expect_lines :: proc(t: ^testing.T, got, want: []string, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "%d lines, want %d:\n%s", len(got), len(want), strings.join(got, "\n", context.temp_allocator), loc = loc) {return}
	for line, i in got {testing.expect_value(t, line, want[i], loc = loc)}
}

Corners_App :: struct {
	shadow: bool,
}

// A white box of 40 by 30 px at (10, 10) and, 10 px to its right, a canvas of
// the same size that draws the same white rect: both with corners of 8 at the
// top left, 0 at the top right, 4 at the bottom right, and 6 at the bottom
// left.
corners_build :: proc(cx: ^ui.Context, s: ^Corners_App) {
	shadow := [1]ui.Shadow{{offset = {2, 3}, blur = 2, spread = 1, color = BLACK}}
	if ui.div(cx, {pad = ui.pad_all(10), gap = 10}) {
		box := ui.Style{w = ui.px(40), h = ui.px(30), bg = WHITE, radius = {8, 0, 4, 6}}
		if s.shadow {box.shadows = shadow[:]}
		if ui.div(cx, box) {}
		if ui.canvas(cx, {w = ui.px(40), h = ui.px(30)}) {
			ui.draw_rect(cx, {{0, 0}, {40, 30}}, WHITE, radius = {8, 0, 4, 6})
		}
	}
}

// Each corner pixel shows its own radius: the window where the corner is
// rounded, white where it is square. The pixel at a rounded corner lies more
// than half a pixel outside the arc, where the edge's anti-aliasing has ended.
@(test)
each_corner_of_a_box_and_of_a_canvas_rect_takes_its_own_radius :: proc(t: ^testing.T) {
	for scale in ([2]f32{1, 1.5}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {120, 50}, scale = scale})
		defer uitest.destroy(&h)
		s: Corners_App
		uitest.run(&h, &s, corners_build)

		if scale == 1 {
			expect_lines(t, dump_lines(&h, "Rect"), {
				"Rect [10 10 40 30] #ffffffff radii 8 0 4 6 clip 0",
				"Rect [0 0 40 30] #ffffffff radii 8 0 4 6 xform 1 clip 1",
			})
		} else {
			expect_lines(t, dump_lines(&h, "Rect"), {
				"Rect [15 15 60 45] #ffffffff radii 12 0 6 9 clip 0",
				"Rect [0 0 40 30] #ffffffff radii 8 0 4 6 xform 1 clip 1",
			})
		}

		images := render_both(t, &h)
		defer delete_images(images)
		for left in ([2]f32{10, 60}) {
			x0, y0 := int(left * scale), int(10 * scale)
			x1, y1 := int((left + 40) * scale) - 1, int(40 * scale) - 1
			expect_pixel(t, images, x0, y0, WINDOW) // top left, 8
			expect_pixel(t, images, x1, y0, WHITE) // top right, square
			expect_pixel(t, images, x1, y1, WINDOW) // bottom right, 4
			expect_pixel(t, images, x0, y1, WINDOW) // bottom left, 6
			expect_pixel(t, images, int((left + 20) * scale), int(25 * scale), WHITE)
		}
	}
}

// A shadow takes the four radii of its box, scaled with the window, and its
// rect is the box's moved by the offset, its edges snapped to whole pixels.
@(test)
a_shadow_follows_the_four_corners_of_its_box :: proc(t: ^testing.T) {
	for scale in ([2]f32{1, 1.5}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {120, 50}, scale = scale})
		defer uitest.destroy(&h)
		s := Corners_App{shadow = true}
		r := uitest.run(&h, &s, corners_build)

		if scale == 1 {
			expect_lines(t, dump_lines(&h, "Shadow"), {"Shadow [12 13 40 30] #000000ff sigma 2 spread 1 radii 8 0 4 6 clip 0"})
		} else {
			expect_lines(t, dump_lines(&h, "Shadow"), {"Shadow [18 20 60 45] #000000ff sigma 3 spread 1.5 radii 12 0 6 9 clip 0"})
		}
		images := render_both(t, &h)
		delete_images(images)

		// An unchanged frame draws the same list: nothing to present, nothing to ask for.
		r = uitest.run(&h, &s, corners_build)
		testing.expect(t, !r.present, "an unchanged frame is not presented")
		testing.expect(t, !r.next.asap, "an unchanged frame asks for no other")
	}
}

Radius_Dump_App :: struct {}

radius_dump_build :: proc(cx: ^ui.Context, _: ^Radius_Dump_App) {
	shadow := [1]ui.Shadow{{blur = 1, color = BLACK}}
	shadows := shadow[:]
	if ui.v_flex(cx, {pad = ui.pad_all(10), gap = 10}) {
		if ui.div(cx, {w = ui.px(20), h = ui.px(10), bg = WHITE, radius = 6, shadows = shadows}) {}
		if ui.div(cx, {w = ui.px(20), h = ui.px(10), bg = WHITE, radius = {6, 6, 6, 6}, shadows = shadows}) {}
		if ui.div(cx, {w = ui.px(20), h = ui.px(10), bg = WHITE, radius = {6, 0, 6, 0}, shadows = shadows}) {}
		if ui.div(cx, {w = ui.px(20), h = ui.px(10), bg = WHITE, shadows = shadows}) {}
	}
}

// One radius for all four corners prints as one, whether it was written as a
// scalar or as four equal values, so every dump written before corners could
// differ reads the same. Corners that differ print as four.
@(test)
the_dump_prints_one_radius_when_the_corners_agree_and_four_when_they_differ :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 100}})
	defer uitest.destroy(&h)
	s: Radius_Dump_App
	uitest.run(&h, &s, radius_dump_build)
	expect_lines(t, dump_lines(&h, "Rect"), {
		"Rect [10 10 20 10] #ffffffff radius 6 clip 0",
		"Rect [10 30 20 10] #ffffffff radius 6 clip 0",
		"Rect [10 50 20 10] #ffffffff radii 6 0 6 0 clip 0",
		"Rect [10 70 20 10] #ffffffff clip 0",
	})
	expect_lines(t, dump_lines(&h, "Shadow"), {
		"Shadow [10 10 20 10] #000000ff sigma 1 spread 0 radius 6 clip 0",
		"Shadow [10 30 20 10] #000000ff sigma 1 spread 0 radius 6 clip 0",
		"Shadow [10 50 20 10] #000000ff sigma 1 spread 0 radii 6 0 6 0 clip 0",
		"Shadow [10 70 20 10] #000000ff sigma 1 spread 0 radius 0 clip 0",
	})
}
