package ui_test

import "core:strings"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import "odgx:widgets"

Buttons_App :: struct {
	clicks: [widgets.Button_Kind]int,
	icon_clicks, disabled_clicks: int,
	legacy: bool,
}

buttons_build :: proc(cx: ^ui.Context, s: ^Buttons_App) {
	button := ui.button if s.legacy else widgets.button
	if ui.v_flex(cx, {pad = ui.pad_all(8), gap = 6}) {
		if button(cx, "Subtle").clicked {s.clicks[.Subtle] += 1}
		if button(cx, "Filled", kind = .Filled).clicked {s.clicks[.Filled] += 1}
		if button(cx, "Outlined", kind = .Outlined).clicked {s.clicks[.Outlined] += 1}
		if button(cx, "Transparent", kind = .Transparent).clicked {s.clicks[.Transparent] += 1}
		if button(cx, "Disabled", kind = .Filled, disabled = true).clicked {s.disabled_clicks += 1}
		if button(cx, "", icon = ICON_TREE, name = "Tree").clicked {s.icon_clicks += 1}
		button(cx, "Icon and label", icon = ICON_TREE, kind = .Filled)
	}
}

Button_View :: enum {Scoped, Stock}

Disabled_Row_App :: struct {
	row_clicks, button_clicks: int,
	disabled: bool,
	held: bool,
	view: Button_View,
}

disabled_in_row_build :: proc(cx: ^ui.Context, s: ^Disabled_Row_App) {
	if ui.h_flex(cx, {w = ui.px(240), h = ui.px(40), pad = ui.pad_all(8)}) {
		if ui.interact(cx, {.Hover, .Click}).clicked {s.row_clicks += 1}
		button: ui.Signal
		switch s.view {
		case .Scoped:
			if ui.button_root(cx, "Save changes", &button, disabled = s.disabled) {
				ui.label(cx, "Save")
			}
		case .Stock:
			button = widgets.button(cx, "Save", name = "Save changes", disabled = s.disabled)
		}
		if button.clicked {s.button_clicks += 1}
		s.held = button.held
	}
}

// A disabled control takes the press, so nothing under it is clicked.
@(test)
a_press_on_a_disabled_button_clicks_nothing_under_it :: proc(t: ^testing.T) {
	for view in Button_View {check_disabled_button(t, view)}
}

check_disabled_button :: proc(t: ^testing.T, view: Button_View) {
	h: uitest.Harness
	uitest.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s := Disabled_Row_App{disabled = true, view = view}
	uitest.run(&h, &s, disabled_in_row_build)
	save, found := uitest.find(&h, {role = .Button, name = "Save changes"})
	if !testing.expect(t, found && save.disabled) {return}

	uitest.click(&h, save)
	uitest.run(&h, &s, disabled_in_row_build)
	testing.expect_value(t, s.button_clicks, 0)
	testing.expect_value(t, s.row_clicks, 0)

	// Beside the button, the row takes the click.
	uitest.click_at(&h, {save.rect.max.x + 20, save.rect.min.y + 4})
	uitest.run(&h, &s, disabled_in_row_build)
	testing.expect_value(t, s.row_clicks, 1)

	s.disabled = false
	uitest.run(&h, &s, disabled_in_row_build)
	uitest.pointer_move(&h, center(save))
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(save)})
	uitest.run(&h, &s, disabled_in_row_build)
	testing.expect_value(t, s.button_clicks, 0)
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = center(save)})
	uitest.run(&h, &s, disabled_in_row_build)
	testing.expect_value(t, s.button_clicks, 1)
	testing.expect(t, !s.held)
	testing.expect_value(t, s.row_clicks, 1)
	testing.expect_value(t, focused_button(&h), "Save changes")

	// The last frame focused an enabled button. This build disables it
	// before handling the keyboard action routed by that frame.
	s.disabled = true
	uitest.key(&h, "enter")
	uitest.run(&h, &s, disabled_in_row_build)
	testing.expect_value(t, s.button_clicks, 1)

	s.disabled = false
	uitest.run(&h, &s, disabled_in_row_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(save)})
	s.disabled = true
	uitest.run(&h, &s, disabled_in_row_build)
	testing.expect(t, !s.held)
	s.disabled = false
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = center(save)})
	uitest.run(&h, &s, disabled_in_row_build)
	testing.expect_value(t, s.button_clicks, 1)
	testing.expect_value(t, s.row_clicks, 1)
}

