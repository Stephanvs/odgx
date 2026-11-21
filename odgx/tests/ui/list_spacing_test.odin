package ui_test

import "core:fmt"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"

@(private)
Spaced_List :: struct {
	list: ui.List_State,
	count: int,
	height: ui.Size,
	clicked: int,
}

@(private)
spaced_list :: proc(cx: ^ui.Context, s: ^Spaced_List) {
	if ui.uniform_list(cx, &s.list, s.count, 20, LIST_THUMB, {
		w = ui.px(200), h = s.height, gap = 10,
	}) {
		for i in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, selected = s.list.selected == i, style = {
				w = ui.grow(), margin = {3, 2, 5, 4},
			}, id = i) {
				if ui.interact(cx).clicked {s.clicked, s.list.selected = i, i}
				ui.label(cx, fmt.tprintf("Row %d", i))
			}
		}
	}
}

@(test)
virtual_rows_use_their_outer_slot_and_between_row_gap :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {300, 200}})
	defer uitest.destroy(&h)
	s := Spaced_List{count = 100_000, height = ui.px(80), clicked = -1}
	uitest.run(&h, &s, spaced_list)
	testing.expect_value(t, s.list.visible, ui.Row_Range{0, 3})
	for y in ([?]f32{16, 25, 31}) {uitest.click_at(&h, {10, y})}
	uitest.run(&h, &s, spaced_list)
	testing.expect_value(t, s.clicked, -1)
	uitest.click_at(&h, {10, 34})
	uitest.run(&h, &s, spaced_list)
	testing.expect_value(t, s.clicked, 1)
	uitest.scroll(&h, {100, 40}, {0, 25})
	uitest.run(&h, &s, spaced_list)
	testing.expect_value(t, s.list.visible, ui.Row_Range{1, 4})
	row, _ := uitest.find(&h, {role = .List_Item, contains = "Row 1"})
	testing.expect_value(t, row.rect, ui.Rect{{4, 8}, {198, 20}})
	uitest.key(&h, "pagedown")
	uitest.run(&h, &s, spaced_list)
	testing.expect_value(t, s.list.selected, 4)
	uitest.key(&h, "end")
	uitest.run(&h, &s, spaced_list)
	last, _ := uitest.find(&h, {role = .List_Item, contains = "Row 99999"})
	testing.expect_value(t, last.rect, ui.Rect{{4, 63}, {198, 75}})
	testing.expect_value(t, s.list.visible, ui.Row_Range{99_997, 100_000})
	drag(&h, {195, 69}, {195, 4})
	uitest.run(&h, &s, spaced_list)
	testing.expect_value(t, s.list.visible, ui.Row_Range{0, 3})

	s.count, s.height = 2, ui.fit()
	uitest.run(&h, &s, spaced_list)
	list, _ := uitest.find(&h, {role = .List})
	testing.expect_value(t, list.rect, ui.Rect{{0, 0}, {200, 50}})
}
