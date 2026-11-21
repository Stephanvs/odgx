package ui_test

import "core:fmt"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

LIST_THUMB :: ui.List_Scrollbar{width = 6, min_height = 25, inset = 2, style = {bg = {120, 130, 140, 255}}}

List_App :: struct {
	list:   ui.List_State,
	count:  int,
	opened: int,
	clicks: int,
}

// A 240 px list at the window's top-left holds ten 24 px rows.
list_build :: proc(cx: ^ui.Context, s: ^List_App) {
	if ui.uniform_list(cx, &s.list, s.count, row_height = 24, scrollbar = LIST_THUMB, style = {w = ui.px(200), h = ui.px(240)}) {
		if ui.action(cx, ui.Std.Confirm) {s.opened += 1}
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, selected = row == s.list.selected, style = {w = ui.grow()}, id = row) {
				if ui.interact(cx).clicked {
					s.list.selected = row
					s.clicks += 1
				}
				ui.label(cx, fmt.tprintf("Row %d", row))
			}
		}
	}
}

row_texts :: proc(h: ^uitest.Harness) -> (first, last: string, count: int) {
	rows := uitest.find_all(h, {role = .List_Item})
	if len(rows) == 0 {return}
	return rows[0].text, rows[len(rows) - 1].text, len(rows)
}

@(test)
a_list_of_100_000_rows_builds_only_the_rows_in_view :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s := List_App{count = 100_000}
	uitest.run(&h, &s, list_build)
	first, last, count := row_texts(&h)
	testing.expect_value(t, count, 10)
	testing.expect_value(t, first, "Row 0")
	testing.expect_value(t, last, "Row 9")
	testing.expect_value(t, s.list.visible, ui.Row_Range{0, 10})
	// The window, the list, ten rows with a label each, and the scrollbar.
	testing.expect_value(t, len(uitest.find_all(&h, {})), 23)
	rows := uitest.find_all(&h, {role = .List_Item})
	testing.expect_value(t, rows[9].rect, ui.Rect{{0, 216}, {200, 240}})
}

@(test)
the_keys_move_the_selection_and_scroll_it_into_view :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s := List_App{count = 100_000}
	uitest.run(&h, &s, list_build)
	uitest.key(&h, "tab")
	for _ in 0 ..< 12 {uitest.key(&h, "down")}
	uitest.run(&h, &s, list_build)
	list, _ := uitest.find(&h, {role = .List})
	testing.expect(t, list.focused)
	testing.expect_value(t, s.list.selected, 12)
	testing.expect_value(t, s.list.top_row, 3)
	first, last, _ := row_texts(&h)
	testing.expect_value(t, first, "Row 3")
	testing.expect_value(t, last, "Row 12")
	selected, _ := uitest.find(&h, {role = .List_Item, contains = "Row 12"})
	testing.expect(t, selected.selected)
	testing.expect_value(t, selected.rect, ui.Rect{{0, 216}, {200, 240}})

	uitest.key(&h, "end")
	uitest.run(&h, &s, list_build)
	testing.expect_value(t, s.list.selected, 99_999)
	first, last, _ = row_texts(&h)
	testing.expect_value(t, first, "Row 99990")
	testing.expect_value(t, last, "Row 99999")

	uitest.key(&h, "pageup")
	uitest.run(&h, &s, list_build)
	testing.expect_value(t, s.list.selected, 99_989)
	testing.expect_value(t, s.list.top_row, 99_989)

	uitest.key(&h, "home")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, list_build)
	testing.expect_value(t, s.list.selected, 0)
	testing.expect_value(t, s.list.top_row, 0)
	testing.expect_value(t, s.opened, 1)
}

@(test)
the_wheel_scrolls_by_pixels_and_a_click_on_a_row_focuses_the_list :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s := List_App{count = 100}
	uitest.run(&h, &s, list_build)
	uitest.scroll(&h, {100, 100}, {0, 30})
	uitest.run(&h, &s, list_build)
	testing.expect_value(t, s.list.top_row, 1)
	testing.expect_value(t, s.list.top_offset, 6)
	first, last, count := row_texts(&h)
	testing.expect_value(t, count, 11)
	testing.expect_value(t, first, "Row 1")
	testing.expect_value(t, last, "Row 11")
	row, _ := uitest.find(&h, {role = .List_Item, contains = "Row 1"})
	testing.expect_value(t, row.rect, ui.Rect{{0, -6}, {200, 18}})

	// Far past the end: the list stops with its last row at the bottom.
	uitest.scroll(&h, {100, 100}, {0, 10_000})
	uitest.run(&h, &s, list_build)
	testing.expect_value(t, s.list.top_row, 90)
	testing.expect_value(t, s.list.top_offset, 0)

	row, _ = uitest.find(&h, {role = .List_Item, contains = "Row 95"})
	uitest.click(&h, row)
	uitest.run(&h, &s, list_build)
	testing.expect_value(t, s.list.selected, 95)
	list, _ := uitest.find(&h, {role = .List})
	testing.expect(t, list.focused)
}

