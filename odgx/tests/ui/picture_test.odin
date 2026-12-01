package ui_test

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "odgx:draw"
import "odgx:text"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

GREY :: draw.Color{128, 128, 128, 255}

// Registers a picture of `size` texels with the harness's text system, as an
// application registers one with its host's. `texel` gives the color of
// texel (x, y), straight alpha.
make_picture :: proc(t: ^testing.T, h: ^uitest.Harness, size: [2]i32, texel: proc(x, y: int) -> [4]u8, density: f32 = 1, loc := #caller_location) -> text.Picture {
	rgba := make([]u8, int(size.x) * int(size.y) * 4)
	defer delete(rgba)
	for y in 0 ..< int(size.y) {
		for x in 0 ..< int(size.x) {
			c := texel(x, y)
			copy(rgba[(y * int(size.x) + x) * 4:][:4], c[:])
		}
	}
	pixels, err := text.picture_pixels_from_rgba8(rgba, size, density = density)
	testing.expect_value(t, err, text.Picture_Error.None, loc = loc)
	picture, create_err := text.picture_create(&h.text_system, &pixels)
	testing.expect_value(t, create_err, text.Picture_Error.None, loc = loc)
	return picture
}

all_red :: proc(_, _: int) -> [4]u8 {return {255, 0, 0, 255}}
all_green :: proc(_, _: int) -> [4]u8 {return {0, 255, 0, 255}}
all_blue :: proc(_, _: int) -> [4]u8 {return {0, 0, 255, 255}}
all_white :: proc(_, _: int) -> [4]u8 {return {255, 255, 255, 255}}

// The Image instances of the last frame, in paint order.
image_instances :: proc(h: ^uitest.Harness) -> []draw.Instance {
	out := make([dynamic]draw.Instance, context.temp_allocator)
	for inst in h.last.draw.instances {
		if inst.kind == .Image {append(&out, inst)}
	}
	return out[:]
}

// The uv of an instance in texels of a default Color page, 1024 square,
// rounded to a hundredth of a texel.
uv_texels :: proc(inst: draw.Instance) -> (uv: [4]f32) {
	for edge, i in inst.data {uv[i] = math.round(edge * 1024 * 100) / 100}
	return
}

Shown_Picture_App :: struct {
	picture: text.Picture,
	style:   ui.Style,
	fit:     ui.Picture_Fit,
	name:    string,
}

// One picture, 10 px into the window.
shown_picture_build :: proc(cx: ^ui.Context, s: ^Shown_Picture_App) {
	if ui.v_flex(cx, {w = ui.grow(), pad = ui.pad_all(10)}) {
		ui.picture(cx, s.picture, s.style, s.fit, name = s.name)
	}
}

// A picture of 200 by 100 keeps its ratio wherever layout decides one axis:
// the height follows a width, and a Fit width follows a Fixed height. Padding
// lies outside the ratio, and density divides the intrinsic size.
@(test)
a_picture_box_keeps_the_aspect_of_its_picture :: proc(t: ^testing.T) {
	Case :: struct {
		style:   ui.Style,
		density: f32,
		want:    ui.Rect,
	}
	cases := [?]Case {
		{{w = ui.px(120)}, 1, {{10, 10}, {130, 70}}},
		{{h = ui.px(30)}, 1, {{10, 10}, {70, 40}}},
		{{}, 1, {{10, 10}, {210, 110}}},
		{{w = ui.grow()}, 1, {{10, 10}, {290, 150}}},
		{{}, 2, {{10, 10}, {110, 60}}},
		{{w = ui.px(124), pad = ui.pad_all(2)}, 1, {{10, 10}, {134, 74}}},
		{{h = ui.px(34), pad = ui.pad_all(2)}, 1, {{10, 10}, {74, 44}}},
	}
	for c in cases {
		h: uitest.Harness
		fixtures.init(&h, {size = {300, 200}})
		s := Shown_Picture_App{picture = make_picture(t, &h, {200, 100}, all_red, c.density), style = c.style, name = "Picture"}
		r := uitest.run(&h, &s, shown_picture_build)
		node, found := uitest.find(&h, {role = .Image, name = "Picture"})
		testing.expect(t, found)
		testing.expectf(t, node.rect == c.want, "%v at density %v: %v, want %v", c.style.w, c.density, node.rect, c.want)
		testing.expect_value(t, r.next, ui.Next_Frame{})
		uitest.destroy(&h)
	}
}

