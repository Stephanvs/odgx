package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Overlay_List_App :: struct {
	overlay: ui.Popup,
	modal:   bool,
	list:    ui.List_State,
}

// A list of 100 rows of 20 px, 100 by 80 px, in an open menu or an open modal.
overlay_list_build :: proc(cx: ^ui.Context, s: ^Overlay_List_App) {
	rows :: proc(cx: ^ui.Context, s: ^Overlay_List_App) {
		if ui.uniform_list(cx, &s.list, 100, row_height = 20, style = {w = ui.px(100), h = ui.px(80)}) {
			for row in s.list.visible.first ..< s.list.visible.end {
				if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
			}
		}
	}
	if s.modal {
		if ui.modal(cx, &s.overlay, ui.Float_Window_Top_Center{}, style = {pad = ui.pad_all(4)}) {rows(cx, s)}
	} else if ui.context_menu(cx, &s.overlay, ui.Float_At_Point{ui.popup_anchor(s.overlay)}, {pad = ui.pad_all(4)}) {rows(cx, s)}
}

// The second scroll lands 2 px left of the list, on the padding of the menu or
// the dialog that holds it. That box blocks the pointer, but it is painted
// below the list, so the run of scrolls stays with the list.
@(test)
a_run_of_scrolls_that_leaves_a_list_in_an_overlay_stays_with_the_list :: proc(t: ^testing.T) {
	for modal in ([2]bool{false, true}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}})
		defer uitest.destroy(&h)
		s := Overlay_List_App {
			overlay = ui.Popup_Open{anchor = {10, 10}},
			modal   = modal,
		}
		uitest.run(&h, &s, overlay_list_build)
		list, _ := uitest.find(&h, {role = .List})

		uitest.scroll(&h, list.rect.min + {1, 16}, {0, 20})
		uitest.run(&h, &s, overlay_list_build)
		testing.expectf(t, s.list.top_row == 1, "modal=%v: the first scroll moves the list one row, to %d", modal, s.list.top_row)
		uitest.scroll(&h, list.rect.min + {-2, 16}, {0, 20})
		uitest.run(&h, &s, overlay_list_build)
		testing.expectf(t, s.list.top_row == 2, "modal=%v: the second scroll of the run moves the list to row 2, not %d", modal, s.list.top_row)
	}
}