Nested_App :: struct {
	outer, inner: ui.List_State,
}

// Outer rows are 120 px tall. The first one holds a 96 px list of ten 24 px
// rows, which can scroll 144 px; its center is at (100, 60).
nested_list_build :: proc(cx: ^ui.Context, s: ^Nested_App) {
	if ui.uniform_list(cx, &s.outer, 50, row_height = 120, style = {w = ui.px(200), h = ui.px(240)}) {
		for row in s.outer.visible.first ..< s.outer.visible.end {
			if ui.list_item(cx, style = {w = ui.grow()}, id = row) {
				if row > 0 {
					ui.label(cx, fmt.tprintf("Outer %d", row))
				} else if ui.uniform_list(cx, &s.inner, 10, row_height = 24, style = {w = ui.grow(), h = ui.px(96)}) {
					for inner in s.inner.visible.first ..< s.inner.visible.end {
						if ui.list_item(cx, style = {w = ui.grow()}, id = inner) {ui.label(cx, fmt.tprintf("Inner %d", inner))}
					}
				}
			}
		}
	}
}

@(test)
a_nested_list_keeps_a_run_of_scrolls_and_hands_the_next_run_outward_at_its_end :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s: Nested_App
	uitest.run(&h, &s, nested_list_build)
	for _ in 0 ..< 4 {uitest.scroll(&h, {100, 60}, {0, 50})}
	uitest.run(&h, &s, nested_list_build)
	testing.expect_value(t, s.inner.top_row, 6) // 144 px, the end
	testing.expect_value(t, s.inner.top_offset, 0)
	testing.expect_value(t, s.outer, ui.List_State{visible = {0, 2}})

	uitest.advance(&h, 600)
	uitest.scroll(&h, {100, 60}, {0, 50})
	uitest.run(&h, &s, nested_list_build)
	testing.expect_value(t, s.inner.top_row, 6)
	testing.expect_value(t, s.outer.top_row, 0)
	testing.expect_value(t, s.outer.top_offset, 50)
}

// nested_list_build with rows that take clicks.
nested_click_build :: proc(cx: ^ui.Context, s: ^Nested_App) {
	if ui.uniform_list(cx, &s.outer, 50, row_height = 120, style = {w = ui.px(200), h = ui.px(240)}) {
		for row in s.outer.visible.first ..< s.outer.visible.end {
			if ui.list_item(cx, style = {w = ui.grow()}, id = row) {
				ui.interact(cx)
				if row > 0 {
					ui.label(cx, fmt.tprintf("Outer %d", row))
				} else if ui.uniform_list(cx, &s.inner, 10, row_height = 24, style = {w = ui.grow(), h = ui.px(96)}) {
					for inner in s.inner.visible.first ..< s.inner.visible.end {
						if ui.list_item(cx, style = {w = ui.grow()}, id = inner) {
							ui.interact(cx)
							ui.label(cx, fmt.tprintf("Inner %d", inner))
						}
					}
				}
			}
		}
	}
}

@(test)
a_click_on_a_row_of_an_inner_list_focuses_the_inner_list :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s: Nested_App
	uitest.run(&h, &s, nested_click_build)
	row, _ := uitest.find(&h, {role = .List_Item, contains = "Inner 1"})
	uitest.click(&h, row)
	uitest.run(&h, &s, nested_click_build)
	lists := uitest.find_all(&h, {role = .List})
	testing.expect(t, !lists[0].focused && lists[1].focused, "the inner list has focus, the outer one does not")

	uitest.key(&h, "down")
	uitest.run(&h, &s, nested_click_build)
	testing.expect_value(t, s.inner.selected, 1)
	testing.expect_value(t, s.outer.selected, 0)
}

Growing_List_App :: struct {
	list: ui.List_State,
}

// A list that grows to the window's height; its rows are 24 px.
growing_list_build :: proc(cx: ^ui.Context, s: ^Growing_List_App) {
	if ui.uniform_list(cx, &s.list, 100, row_height = 24, style = {w = ui.px(200), h = ui.grow()}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, fmt.tprintf("Row %d", row))}
		}
	}
}

@(test)
a_key_that_arrives_with_a_resize_reveals_the_selection_in_the_new_height :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 240}})
	defer uitest.destroy(&h)
	s: Growing_List_App
	uitest.run(&h, &s, growing_list_build)
	uitest.key(&h, "tab")
	uitest.run(&h, &s, growing_list_build)

	uitest.resize(&h, {300, 96})
	uitest.key(&h, "end")
	r := uitest.run(&h, &s, growing_list_build)
	testing.expect_value(t, s.list.selected, 99)
	testing.expect_value(t, s.list.visible, ui.Row_Range{96, 100})
	_, last, _ := row_texts(&h)
	testing.expect_value(t, last, "Row 99")
	testing.expect(t, !r.next.asap)
}

