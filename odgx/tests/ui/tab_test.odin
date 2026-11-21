package ui_test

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
}

tabs_build :: proc(cx: ^ui.Context, s: ^Tabs_App) {
	if ui.tab_bar(cx) {
		for i in 0 ..< s.count {
			t := ui.tab(cx, s.docs[i].title, active = i == s.active, id = s.docs[i].id)
			if t.clicked {s.active = i}
			if t.close_clicked {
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