Height_Led_App :: struct {
	picture:  text.Picture,
	column:   bool,
	length:   f32, // the row's height, or the column's
}

// A picture whose height comes from layout, Grow across a row or Percent of a
// column, with a Fit width.
height_led_build :: proc(cx: ^ui.Context, s: ^Height_Led_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		if s.column {
			if ui.v_flex(cx, {w = ui.px(300), h = ui.px(s.length)}) {ui.picture(cx, s.picture, {h = ui.pct(0.5)}, name = "Banner")}
		} else {
			if ui.div(cx, {w = ui.px(300), h = ui.px(s.length)}) {ui.picture(cx, s.picture, {h = ui.grow()}, name = "Banner")}
		}
	}
}

// The width of a picture whose height layout decides follows that height. The
// first frame's first pass is built against the picture's own width, and its
// second pass against the height of the first: that pass is shown, already at
// the right size, and the frame asks for one more, which settles and draws the
// same. A new height takes the same two frames.
@(test)
a_fit_width_follows_a_height_that_layout_decides :: proc(t: ^testing.T) {
	Step :: struct {
		length: f32,
		want:   ui.Rect,
	}
	for column in ([2]bool{false, true}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}})
		defer uitest.destroy(&h)
		s := Height_Led_App{picture = make_picture(t, &h, {200, 100}, all_red), column = column}
		steps := [2]Step{{40, {{10, 10}, {90, 50}}}, {20, {{10, 10}, {50, 30}}}}
		if column {steps = {{80, {{10, 10}, {90, 50}}}, {40, {{10, 10}, {50, 30}}}}}
		for step in steps {
			s.length = step.length
			r := uitest.run(&h, &s, height_led_build)
			node, _ := uitest.find(&h, {role = .Image, name = "Banner"})
			testing.expectf(t, node.rect == step.want, "column %v, length %v: %v, want %v", column, step.length, node.rect, step.want)
			testing.expect(t, r.next.asap, "the frame that found a new height asks for the one that settles")
			shown := r.hash
			r = uitest.run(&h, &s, height_led_build)
			node, _ = uitest.find(&h, {role = .Image, name = "Banner"})
			testing.expectf(t, node.rect == step.want, "column %v, length %v, settled: %v, want %v", column, step.length, node.rect, step.want)
			testing.expect_value(t, r.next, ui.Next_Frame{})
			testing.expect_value(t, r.hash, shown)
		}
	}
}

// Rows 0 to 24 red, 25 to 74 green, 75 to 99 blue.
bands :: proc(_, y: int) -> [4]u8 {
	if y < 25 {return {255, 0, 0, 255}}
	if y < 75 {return {0, 255, 0, 255}}
	return {0, 0, 255, 255}
}