Sized_List_App :: struct {
	list: ui.List_State,
	h:    ui.Size,
}

sized_list_build :: proc(cx: ^ui.Context, s: ^Sized_List_App) {
	if ui.uniform_list(cx, &s.list, 100, row_height = 24, scrollbar = LIST_THUMB, style = {w = ui.px(200), h = s.h}) {
		for row in s.list.visible.first ..< s.list.visible.end {
			if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
		}
	}
}

@(test)
a_fixed_height_list_counts_its_rows_in_the_height_its_limits_give_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s := Sized_List_App{h = {kind = .Fixed, value = 96, min = 240}}
	uitest.run(&h, &s, sized_list_build)
	list, _ := uitest.find(&h, {role = .List})
	testing.expect_value(t, list.rect, ui.Rect{{0, 0}, {200, 240}})
	testing.expect_value(t, s.list.visible, ui.Row_Range{0, 10})

	s.h = {kind = .Fixed, value = 240, max = 96}
	uitest.run(&h, &s, sized_list_build)
	testing.expect_value(t, s.list.visible, ui.Row_Range{0, 4})
}

@(test)
a_list_of_zero_height_builds_no_row :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s := Sized_List_App{h = ui.px(0)}
	uitest.run(&h, &s, sized_list_build)
	testing.expect_value(t, s.list.visible, ui.Row_Range{0, 0})
	testing.expect_value(t, len(uitest.find_all(&h, {role = .List_Item})), 0)
}

// Presses at `from`, moves to `to`, and releases there.
drag :: proc(h: ^uitest.Harness, from, to: ui.Logical) {
	uitest.pointer_move(h, from)
	uitest.send(h, ui.Pointer_Event{kind = .Down, pos = from, button = .Left})
	uitest.send(h, ui.Pointer_Event{kind = .Move, pos = to})
	uitest.send(h, ui.Pointer_Event{kind = .Up, pos = to, button = .Left})
}

// The thumb is 6 px wide at the list's right edge, from x = 192 to 198.
@(test)
the_thumb_of_a_list_one_row_tall_can_be_dragged :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s := Sized_List_App{h = ui.px(24)}
	uitest.run(&h, &s, sized_list_build)
	uitest.run(&h, &s, sized_list_build)
	drag(&h, {195, 5}, {195, 193})
	uitest.run(&h, &s, sized_list_build)
	testing.expect_value(t, s.list.top_row, 99)
}

Clipped_List_App :: struct {
	list: ui.List_State,
}

// A 240 px list inside a container that clips it to its top 48 px.
clipped_list_build :: proc(cx: ^ui.Context, s: ^Clipped_List_App) {
	if ui.div(cx, {w = ui.px(200), h = ui.px(48), clip = true}) {
		if ui.uniform_list(cx, &s.list, 100, row_height = 24, scrollbar = LIST_THUMB, style = {w = ui.px(200), h = ui.px(240)}) {
			for row in s.list.visible.first ..< s.list.visible.end {
				if ui.list_item(cx, style = {w = ui.grow()}, id = row) {ui.label(cx, "Row")}
			}
		}
	}
}

// Scrolled to the end, the thumb sits at y = 215 to 240, below the container.
@(test)
a_thumb_outside_its_containers_clip_is_neither_drawn_nor_dragged :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 300}})
	defer uitest.destroy(&h)
	s: Clipped_List_App
	uitest.run(&h, &s, clipped_list_build)
	uitest.scroll(&h, {100, 20}, {0, 10_000})
	r := uitest.run(&h, &s, clipped_list_build)
	testing.expect_value(t, s.list.top_row, 90)
	for inst in r.draw.instances {
		testing.expectf(t, r.draw.clips[inst.clip].max.y <= 48, "an instance is clipped to %v", r.draw.clips[inst.clip])
	}

	uitest.advance(&h, 600)
	drag(&h, {195, 225}, {195, 125})
	uitest.run(&h, &s, clipped_list_build)
	testing.expect_value(t, s.list.top_row, 90)
}

@(test)
list_move_clamps_and_list_reset_goes_back_to_the_top :: proc(t: ^testing.T) {
	s := ui.List_State{top_row = 40, top_offset = 3, selected = 45}
	ui.list_move(&s, 10, 50)
	testing.expect_value(t, s.selected, 49)
	testing.expect(t, s.reveal)
	ui.list_move(&s, -100, 50)
	testing.expect_value(t, s.selected, 0)
	ui.list_move(&s, 1, 0)
	testing.expect_value(t, s.selected, 0)
	ui.list_reset(&s)
	testing.expect_value(t, s, ui.List_State{})
}
