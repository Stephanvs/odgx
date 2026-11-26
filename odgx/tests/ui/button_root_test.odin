package ui_test

import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

@(test)
a_button_root_fits_its_children_edge_to_edge_with_square_corners :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {pad = ui.pad_all(4)}) {
			button: ui.Signal
			if ui.button(cx, "Swatches", &button, style = {bg = RED, gap = 0, pad = {}, radius = 0}) {
				if ui.div(cx, {w = ui.px(4), h = ui.px(4), bg = BLUE}) {}
				if ui.div(cx, {w = ui.px(8), h = ui.px(12), bg = GREEN}) {}
			}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {24, 24}})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, build)
	img, err := gpu.reference_render(uitest.last_draw(&h), nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)

	clear := ui.Color{0x3b, 0x41, 0x4d, 0xff}
	for y in 0 ..< img.height {
		for x in 0 ..< img.width {
			want := clear
			if 4 <= x && x < 16 && 4 <= y && y < 16 {
				want = RED
				if x >= 8 {want = GREEN} else if y < 8 {want = BLUE}
			}
			got := canvas_pixel(img, x, y)
			if got != want {
				testing.expectf(t, false, "pixel (%d, %d) is %v, want %v", x, y, got, want)
				return
			}
		}
	}
}

@(test)
only_the_button_children_paint_their_hover_held_and_keyboard_focus_colors :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {pad = ui.pad_all(8)}) {
			button: ui.Signal
			if ui.button(cx, "Mark selection", &button, style = {w = ui.px(112), h = ui.px(40)}) {
				ui.icon(cx, ICON_TREE, {
					text_size = 28, text_color = GREEN,
					hover = {text_color = WHITE}, active = {text_color = BLUE}, focused = {text_color = RED},
				})
				if ui.div(cx) {
					ui.label(cx, "M", {
						font = .Ui_Semibold, text_size = 28, text_color = WHITE,
						hover = {text_color = RED}, active = {text_color = GREEN}, focused = {text_color = BLUE},
					})
				}
			}
		}
	}
	expect_paint :: proc(t: ^testing.T, h: ^uitest.Harness, icon_color, label_color: ui.Color, loc := #caller_location) {
		img, err := gpu.reference_render(uitest.last_draw(h), nil)
		if !testing.expect_value(t, err, gpu.Error.None, loc = loc) {return}
		defer delete(img.pixels)
		icon, _ := uitest.find(h, {role = .Icon, within = .Button})
		label, _ := uitest.find(h, {role = .Label, name = "M", within = .Button})
		testing.expectf(t, holds(img, icon.rect, 1, cast([4]u8)icon_color), "the icon should contain %v", icon_color, loc = loc)
		testing.expectf(t, holds(img, label.rect, 1, cast([4]u8)label_color), "the label should contain %v", label_color, loc = loc)
		clear := ui.Color{0x3b, 0x41, 0x4d, 0xff}
		for y in 0 ..< img.height {
			for x in 0 ..< img.width {
				p := ui.Logical{f32(x) + 0.5, f32(y) + 0.5}
				if draw.rect_contains(icon.rect, p) || draw.rect_contains(label.rect, p) {continue}
				if got := canvas_pixel(img, x, y); got != clear {
					testing.expectf(t, false, "pixel (%d, %d) outside both children is %v", x, y, got, loc = loc)
					return
				}
			}
		}
	}

	f: Instant
	buttons_init(&f)
	defer uitest.destroy(&f.h)
	h := &f.h
	nothing: Nothing
	r := uitest.run(h, &nothing, build)
	for i := 0; r.next.asap && i < 8; i += 1 {r = uitest.run(h, &nothing, build)}
	expect_paint(t, h, GREEN, WHITE)

	at := ui.Logical{108, 28}
	button, _ := uitest.find(h, {role = .Button})
	icon, _ := uitest.find(h, {role = .Icon, within = .Button})
	label, _ := uitest.find(h, {role = .Label, within = .Button})
	testing.expect(t, draw.rect_contains(button.rect, at))
	testing.expect(t, !draw.rect_contains(icon.rect, at) && !draw.rect_contains(label.rect, at))
	uitest.pointer_move(h, at)
	uitest.run(h, &nothing, build)
	expect_paint(t, h, WHITE, RED)
	uitest.send(h, ui.Pointer_Event{kind = .Down, pos = at, button = .Left})
	uitest.run(h, &nothing, build)
	expect_paint(t, h, BLUE, GREEN)

	uitest.send(h, ui.Pointer_Event{kind = .Up, pos = at, button = .Left})
	uitest.pointer_move(h, {140, 80})
	uitest.run(h, &nothing, build)
	testing.expect_value(t, focused_button(h), "Mark selection")
	expect_paint(t, h, GREEN, WHITE)

	uitest.key(h, "tab")
	uitest.run(h, &nothing, build)
	expect_paint(t, h, RED, BLUE)
}

@(test)
an_interactive_child_and_its_content_paint_the_childs_own_state :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, child: ^ui.Signal) {
		root: ui.Signal
		if ui.button(cx, "Tools", &root, style = {w = ui.px(36), h = ui.px(16)}) {
			if ui.div(cx, {w = ui.px(16), h = ui.px(16), bg = RED, hover = {bg = BLUE}, active = {bg = GREEN}}) {
				if ui.div(cx, {w = ui.px(4), h = ui.px(4), bg = GREEN, active = {bg = WHITE}}) {}
				child^ = ui.interact(cx)
			}
		}
	}
	expect_paint :: proc(t: ^testing.T, h: ^uitest.Harness, child, content: ui.Color, loc := #caller_location) {
		img, err := gpu.reference_render(uitest.last_draw(h), nil)
		if !testing.expect_value(t, err, gpu.Error.None, loc = loc) {return}
		defer delete(img.pixels)
		testing.expect_value(t, canvas_pixel(img, 8, 8), child, loc = loc)
		testing.expect_value(t, canvas_pixel(img, 2, 2), content, loc = loc)
	}
	f: Instant
	buttons_init(&f)
	defer uitest.destroy(&f.h)
	child: ui.Signal
	uitest.run(&f.h, &child, build)
	uitest.pointer_move(&f.h, {30, 8})
	uitest.run(&f.h, &child, build)
	testing.expect(t, !child.hovered)
	expect_paint(t, &f.h, RED, GREEN)
	uitest.pointer_move(&f.h, {8, 8})
	uitest.run(&f.h, &child, build)
	testing.expect(t, child.hovered)
	expect_paint(t, &f.h, BLUE, GREEN)
	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {8, 8}})
	uitest.run(&f.h, &child, build)
	testing.expect(t, child.held)
	expect_paint(t, &f.h, GREEN, WHITE)
}