// A picture of 100 by 100 in a box of 80 by 40 at (10, 10), by each fit: where
// it is drawn, and which part of it, in texels of the atlas page, where its
// first level sits at (1, 1). Contain and Scale_Down draw level 1, 50 by 50,
// at 40 by 40; the others draw level 0. The picture has bands of red, green,
// and blue from the top, so the pixels show which part is drawn.
@(test)
each_fit_draws_its_part_of_the_picture :: proc(t: ^testing.T) {
	Probe :: struct {
		at:    [2]int,
		color: draw.Color,
	}
	Case :: struct {
		fit:    ui.Picture_Fit,
		line:   string,
		uv:     [4]f32,
		probes: [3]Probe,
	}
	cases := [?]Case {
		{.Contain, "Image [30 10 40 40] #ffffffff page 0 clip 0", {1, 1, 51, 51}, {{{50, 10}, RED}, {{50, 49}, BLUE}, {{20, 30}, WINDOW}}},
		{.Scale_Down, "Image [30 10 40 40] #ffffffff page 0 clip 0", {1, 1, 51, 51}, {{{50, 10}, RED}, {{50, 49}, BLUE}, {{20, 30}, WINDOW}}},
		{.Cover, "Image [10 10 80 40] #ffffffff page 0 clip 0", {1, 26, 101, 76}, {{{11, 10}, GREEN}, {{88, 49}, GREEN}, {{50, 30}, GREEN}}},
		{.Fill, "Image [10 10 80 40] #ffffffff page 0 clip 0", {1, 1, 101, 101}, {{{50, 10}, RED}, {{50, 49}, BLUE}, {{50, 30}, GREEN}}},
		{.None, "Image [10 10 80 40] #ffffffff page 0 clip 0", {11, 31, 91, 71}, {{{11, 10}, GREEN}, {{88, 49}, GREEN}, {{50, 30}, GREEN}}},
	}
	for c in cases {
		h: uitest.Harness
		fixtures.init(&h, {size = {100, 60}})
		s := Shown_Picture_App{picture = make_picture(t, &h, {100, 100}, bands), style = {w = ui.px(80), h = ui.px(40)}, fit = c.fit}
		uitest.run(&h, &s, shown_picture_build)
		expect_lines(t, dump_lines(&h, "Image"), {c.line})
		images := image_instances(&h)
		if len(images) == 1 {testing.expectf(t, uv_texels(images[0]) == c.uv, "%v: uv %v, want %v", c.fit, uv_texels(images[0]), c.uv)}
		rendered := render_both(t, &h)
		for probe in c.probes {expect_pixel(t, rendered, probe.at.x, probe.at.y, probe.color)}
		delete_images(rendered)
		uitest.destroy(&h)
	}
}

// The texel of padding around a picture repeats its edge, so a picture drawn
// larger keeps its color to its last pixel: a 2 by 2 red picture at 40 by 40.
@(test)
an_enlarged_picture_keeps_its_edge_color :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 60}})
	defer uitest.destroy(&h)
	s := Shown_Picture_App{picture = make_picture(t, &h, {2, 2}, all_red), style = {w = ui.px(40), h = ui.px(40)}, fit = .Fill}
	uitest.run(&h, &s, shown_picture_build)
	images := render_both(t, &h)
	defer delete_images(images)
	for corner in ([4][2]int{{10, 10}, {49, 10}, {10, 49}, {49, 49}}) {expect_pixel(t, images, corner.x, corner.y, RED)}
	expect_pixel(t, images, 9, 30, WINDOW)
	expect_pixel(t, images, 50, 30, WINDOW)
}

checker :: proc(x, y: int) -> [4]u8 {
	if (x + y) % 2 == 0 {return {0, 0, 0, 255}}
	return {255, 255, 255, 255}
}

// A checkerboard of single black and white texels, 256 by 256, drawn at 30 by
// 30 takes level 3, 32 by 32, whose texels are all the mean grey. Drawn from
// level 0 it would shimmer from black to white across the 900 pixels.
@(test)
a_shrunk_picture_draws_from_a_level_and_does_not_alias :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {50, 50}})
	defer uitest.destroy(&h)
	s := Shown_Picture_App{picture = make_picture(t, &h, {256, 256}, checker), style = {w = ui.px(30), h = ui.px(30)}, fit = .Fill}
	uitest.run(&h, &s, shown_picture_build)
	images := render_both(t, &h)
	defer delete_images(images)
	off := 0
	for img in images {
		for y in 10 ..< 40 {
			for x in 10 ..< 40 {
				got := canvas_pixel(img, x, y)
				for channel in 0 ..< 3 {if abs(int(got[channel]) - 128) > 2 {off += 1}}
			}
		}
	}
	testing.expectf(t, off == 0, "%d channels of the picture are not the mean grey", off)
}

