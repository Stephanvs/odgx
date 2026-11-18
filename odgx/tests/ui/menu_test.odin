package ui_test

import "core:strings"
import "core:testing"
import "trellis:ui"
import "trellis:uitest"

Menu_Keys_App :: struct {
	menu:    ui.Popup,
	chosen:  string,
	choices: int,
}

MENU_ITEMS :: [4]string{"Cut", "Copy", "Paste", "Delete"}

menu_keys_build :: proc(cx: ^ui.Context, s: ^Menu_Keys_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(10), gap = 6}) {
		if ui.button(cx, "Owner", style = {w = ui.px(120)}).right_clicked {ui.popup_open(cx, &s.menu)}
		ui.button(cx, "Other")
		if ui.context_menu(cx, &s.menu) {
			items := MENU_ITEMS
			for name, i in items {
				if ui.menu_item(cx, name, shortcut = "Ctrl+X" if i == 0 else "", disabled = name == "Paste", id = i).clicked {
					s.chosen = name
					s.choices += 1
				}
			}
		}
	}
}

// The highlighted item's name, or "" when none is.
highlighted_item :: proc(h: ^uitest.Harness) -> string {
	for n in uitest.find_all(h, {role = .Menu_Item}) {
		if n.selected {return n.name}
	}
	return ""
}

// Tab to "Owner", then open the menu on it.
open_menu :: proc(h: ^uitest.Harness, s: ^Menu_Keys_App) {
	uitest.run(h, s, menu_keys_build)
	uitest.key(h, "tab")
	owner, _ := uitest.find(h, {role = .Button, name = "Owner"})
	uitest.click(h, owner, .Right)
	uitest.run(h, s, menu_keys_build)
}

@(test)
arrows_move_the_highlight_past_disabled_items_and_enter_chooses :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {300, 260}})
	defer uitest.destroy(&h)
	s: Menu_Keys_App
	open_menu(&h, &s)
	menu, _ := uitest.find(&h, {role = .Menu})
	testing.expect(t, menu.focused, "an open menu has focus")
	testing.expect_value(t, highlighted_item(&h), "")

	got: [dynamic]string
	got.allocator = context.temp_allocator
	for chord in ([?]string{"down", "down", "down", "down", "up", "home", "end", "tab"}) {
		uitest.key(&h, chord)
		uitest.run(&h, &s, menu_keys_build)
		append(&got, highlighted_item(&h))
	}
	testing.expect_value(t, strings.join(got[:], " ", context.temp_allocator), "Cut Copy Delete Cut Delete Cut Delete Delete")
	menu, _ = uitest.find(&h, {role = .Menu})
	testing.expect(t, menu.focused, "Tab stays inside the menu")

	uitest.key(&h, "enter")
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, s.chosen, "Delete")
	testing.expect_value(t, s.choices, 1)
	testing.expect(t, !ui.popup_is_open(s.menu))
	owner, _ := uitest.find(&h, {role = .Button, name = "Owner"})
	testing.expect(t, owner.focused, "focus is back on the menu's opener")
}

@(test)
escape_closes_the_menu_and_gives_focus_back :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {300, 260}})
	defer uitest.destroy(&h)
	s: Menu_Keys_App
	open_menu(&h, &s)
	testing.expect(t, ui.popup_is_open(s.menu))

	uitest.key(&h, "down")
	uitest.key(&h, "escape")
	uitest.run(&h, &s, menu_keys_build)
	testing.expect(t, !ui.popup_is_open(s.menu))
	testing.expect_value(t, s.choices, 0)
	_, built := uitest.find(&h, {role = .Menu})
	testing.expect(t, !built)
	owner, _ := uitest.find(&h, {role = .Button, name = "Owner"})
	testing.expect(t, owner.focused, "focus is back on the menu's opener")

	// Focus is back where Tab left it, so Tab goes on from there.
	uitest.key(&h, "tab")
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, focused_button(&h), "Other")
}

@(test)
a_click_on_a_menu_item_chooses_it_and_a_disabled_one_does_nothing :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {300, 260}})
	defer uitest.destroy(&h)
	s: Menu_Keys_App
	open_menu(&h, &s)

	paste, _ := uitest.find(&h, {role = .Menu_Item, name = "Paste"})
	testing.expect(t, paste.disabled)
	uitest.click(&h, paste)
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, s.choices, 0)
	testing.expect(t, ui.popup_is_open(s.menu))

	copy_item, _ := uitest.find(&h, {role = .Menu_Item, name = "Copy"})
	uitest.click(&h, copy_item)
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, s.chosen, "Copy")
	testing.expect(t, !ui.popup_is_open(s.menu))
}