Disabled_Item_App :: struct {
	parent_clicks: int,
}

// A clickable row holding a disabled list item that senses nothing itself.
disabled_item_build :: proc(cx: ^ui.Context, s: ^Disabled_Item_App) {
	if ui.h_flex(cx, {w = ui.px(240), h = ui.px(50)}) {
		if ui.interact(cx).clicked {s.parent_clicks += 1}
		if ui.list_item(cx, disabled = true, style = {w = ui.px(160)}) {
			ui.label(cx, "Unavailable")
		}
	}
}

// A disabled control takes the press whether or not it senses anything.
@(test)
a_press_on_a_disabled_control_that_senses_nothing_clicks_nothing_under_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Disabled_Item_App
	uitest.run(&h, &s, disabled_item_build)
	item, _ := uitest.find(&h, {role = .List_Item})

	uitest.click(&h, item)
	uitest.run(&h, &s, disabled_item_build)
	testing.expect_value(t, s.parent_clicks, 0)

	// Beside the item, the row takes the click.
	uitest.click_at(&h, {item.rect.max.x + 20, item.rect.min.y + 4})
	uitest.run(&h, &s, disabled_item_build)
	testing.expect_value(t, s.parent_clicks, 1)
}

Disabled_Rows_App :: struct {
	list: ui.List_State,
}

// A 240 px list of 100 disabled rows that hold only a label.
disabled_rows_build :: proc(cx: ^ui.Context, s: ^Disabled_Rows_App) {
	if ui.uniform_list(cx, &s.list, 100, style = {w = ui.px(200), h = ui.px(240)}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, disabled = true, id = row) {ui.label(cx, "Row")}
		}
	}
}

@(test)
the_wheel_over_a_disabled_row_scrolls_its_list :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s: Disabled_Rows_App
	uitest.run(&h, &s, disabled_rows_build)
	uitest.scroll(&h, {100, 100}, {0, 24})
	uitest.run(&h, &s, disabled_rows_build)
	testing.expect_value(t, s.list.top_row, 1)
}

buttons_init :: proc(f: ^Instant) {
	f.theme = ui.theme_one_dark()
	f.theme.metrics.hover_fade_ms = 0
	uitest.init(&f.h, {size = {200, 240}, theme = &f.theme, icon_font = ICON_FONT})
}