Tinted_App :: struct {
	picture: text.Picture,
}

// A white picture inside a button, tinted blue, and red while the button is
// hovered.
tinted_build :: proc(cx: ^ui.Context, s: ^Tinted_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		signal: ui.Signal
		if ui.button(cx, "Tinted", &signal, {w = ui.px(40), h = ui.px(40)}) {
			ui.picture(cx, s.picture, {w = ui.px(40), h = ui.px(40), text_color = BLUE, hover = {text_color = RED}}, .Fill)
		}
	}
}

// A picture's texels are multiplied by its text color, white when it has
// none, and inside a control it takes that control's looks.
@(test)
a_picture_is_tinted_by_its_text_color_and_follows_the_looks_of_its_control :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 60}})
	defer uitest.destroy(&h)
	s := Tinted_App{picture = make_picture(t, &h, {2, 2}, all_white)}
	uitest.run(&h, &s, tinted_build)
	expect_lines(t, dump_lines(&h, "Image"), {"Image [10 10 40 40] #0000ffff page 0 clip 0"})
	images := render_both(t, &h)
	expect_pixel(t, images, 30, 30, BLUE)
	delete_images(images)

	// The hover look fades in, as text's does: the frame the pointer arrives
	// in still shows blue and asks for the next.
	uitest.pointer_move(&h, {30, 30})
	r := uitest.run(&h, &s, tinted_build)
	expect_lines(t, dump_lines(&h, "Image"), {"Image [10 10 40 40] #0000ffff page 0 clip 0"})
	testing.expect(t, r.next.asap, "a hover look on its way asks for the next frame")
	uitest.advance(&h, 1000)
	r = uitest.run(&h, &s, tinted_build)
	expect_lines(t, dump_lines(&h, "Image"), {"Image [10 10 40 40] #ff0000ff page 0 clip 0"})
	testing.expect(t, !r.next.asap, "a hover look that has arrived asks for no frame")
}

Faded_Picture_App :: struct {
	picture: text.Picture,
}

// A picture fades with the opacity of the boxes around it, once: white at
// alpha u8(255 * 0.5) = 127 over the window (59, 65, 77) is (157, 160, 166).
@(test)
a_picture_fades_once_with_the_opacity_around_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 60}})
	defer uitest.destroy(&h)
	s := Faded_Picture_App{picture = make_picture(t, &h, {2, 2}, all_white)}
	uitest.run(&h, &s, proc(cx: ^ui.Context, s: ^Faded_Picture_App) {
		if ui.div(cx, {pad = ui.pad_all(10), opacity = 0.5}) {
			ui.picture(cx, s.picture, {w = ui.px(40), h = ui.px(40)}, .Fill)
		}
	})
	expect_lines(t, dump_lines(&h, "Image"), {"Image [10 10 40 40] #ffffff7f page 0 clip 0"})
	images := render_both(t, &h)
	defer delete_images(images)
	expect_pixel(t, images, 30, 30, {157, 160, 166, 255})
}

Canvas_Picture_App :: struct {
	picture: text.Picture,
	camera:  Maybe(draw.Xform),
}

canvas_picture_build :: proc(cx: ^ui.Context, s: ^Canvas_Picture_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		if ui.canvas(cx, {w = ui.px(100), h = ui.px(100)}) {
			ui.draw_picture(cx, s.picture, {{10, 10}, {42, 42}}, xf = s.camera)
		}
	}
}

