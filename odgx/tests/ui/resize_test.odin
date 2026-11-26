package ui_test

import "core:fmt"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// A list that fills the window: 24 px rows.
filling_list_build :: proc(cx: ^ui.Context, s: ^List_App) {
	if ui.uniform_list(cx, &s.list, s.count, row_height = 24, style = {w = ui.grow(), h = ui.grow()}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, fmt.tprintf("Row %d", row))}
		}
	}
}

@(test)
a_resize_shows_the_new_rows_of_a_list_in_the_same_frame :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 240}})
	defer uitest.destroy(&h)
	s := List_App{count = 1000}
	uitest.run(&h, &s, filling_list_build)
	_, last, count := row_texts(&h)
	testing.expect_value(t, count, 10)

	uitest.resize(&h, {300, 480}, 2)
	r := uitest.run(&h, &s, filling_list_build)
	_, last, count = row_texts(&h)
	testing.expect_value(t, count, 20)
	testing.expect_value(t, last, "Row 19")
	testing.expect_value(t, r.draw.size_px, [2]i32{600, 960})
	list, _ := uitest.find(&h, {role = .List})
	testing.expect_value(t, list.rect, ui.Rect{{0, 0}, {300, 480}})
}