@(test)
the_buttons_outline_matches_the_checked_in_one :: proc(t: ^testing.T) {
	f: Instant
	buttons_init(&f)
	defer uitest.destroy(&f.h)
	want, _ := strings.replace_all(#load("outlines/buttons.txt", string), "\r\n", "\n", context.temp_allocator)
	for legacy in ([2]bool{false, true}) {
		s := Buttons_App{legacy = legacy}
		uitest.run(&f.h, &s, buttons_build)
		testing.expect_value(t, uitest.dump_tree(&f.h, context.temp_allocator), want)
	}
}

// Subtle and Transparent draw no fill until hovered; Outlined draws only its
// border; the disabled button keeps a fill in element_disabled.
@(test)
each_kind_draws_its_own_fill_and_border :: proc(t: ^testing.T) {
	f: Instant
	buttons_init(&f)
	defer uitest.destroy(&f.h)
	s: Buttons_App
	uitest.run(&f.h, &s, buttons_build)
	rects := make([dynamic]string, context.temp_allocator)
	for line in strings.split_lines(uitest.dump_draw(&f.h, context.temp_allocator), context.temp_allocator) {
		if strings.has_prefix(line, "Rect") {append(&rects, line)}
	}
	testing.expect_value(
		t,
		strings.join(rects[:], "\n", context.temp_allocator),
		"Rect [8 36 51 22] #2e343eff radius 4 clip 0\n" +
		"Rect [8 64 70 22] #00000000 border #363c46ff 1 radius 4 clip 0\n" +
		"Rect [8 120 71 22] #2e343eff radius 4 clip 0\n" +
		"Rect [8 176 123 22] #2e343eff radius 4 clip 0",
	)
}

@(test)
a_click_reaches_every_enabled_kind_and_never_a_disabled_button :: proc(t: ^testing.T) {
	f: Instant
	buttons_init(&f)
	defer uitest.destroy(&f.h)
	s: Buttons_App
	uitest.run(&f.h, &s, buttons_build)
	for name in ([?]string{"Subtle", "Filled", "Outlined", "Transparent", "Disabled", "Tree"}) {
		n, found := uitest.find(&f.h, {role = .Button, name = name})
		testing.expectf(t, found, "a button named %q", name)
		uitest.click(&f.h, n)
		uitest.run(&f.h, &s, buttons_build)
	}
	testing.expect_value(t, s.clicks, [widgets.Button_Kind]int{.Subtle = 1, .Filled = 1, .Outlined = 1, .Transparent = 1})
	testing.expect_value(t, s.icon_clicks, 1)
	testing.expect_value(t, s.disabled_clicks, 0)
	disabled, _ := uitest.find(&f.h, {role = .Button, name = "Disabled"})
	testing.expect(t, disabled.disabled)
}

@(test)
the_hovered_button_sets_the_cursor_and_a_transparent_one_mutes_its_label :: proc(t: ^testing.T) {
	f: Instant
	buttons_init(&f)
	defer uitest.destroy(&f.h)
	s: Buttons_App
	uitest.run(&f.h, &s, buttons_build)
	transparent, _ := uitest.find(&f.h, {role = .Button, name = "Transparent"})
	disabled, _ := uitest.find(&f.h, {role = .Button, name = "Disabled"})

	glyph_colors :: proc(r: ui.Frame_Result, within: ui.Rect) -> (colors: [dynamic]ui.Color) {
		colors.allocator = context.temp_allocator
		for inst in r.draw.instances {
			if inst.kind == .Glyph && inst.rect[1] >= within.min.y && inst.rect[3] <= within.max.y {append(&colors, inst.color)}
		}
		return
	}
	r := uitest.run(&f.h, &s, buttons_build)
	idle := glyph_colors(r, transparent.rect)
	testing.expect(t, len(idle) > 0 && idle[0] == f.theme.colors.text)

	uitest.pointer_move(&f.h, center(transparent))
	r = uitest.run(&f.h, &s, buttons_build)
	testing.expect_value(t, r.out.cursor, ui.Cursor.Pointer)
	hovered := glyph_colors(r, transparent.rect)
	testing.expect_value(t, len(hovered), len(idle))
	for c in hovered {testing.expect_value(t, c, f.theme.colors.text_muted)}

	uitest.pointer_move(&f.h, center(disabled))
	r = uitest.run(&f.h, &s, buttons_build)
	testing.expect_value(t, r.out.cursor, ui.Cursor.Not_Allowed)
	uitest.pointer_move(&f.h, {190, 230})
	r = uitest.run(&f.h, &s, buttons_build)
	testing.expect_value(t, r.out.cursor, ui.Cursor.Arrow)
}

@(test)
a_text_color_in_the_style_paints_the_label_and_the_icon :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		widgets.button(cx, "Red", icon = ICON_TREE, style = {text_color = {255, 0, 0, 255}})
	}
	h: uitest.Harness
	uitest.init(&h, {size = {200, 100}, icon_font = ICON_FONT})
	defer uitest.destroy(&h)
	nothing: Nothing
	r := uitest.run(&h, &nothing, build)
	for i := 0; r.next.asap && i < 8; i += 1 {r = uitest.run(&h, &nothing, build)}
	glyphs := 0
	for inst in r.draw.instances {
		if inst.kind != .Glyph {continue}
		glyphs += 1
		testing.expect_value(t, inst.color, ui.Color{255, 0, 0, 255})
	}
	testing.expect_value(t, glyphs, 4) // the icon and three letters
}

FOCUSED_TEXT :: ui.Color{255, 0, 0, 255}

focused_text_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	widgets.button(cx, "Red", style = {focused = {text_color = FOCUSED_TEXT}})
}

// The color of the first glyph drawn.
glyph_color :: proc(r: ui.Frame_Result) -> ui.Color {
	for inst in r.draw.instances {
		if inst.kind == .Glyph {return inst.color}
	}
	return {}
}

@(test)
a_buttons_focused_look_sets_the_color_of_its_label :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {200, 100})
	defer uitest.destroy(&f.h)
	nothing: Nothing
	r := uitest.run(&f.h, &nothing, focused_text_build)
	testing.expect_value(t, glyph_color(r), ui.Color{220, 224, 229, 255})
	uitest.key(&f.h, "tab")
	r = uitest.run(&f.h, &nothing, focused_text_build)
	testing.expect_value(t, glyph_color(r), FOCUSED_TEXT)
}