// A picture on a canvas stays in the units it was recorded in, under the
// canvas's transform, and takes its level from the size it lands at on
// screen: 32 px for 64 texels is level 1, and 128 px under a camera that
// zooms by 4 is level 0. The canvas clips it.
@(test)
a_canvas_picture_follows_the_camera_and_takes_its_level_from_the_screen :: proc(t: ^testing.T) {
	Case :: struct {
		camera: Maybe(draw.Xform),
		xform:  string,
		uv:     [4]f32,
		inside, outside: [2]int,
	}
	cases := [?]Case {
		{nil, "Xform 1 scale 1 offset 10 10", {1, 1, 33, 33}, {36, 36}, {60, 60}},
		{draw.Xform{scale = 4}, "Xform 1 scale 4 offset 10 10", {1, 1, 65, 65}, {105, 105}, {30, 30}},
	}
	for c in cases {
		h: uitest.Harness
		fixtures.init(&h, {size = {120, 120}})
		s := Canvas_Picture_App{picture = make_picture(t, &h, {64, 64}, all_red), camera = c.camera}
		r := uitest.run(&h, &s, canvas_picture_build)
		expect_lines(t, dump_lines(&h, "Image"), {"Image [10 10 32 32] #ffffffff page 0 xform 1 clip 1"})
		expect_lines(t, dump_lines(&h, "Xform"), {c.xform})
		images := image_instances(&h)
		if len(images) == 1 {testing.expectf(t, uv_texels(images[0]) == c.uv, "uv %v, want %v", uv_texels(images[0]), c.uv)}
		testing.expect_value(t, r.next, ui.Next_Frame{})
		rendered := render_both(t, &h)
		expect_pixel(t, rendered, c.inside.x, c.inside.y, RED)
		expect_pixel(t, rendered, c.outside.x, c.outside.y, WINDOW)
		expect_pixel(t, rendered, 112, 60, WINDOW) // right of the canvas, which clips
		delete_images(rendered)
		uitest.destroy(&h)
	}
}

// New pixels show in the next frame, which presents, and the texels the old
// frame sampled are as they were. A destroyed picture draws nothing, its box
// shows its background, nothing asks for a frame, and every call with the
// stale handle answers with a value.
@(test)
a_replaced_picture_presents_and_a_destroyed_one_draws_nothing :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 60}})
	defer uitest.destroy(&h)
	s := Shown_Picture_App{picture = make_picture(t, &h, {2, 2}, all_red), style = {w = ui.px(40), h = ui.px(40), bg = GREY}, fit = .Fill}
	uitest.run(&h, &s, shown_picture_build)
	before := image_instances(&h)[0]
	images := render_both(t, &h)
	expect_pixel(t, images, 30, 30, RED)
	delete_images(images)

	green: text.Picture_Pixels
	{
		rgba := [16]u8{0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255}
		green, _ = text.picture_pixels_from_rgba8(rgba[:], {2, 2})
	}
	testing.expect_value(t, text.picture_replace(&h.text_system, s.picture, &green), text.Picture_Error.None)
	r := uitest.run(&h, &s, shown_picture_build)
	testing.expect(t, r.present, "new pixels present")
	after := image_instances(&h)[0]
	testing.expect(t, after.data != before.data, "new pixels sit elsewhere on the atlas")
	images = render_both(t, &h)
	expect_pixel(t, images, 30, 30, GREEN)
	delete_images(images)
	// The last frame drawn with the first frame's uv shows red: those texels
	// did not change.
	list := uitest.last_draw(&h)
	for &inst in list.instances {
		if inst.kind == .Image {inst.data = before.data}
	}
	images = render_both(t, &h)
	expect_pixel(t, images, 30, 30, RED)
	delete_images(images)

	testing.expect_value(t, text.picture_destroy(&h.text_system, s.picture), text.Picture_Error.None)
	r = uitest.run(&h, &s, shown_picture_build)
	testing.expect_value(t, len(image_instances(&h)), 0)
	expect_lines(t, dump_lines(&h, "Rect"), {"Rect [10 10 40 40] #808080ff clip 0"})
	testing.expect_value(t, r.next, ui.Next_Frame{})
	testing.expect_value(t, text.picture_destroy(&h.text_system, s.picture), text.Picture_Error.Stale)
	texel := [4]u8{0, 0, 255, 255}
	kept, _ := text.picture_pixels_from_rgba8(texel[:], {1, 1})
	defer text.picture_pixels_destroy(&kept)
	testing.expect_value(t, text.picture_replace(&h.text_system, s.picture, &kept), text.Picture_Error.Stale)
	testing.expect_value(t, kept.level_count, 1)
	_, sized := text.picture_size(&h.text_system, s.picture)
	testing.expect(t, !sized, "a destroyed picture has no size")
}

