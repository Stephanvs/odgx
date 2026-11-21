package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"

@(test)
a_vertical_slider_increases_upward_while_its_children_flow_in_a_row :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, value: ^f32) {
		slider: ui.Signal
		if ui.slider(cx, "Volume", value, {0, 100, 5}, &slider, {
			w = ui.px(50), h = ui.px(100), margin = {20, 0, 0, 0},
		}, orientation = .Vertical) {
			if ui.div(cx, {w = ui.px(10), h = ui.px(12)}) {}
			if ui.div(cx, {w = ui.px(15), h = ui.px(12)}) {}
		}
	}
	h: uitest.Harness
	uitest.init(&h)
	defer uitest.destroy(&h)
	value: f32
	uitest.run(&h, &value, build)
	expect_boxes(t, rects_of(&h, .Group), {{0, 20, 10, 12}, {10, 20, 15, 12}})
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {8, 100}})
	uitest.run(&h, &value, build)
	testing.expect_value(t, value, 20)
	uitest.pointer_move(&h, {45, 45})
	uitest.run(&h, &value, build)
	testing.expect_value(t, value, 75)
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {220, 10}})
	uitest.run(&h, &value, build)
	testing.expect_value(t, value, 100)
	uitest.key(&h, "down")
	uitest.run(&h, &value, build)
	testing.expect_value(t, value, 95)
}

@(test)
a_column_of_tabs_navigates_and_reveals_along_its_height :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, active: ^int) {
		if ui.tab_bar(cx, {dir = .Column, w = ui.px(64), h = ui.px(55), pad = {3, 0, 2, 0}, gap = 2}) {
			for name, i in ([3]string{"A", "B", "C"}) {
				s: ui.Signal
				if ui.tab(cx, name, active^ == i, &s, {w = ui.grow(), h = ui.px(30), margin = {2, 0, 4, 0}}, id = i) {}
				if s.clicked {active^ = i}
			}
		}
		button: ui.Signal
		ui.button(cx, "After", &button)
	}
	h: uitest.Harness
	uitest.init(&h)
	defer uitest.destroy(&h)
	active := 0
	uitest.run(&h, &active, build)
	expect_boxes(t, rects_of(&h, .Tab), {{0, 5, 64, 30}, {0, 43, 64, 30}, {0, 81, 64, 30}})
	for step in ([?]struct {key, name: string, index: int}{
		{"tab", "A", 0}, {"right", "A", 0}, {"down", "B", 1},
		{"end", "C", 2}, {"up", "B", 1}, {"home", "A", 0}, {"up", "C", 2},
	}) {
		uitest.key(&h, step.key)
		uitest.run(&h, &active, build)
		tab, ok := uitest.find(&h, {role = .Tab, name = step.name})
		testing.expect(t, ok && tab.focused && tab.selected)
		testing.expect_value(t, active, step.index)
		testing.expectf(t, tab.rect.min.y >= 3 && tab.rect.max.y <= 53, "tab outside the padded viewport: %v", tab.rect)
	}
	uitest.scroll(&h, {12, 20}, {0, -20})
	uitest.run(&h, &active, build)
	last, _ := uitest.find(&h, {role = .Tab, name = "C"})
	testing.expect_value(t, last.rect, ui.Rect{{0, 43}, {64, 73}})
	uitest.key(&h, "tab")
	uitest.run(&h, &active, build)
	after, _ := uitest.find(&h, {name = "After"})
	testing.expect(t, after.focused)
}
