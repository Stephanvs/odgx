package ui_test

import "core:strings"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Menu_Keys_App :: struct {
	menu:    ui.Popup,
	chosen:  string,
	choices: int,
}

MENU_ITEMS :: [4]string{"Cut", "Copy", "Paste", "Delete"}

menu_keys_build :: proc(cx: ^ui.Context, s: ^Menu_Keys_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(10), gap = 6}) {
		if test_button(cx, "Owner", style = {w = ui.px(120)}).right_clicked {ui.popup_open(cx, &s.menu)}
		test_button(cx, "Other")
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
	fixtures.init(&h, {size = {300, 260}})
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
	fixtures.init(&h, {size = {300, 260}})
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
	fixtures.init(&h, {size = {300, 260}})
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

// The highlight follows the pointer onto an item, keys move it on from there,
// and a pointer resting on an item does not pull it back.
@(test)
the_pointer_moving_onto_a_menu_item_moves_the_highlight_there :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 260}})
	defer uitest.destroy(&h)
	s: Menu_Keys_App
	open_menu(&h, &s)
	uitest.key(&h, "down")
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, highlighted_item(&h), "Cut")

	delete_item, _ := uitest.find(&h, {role = .Menu_Item, name = "Delete"})
	uitest.pointer_move(&h, center(delete_item))
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, highlighted_item(&h), "Delete")

	uitest.key(&h, "up")
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, highlighted_item(&h), "Copy")

	paste, _ := uitest.find(&h, {role = .Menu_Item, name = "Paste"})
	uitest.pointer_move(&h, center(paste))
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, highlighted_item(&h), "Copy") // a disabled item takes no highlight

	uitest.key(&h, "enter")
	uitest.run(&h, &s, menu_keys_build)
	testing.expect_value(t, s.chosen, "Copy")
}

Two_Menus_App :: struct {
	menus:  [2]ui.Popup,
	chosen: [2]int,
}

// One call site builds a menu under each of two parents with explicit ids.
two_menus_build :: proc(cx: ^ui.Context, s: ^Two_Menus_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow()}) {
		for i in 0 ..< 2 {
			if ui.div(cx, {w = ui.px(100), h = ui.px(20)}, id = i) {
				if ui.context_menu(cx, &s.menus[i]) {
					if ui.menu_item(cx, "Go").clicked {s.chosen[i] += 1}
				}
			}
		}
	}
}

// A press on the first menu's item, then the second menu replaces the first
// under the pointer before the release: the release is no click.
@(test)
menus_built_at_one_call_site_under_different_parents_are_different_menus :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 200}})
	defer uitest.destroy(&h)
	s: Two_Menus_App
	s.menus[0] = ui.Popup_Open{anchor = {20, 60}}
	uitest.run(&h, &s, two_menus_build)
	first, _ := uitest.find(&h, {role = .Menu_Item, name = "Go"})

	uitest.pointer_move(&h, center(first))
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(first)})
	uitest.run(&h, &s, two_menus_build)
	s.menus = {nil, ui.Popup_Open{anchor = {20, 60}}}
	uitest.run(&h, &s, two_menus_build)
	second, _ := uitest.find(&h, {role = .Menu_Item, name = "Go"})
	testing.expect_value(t, second.rect, first.rect)
	testing.expect(t, second.id != first.id, "each menu's item has an id of its own")

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = center(first)})
	uitest.run(&h, &s, two_menus_build)
	testing.expect_value(t, s.chosen, [2]int{0, 0})
}