// No picture: the box shows its background and measures nothing of its own.
@(test)
a_box_with_no_picture_shows_its_background :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 60}})
	defer uitest.destroy(&h)
	s := Shown_Picture_App{style = {w = ui.px(32), h = ui.px(32), bg = GREY}, name = "Nobody"}
	r := uitest.run(&h, &s, shown_picture_build)
	expect_lines(t, dump_lines(&h, "Rect"), {"Rect [10 10 32 32] #808080ff clip 0"})
	testing.expect_value(t, len(dump_lines(&h, "Image")), 0)
	testing.expect_value(t, r.next, ui.Next_Frame{})
	s.style = {}
	uitest.run(&h, &s, shown_picture_build)
	node, _ := uitest.find(&h, {role = .Image, name = "Nobody"})
	testing.expect_value(t, node.rect, ui.Rect{{10, 10}, {10, 10}})
}

Portraits_App :: struct {
	picture: text.Picture,
}

// A named picture, then a decorative one of the same picture.
portraits_build :: proc(cx: ^ui.Context, s: ^Portraits_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(10), gap = 4}) {
		ui.picture(cx, s.picture, {w = ui.px(32), h = ui.px(32)}, .Cover, name = "Ada Lovelace")
		ui.picture(cx, s.picture, {w = ui.px(16), h = ui.px(16)}, .Cover)
	}
}

// A picture is a box of role Image. Its name is what a screen reader says and
// what a test finds it by; one with no name is decorative and no finding.
@(test)
a_named_picture_is_found_by_its_role_and_name :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 80}})
	defer uitest.destroy(&h)
	s := Portraits_App{picture = make_picture(t, &h, {64, 64}, all_red)}
	uitest.run(&h, &s, portraits_build)
	node, found := uitest.find(&h, {role = .Image, name = "Ada Lovelace"})
	testing.expect(t, found)
	testing.expect_value(t, node.rect, ui.Rect{{10, 10}, {42, 42}})
	testing.expect_value(t, len(uitest.find_all(&h, {role = .Image})), 2)
	tree := uitest.dump_tree(&h, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "    Image \"Ada Lovelace\" [10 10 32 32]\n    Image [10 46 16 16]\n"), "the outline is:\n%s", tree)
}

Page_Swap_App :: struct {
	shown: text.Picture,
}

page_swap_build :: proc(cx: ^ui.Context, s: ^Page_Swap_App) {
	ui.picture(cx, s.shown, {w = ui.px(512), h = ui.px(512)}, .Fill)
}

