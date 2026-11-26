package ui_test

import "core:testing"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

Button_View :: enum {Scoped, Labeled}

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
			if ui.button(cx, "Save changes", &button, disabled = s.disabled) {
				ui.label(cx, "Save")
			}
		case .Labeled:
			button = test_button(cx, "Save", name = "Save changes", disabled = s.disabled)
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
	fixtures.init(&h, {size = {300, 100}})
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
	fixtures.init(&h, {size = {300, 100}})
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
	if ui.uniform_list(cx, &s.list, 100, row_height = 24, style = {w = ui.px(200), h = ui.px(240)}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, disabled = true, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
		}
	}
}

@(test)
the_wheel_over_a_disabled_row_scrolls_its_list :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s: Disabled_Rows_App
	uitest.run(&h, &s, disabled_rows_build)
	uitest.scroll(&h, {100, 100}, {0, 24})
	uitest.run(&h, &s, disabled_rows_build)
	testing.expect_value(t, s.list.top_row, 1)
}

buttons_init :: proc(f: ^Instant) {
	f.theme = example_style.one_dark()
	f.theme.metrics.hover_fade_ms = 0
	fixtures.init(&f.h, {size = {200, 240}, theme = &f.theme, icon_font = ICON_FONT})
}


test_button :: proc(cx: ^ui.Context, caption: string, name := "", disabled := false, style := ui.Style{}, loc := #caller_location) -> (signal: ui.Signal) {
	st := style
	if st.h == {} {st.h = ui.px(22)}
	st.pad, st.align, st.cursor = ui.pad_xy(8, 0), .Center, .Pointer
	st.border, st.border_w = {0x47, 0x67, 0x9e, 0}, 1
	st.focused = {border = example_style.palette.colors.border_focused}
	if ui.button(cx, name if name != "" else caption, &signal, st, disabled, loc = loc) {ui.label(cx, caption)}
	return
}

filled_test_style :: proc(cx: ^ui.Context) -> ui.Style {
	c := &example_style.palette.colors
	return {bg = c.element_background, hover = {bg = c.element_hover}, active = {bg = c.element_active}}
}
