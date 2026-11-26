package ui_test

import "core:testing"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"

@(test)
passive_content_uses_the_tab_list_row_or_menu_items_interaction :: proc(t: ^testing.T) {
	App :: struct {
		role: ui.Role,
		list: ui.List_State,
		menu: ui.Popup,
	}
	mark :: proc(cx: ^ui.Context) {
		ui.divider(cx, {w = ui.px(8), h = ui.px(8), bg = RED, hover = {bg = GREEN}, focused = {bg = BLUE}})
	}
	build :: proc(cx: ^ui.Context, s: ^App) {
		row := ui.Style{w = ui.px(40), h = ui.px(20)}
		#partial switch s.role {
		case .Tab:
			if ui.tab_bar(cx, row) {
				signal: ui.Signal
				if ui.tab(cx, "Page", true, &signal, row) {mark(cx)}
			}
		case .List_Item:
			if ui.uniform_list(cx, &s.list, 1, 20, style = row) {
				if ui.list_item(cx, style = row) {
					ui.interact(cx)
					mark(cx)
				}
			}
		case .Menu_Item:
			if ui.context_menu(cx, &s.menu, ui.Float_At_Point{{0, 0}}, row) {
				signal: ui.Menu_Item_Signal
				if ui.menu_item(cx, "Command", &signal, row) {mark(cx)}
			}
		}
	}
	for role in ([?]ui.Role{.Tab, .List_Item, .Menu_Item}) {
		h: uitest.Harness
		uitest.init(&h, {size = {48, 28}})
		defer uitest.destroy(&h)
		s := App{role = role, menu = ui.Popup_Open{}}
		uitest.run(&h, &s, build)
		// Hover the control outside its 8px child.
		uitest.pointer_move(&h, {32, 12})
		r := uitest.run(&h, &s, build)
		img, err := gpu.reference_render(r.draw, nil)
		if !testing.expect_value(t, err, gpu.Error.None) {return}
		defer delete(img.pixels)
		testing.expectf(t, canvas_pixel(img, 4, 4) == GREEN, "%v's child must show its owner's hover", role)
		if role == .Tab {
			uitest.key(&h, "tab")
			r = uitest.run(&h, &s, build)
			focused, focus_err := gpu.reference_render(r.draw, nil)
			if !testing.expect_value(t, focus_err, gpu.Error.None) {return}
			defer delete(focused.pixels)
			testing.expect_value(t, canvas_pixel(focused, 4, 4), BLUE)
		}
	}
}

@(test)
clearing_a_focused_field_keeps_its_caret_visible_without_a_placeholder :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, field: ^ui.Text_Field) {
		ui.text_field(cx, field, name = "Title", style = {w = ui.px(40), h = ui.px(20), text_size = 12},
		              paint = {caret = BLUE, caret_width = 2})
	}
	h: uitest.Harness
	uitest.init(&h, {size = {48, 28}})
	defer uitest.destroy(&h)
	field: ui.Text_Field
	ui.text_field_set(&field, "x")
	uitest.run(&h, &field, build)
	uitest.key(&h, "tab")
	uitest.key(&h, "backspace")
	r := uitest.run(&h, &field, build)
	testing.expect_value(t, ui.text_field_string(&field), "")
	testing.expect(t, r.out.ime.active)
	img, err := gpu.reference_render(r.draw, nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	testing.expect_value(t, canvas_pixel(img, 0, 4), BLUE)
	testing.expect_value(t, canvas_pixel(img, 1, 4), BLUE)
	testing.expect(t, canvas_pixel(img, 2, 4) != BLUE)
}

@(test)
field_text_uses_the_owners_hover_press_and_keyboard_focus_colors :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, field: ^ui.Text_Field) {
		ui.text_field(cx, field, name = "Title", style = {
			w = ui.px(40), h = ui.px(20), text_size = 12, text_color = RED,
			hover = {text_color = GREEN}, active = {text_color = BLUE}, focused = {text_color = WHITE},
		})
	}
	expect_glyph :: proc(t: ^testing.T, h: ^uitest.Harness, want: ui.Color, loc := #caller_location) {
		for inst in uitest.last_draw(h).instances {
			if inst.kind == .Glyph {
				testing.expect_value(t, inst.color, want, loc = loc)
				return
			}
		}
		testing.expect(t, false, "the field drew its character", loc = loc)
	}
	h: uitest.Harness
	uitest.init(&h, {size = {48, 28}})
	defer uitest.destroy(&h)
	field: ui.Text_Field
	ui.text_field_set(&field, "x")
	uitest.pointer_move(&h, {45, 25})
	uitest.run(&h, &field, build)
	expect_glyph(t, &h, RED)
	uitest.pointer_move(&h, {32, 12})
	uitest.run(&h, &field, build)
	expect_glyph(t, &h, GREEN)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {32, 12}})
	uitest.run(&h, &field, build)
	expect_glyph(t, &h, BLUE)
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {32, 12}})
	uitest.key(&h, "tab")
	uitest.run(&h, &field, build)
	expect_glyph(t, &h, WHITE)
}