// Three pictures that each fill a Color page, shown one after the other. The
// third finds no room, waits a frame, and takes the page of the first, which
// that frame resets: its Image is the same 64 bytes as the first one's. The
// frame hash still differs, so the frame is presented, and it shows blue.
@(test)
a_frame_after_a_page_reset_presents_though_its_instances_repeat :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {512, 512}})
	defer uitest.destroy(&h)
	a := make_picture(t, &h, {1022, 1022}, all_red)
	b := make_picture(t, &h, {1022, 1022}, all_green)
	c := make_picture(t, &h, {1022, 1022}, all_blue)

	s := Page_Swap_App{shown = a}
	first := uitest.run(&h, &s, page_swap_build)
	first_image := image_instances(&h)[0]
	testing.expect_value(t, first_image.page, draw.Page_Index(0))
	testing.expect_value(t, uv_texels(first_image), [4]f32{1, 1, 1023, 1023})

	s.shown = b
	second := uitest.run(&h, &s, page_swap_build)
	testing.expect_value(t, image_instances(&h)[0].page, draw.Page_Index(1))
	testing.expect_value(t, second.next, ui.Next_Frame{})

	s.shown = c
	waiting := uitest.run(&h, &s, page_swap_build)
	testing.expect_value(t, len(image_instances(&h)), 0)
	testing.expect(t, waiting.next.asap, "a picture that found no room asks for the frame that makes some")

	reset := uitest.run(&h, &s, page_swap_build)
	testing.expect_value(t, image_instances(&h)[0], first_image)
	testing.expect(t, reset.hash != first.hash, "the frame after the reset hashes as the first frame did")
	testing.expect(t, reset.present, "the frame after the reset presents")
	testing.expect_value(t, reset.next, ui.Next_Frame{})
	images := render_both(t, &h)
	expect_pixel(t, images, 256, 256, BLUE)
	delete_images(images)

	idle := uitest.run(&h, &s, page_swap_build)
	testing.expect(t, !idle.present, "a window that shows pictures and gets no input draws nothing new")
	testing.expect_value(t, idle.next, ui.Next_Frame{})

	// The first picture left the atlas with its page. Shown again, it is not
	// drawn from the texels that are now the third's: it waits for room, and
	// the next frame packs it again in the page of the second, drawn longest ago.
	s.shown = a
	again := uitest.run(&h, &s, page_swap_build)
	testing.expect_value(t, len(image_instances(&h)), 0)
	testing.expect(t, again.next.asap, "the first picture waits for room")
	uitest.run(&h, &s, page_swap_build)
	testing.expect_value(t, image_instances(&h)[0].page, draw.Page_Index(1))
	images = render_both(t, &h)
	expect_pixel(t, images, 256, 256, RED)
	delete_images(images)
}

Thumbnails_App :: struct {
	pictures: [50]text.Picture,
}

thumbnails_build :: proc(cx: ^ui.Context, s: ^Thumbnails_App) {
	if ui.div(cx, {w = ui.grow(), dir = .Row_Wrap}) {
		for picture, i in s.pictures {ui.picture(cx, picture, {w = ui.px(96), h = ui.px(96)}, name = fmt.tprint("Thumbnail", i))}
	}
}

// Fifty thumbnails of 256 px shown at 96 px draw level 1, 128 px, which takes
// 130 px of a page with its padding. Seven by seven fit on the first Color
// page, and the 50th opens the second. Every one is drawn in the first frame.
@(test)
fifty_thumbnails_fill_one_color_page_and_open_the_next :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {960, 480}})
	defer uitest.destroy(&h)
	s: Thumbnails_App
	shade :: proc(x, y: int) -> [4]u8 {return {u8(x), u8(y), 0, 255}}
	for &picture in s.pictures {picture = make_picture(t, &h, {256, 256}, shade)}
	r := uitest.run(&h, &s, thumbnails_build)
	images := image_instances(&h)
	testing.expect_value(t, len(images), 50)
	on_first := 0
	for inst in images[:49] {
		if inst.page == 0 {on_first += 1}
	}
	testing.expect_value(t, on_first, 49)
	testing.expect_value(t, images[49].page, draw.Page_Index(1))
	testing.expect_value(t, uv_texels(images[49]), [4]f32{1, 1, 129, 129})
	testing.expect_value(t, uv_texels(images[48]), [4]f32{781, 781, 909, 909})
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

// A round avatar: a red picture of 64 by 64 shown at 32 by 32 with corners
// of 16. Its middle is red and its corners show the window. The circle is
// baked once: the frames after the first upload nothing.
@(test)
a_round_avatar_is_masked_and_baked_once :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 60}})
	defer uitest.destroy(&h)
	s := Shown_Picture_App{picture = make_picture(t, &h, {64, 64}, all_red), style = {w = ui.px(32), h = ui.px(32), radius = 16}, fit = .Cover, name = "Ada"}
	uitest.run(&h, &s, shown_picture_build)
	images := image_instances(&h)
	if len(images) == 1 {testing.expect_value(t, uv_texels(images[0]), [4]f32{1, 1, 33, 33})}
	rendered := render_both(t, &h)
	expect_pixel(t, rendered, 26, 26, RED)
	for corner in ([4][2]int{{10, 10}, {41, 10}, {10, 41}, {41, 41}}) {expect_pixel(t, rendered, corner.x, corner.y, WINDOW)}
	delete_images(rendered)

	for _ in 0 ..< 2 {
		r := uitest.run(&h, &s, shown_picture_build)
		testing.expect_value(t, len(r.draw.uploads), 0)
		testing.expect(t, !r.present, "an avatar at rest draws the same frame again")
		testing.expect_value(t, r.next, ui.Next_Frame{})
	}
}

