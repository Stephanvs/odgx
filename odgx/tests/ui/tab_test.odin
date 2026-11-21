package ui_test

import "core:fmt"
import "core:strings"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Tab_Doc :: struct {
	id:    int,
	title: string,
}

Tabs_App :: struct {
	docs:   [4]Tab_Doc,
	count:  int,
	active: int,
	margin: ui.Edges,
}

tabs_build :: proc(cx: ^ui.Context, s: ^Tabs_App) {
	if ui.tab_bar(cx, {w = ui.grow(), h = ui.px(32)}) {
		for i in 0 ..< s.count {
			tab, close: ui.Signal
			doc := s.docs[i]
			if ui.tab(cx, doc.title, i == s.active, &tab, {h = ui.grow(), gap = 4, margin = s.margin}, id = doc.id) {
				ui.label(cx, doc.title, {w = ui.px(60)})
				close_style := ui.Style{w = ui.px(16), h = ui.px(20)}
				if i == s.active || tab.hovered {
					if ui.tab_close(cx, fmt.tprintf("Close %s", doc.title), &close, close_style) {
						ui.label(cx, "x")
					}
				} else {
					ui.div(cx, close_style)
				}
			}
			if tab.clicked {s.active = i}
			if close.clicked {
				copy(s.docs[i:], s.docs[i + 1:s.count])
				s.count -= 1
				if s.active > i || s.active == s.count {s.active = max(s.active - 1, 0)}
				break
			}
		}
	}
}

tab_names :: proc(h: ^uitest.Harness) -> string {
	names: [dynamic]string
	names.allocator = context.temp_allocator
	for n in uitest.find_all(h, {role = .Tab}) {append(&names, n.name)}
	return strings.join(names[:], " ", context.temp_allocator)
}

@(test)
a_tab_closes_from_its_button_and_the_others_keep_their_identity :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {600, 100}})
	defer uitest.destroy(&h)
	s := Tabs_App{docs = {{1, "alpha"}, {2, "beta"}, {3, "gamma"}, {}}, count = 3, active = 2}
	uitest.run(&h, &s, tabs_build)
	testing.expect_value(t, tab_names(&h), "alpha beta gamma")
	bar, _ := uitest.find(&h, {role = .Tab_List})
	testing.expect_value(t, bar.rect, ui.Rect{{0, 0}, {600, 32}})
	gamma_close, shown := uitest.find(&h, {role = .Button, name = "Close gamma"})
	testing.expect(t, shown)

	// The close button of an inactive tab shows once the pointer is over the tab.
	alpha, _ := uitest.find(&h, {role = .Tab, name = "alpha"})
	uitest.pointer_move(&h, center(alpha))
	uitest.run(&h, &s, tabs_build)
	alpha_close, _ := uitest.find(&h, {role = .Button, name = "Close alpha"})
	uitest.click(&h, alpha_close)
	uitest.run(&h, &s, tabs_build)
	testing.expect_value(t, tab_names(&h), "beta gamma")
	testing.expect_value(t, s.active, 1)
	moved, _ := uitest.find(&h, {role = .Button, name = "Close gamma"})
	testing.expect_value(t, moved.id, gamma_close.id)
	testing.expect(t, moved.rect.min.x < gamma_close.rect.min.x, "the close button moved left with its tab")

	beta, _ := uitest.find(&h, {role = .Tab, name = "beta"})
	uitest.click(&h, beta)
	uitest.run(&h, &s, tabs_build)
	testing.expect_value(t, s.active, 0)
	beta, _ = uitest.find(&h, {role = .Tab, name = "beta"})
	testing.expect(t, beta.selected)
}

@(test)
changing_the_active_tab_reveals_it_and_the_wheel_can_scroll_away :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {120, 100}})
	defer uitest.destroy(&h)
	s := Tabs_App{docs = {{1, "alpha"}, {2, "beta"}, {3, "gamma"}, {}}, count = 3, margin = {0, 3, 0, 5}}
	uitest.run(&h, &s, tabs_build)
	s.active = 2
	uitest.run(&h, &s, tabs_build)
	gamma, _ := uitest.find(&h, {role = .Tab, name = "gamma"})
	testing.expect_value(t, gamma.rect, ui.Rect{{40, 0}, {120, 32}})

	uitest.scroll(&h, {60, 16}, {0, -100})
	uitest.run(&h, &s, tabs_build)
	gamma, _ = uitest.find(&h, {role = .Tab, name = "gamma"})
	testing.expect_value(t, gamma.rect.min.x, 140)
	s.active = 0
	uitest.run(&h, &s, tabs_build)
	alpha, _ := uitest.find(&h, {role = .Tab, name = "alpha"})
	testing.expect_value(t, alpha.rect, ui.Rect{{0, 0}, {80, 32}})
}

@(test)
one_tab_stop_navigates_selects_and_closes_documents :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, s: ^Tabs_App) {
		tabs_build(cx, s)
		button: ui.Signal
		ui.button(cx, "After tabs", &button)
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {120, 100}})
	defer uitest.destroy(&h)
	s := Tabs_App{docs = {{1, "alpha"}, {2, "beta"}, {3, "gamma"}, {}}, count = 3, active = 1}
	uitest.run(&h, &s, build)
	for step in ([?]struct {key, name: string, active: int}{
		{"tab", "beta", 1}, {"tab", "After tabs", 1}, {"shift-tab", "beta", 1},
		{"right", "gamma", 2}, {"right", "alpha", 0}, {"left", "gamma", 2},
		{"home", "alpha", 0}, {"end", "gamma", 2}, {"delete", "beta", 1},
		{"left", "alpha", 0}, {"tab", "After tabs", 0},
	}) {
		uitest.key(&h, step.key)
		uitest.run(&h, &s, build)
		node, found := uitest.find(&h, {name = step.name})
		testing.expectf(t, found && node.focused, "%s should focus %s", step.key, step.name)
		testing.expect_value(t, s.active, step.active)
		if node.role == .Tab {testing.expect(t, node.selected)}
	}
	testing.expect_value(t, tab_names(&h), "alpha beta")
}