Rounded_Twins_App :: struct {
	picture: text.Picture,
}

// A red picture of 20 by 10, stretched to 40 by 30 with four different
// corners, and beside it a red box of the same size and corners.
rounded_twins_build :: proc(cx: ^ui.Context, s: ^Rounded_Twins_App) {
	if ui.div(cx, {pad = ui.pad_all(10), gap = 10}) {
		ui.picture(cx, s.picture, {w = ui.px(40), h = ui.px(30), radius = {8, 0, 4, 6}}, .Fill)
		if ui.div(cx, {w = ui.px(40), h = ui.px(30), bg = RED, radius = {8, 0, 4, 6}}) {}
	}
}

// The edge of a rounded picture is the edge of a box with the same corners,
// pixel for pixel, at 100 and at 150 percent: the bake is drawn one texel to
// a pixel, and each texel takes the coverage the Rect kind gives that pixel.
@(test)
a_rounded_picture_has_the_edge_of_a_box_with_the_same_corners :: proc(t: ^testing.T) {
	for scale in ([2]f32{1, 1.5}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {120, 50}, scale = scale})
		s := Rounded_Twins_App{picture = make_picture(t, &h, {20, 10}, all_red)}
		uitest.run(&h, &s, rounded_twins_build)
		rendered := render_both(t, &h)
		left, right, top := int(10 * scale), int(60 * scale), int(10 * scale)
		width, height := int(40 * scale), int(30 * scale)
		differing, partial := 0, 0
		for img in rendered {
			if len(img.pixels) == 0 {continue}
			for y in top ..< top + height {
				for x in 0 ..< width {
					picture, box := canvas_pixel(img, left + x, y), canvas_pixel(img, right + x, y)
					if picture != WINDOW && picture != RED {partial += 1}
					for c in 0 ..< 4 {if abs(int(picture[c]) - int(box[c])) > 2 {differing += 1}}
				}
			}
		}
		testing.expectf(t, differing == 0, "at %v, %d channels of the picture differ from the box", scale, differing)
		testing.expectf(t, partial > 0, "at %v, no pixel of the picture's corners is partly covered", scale)
		expect_pixel(t, rendered, left, top, WINDOW) // top left, 8
		expect_pixel(t, rendered, left + width - 1, top, RED) // top right, square
		delete_images(rendered)
		uitest.destroy(&h)
	}
}

// Cover with corners: the bake holds the middle band of the picture, the part
// that shows, inside the corners. Its sprite covers the whole bake.
@(test)
a_rounded_cover_shows_its_cropped_part_inside_its_corners :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 60}})
	defer uitest.destroy(&h)
	s := Shown_Picture_App{picture = make_picture(t, &h, {100, 100}, bands), style = {w = ui.px(80), h = ui.px(40), radius = 10}, fit = .Cover}
	uitest.run(&h, &s, shown_picture_build)
	expect_lines(t, dump_lines(&h, "Image"), {"Image [10 10 80 40] #ffffffff page 0 clip 0"})
	images := image_instances(&h)
	if len(images) == 1 {testing.expect_value(t, uv_texels(images[0]), [4]f32{1, 1, 81, 41})}
	rendered := render_both(t, &h)
	defer delete_images(rendered)
	expect_pixel(t, rendered, 50, 10, GREEN)
	expect_pixel(t, rendered, 50, 49, GREEN)
	expect_pixel(t, rendered, 10, 10, WINDOW)
	expect_pixel(t, rendered, 89, 49, WINDOW)
}
