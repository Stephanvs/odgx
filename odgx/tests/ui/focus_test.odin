package ui_test

import "core:strings"
import "core:testing"
import "trellis:ui"
import "trellis:uitest"

Focus_App :: struct {
	clicks: int,
}

focus_build :: proc(cx: ^ui.Context, s: ^Focus_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(8), gap = 6}) {
		if ui.button(cx, "One").clicked {s.clicks += 1}
		ui.button(cx, "Two", kind = .Filled)
		ui.button(cx, "Off", disabled = true)
		ui.button(cx, "Three", kind = .Outlined)
	}
}

// The name of the focused button, or "" when none has focus.
focused_button :: proc(h: ^uitest.Harness) -> string {
	for n in uitest.find_all(h, {role = .Button}) {
		if n.focused {return n.name}
	}
	return ""
}

@(test)
tab_and_shift_tab_walk_the_buttons_in_order_wrap_and_skip_a_disabled_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {200, 200}})
	defer uitest.destroy(&h)
	s: Focus_App
	uitest.run(&h, &s, focus_build)
	testing.expect_value(t, focused_button(&h), "")

	got: [dynamic]string
	got.allocator = context.temp_allocator
	for chord in ([?]string{"tab", "tab", "tab", "tab", "shift-tab", "shift-tab", "shift-tab", "shift-tab"}) {
		uitest.key(&h, chord)
		uitest.run(&h, &s, focus_build)
		append(&got, focused_button(&h))
	}
	testing.expect_value(t, strings.join(got[:], " ", context.temp_allocator), "One Two Three One Three Two One Three")
}

@(test)
space_or_enter_on_a_focused_button_clicks_it_once :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {200, 200}})
	defer uitest.destroy(&h)
	s: Focus_App
	uitest.run(&h, &s, focus_build)

	uitest.key(&h, "space") // nothing is focused: no button to activate
	uitest.run(&h, &s, focus_build)
	testing.expect_value(t, s.clicks, 0)

	uitest.key(&h, "tab")
	uitest.key(&h, "space")
	uitest.run(&h, &s, focus_build)
	testing.expect_value(t, s.clicks, 1)

	uitest.key(&h, "enter")
	uitest.run(&h, &s, focus_build)
	testing.expect_value(t, s.clicks, 2)

	uitest.key(&h, "tab") // "Two" takes the next press
	uitest.key(&h, "enter")
	uitest.run(&h, &s, focus_build)
	testing.expect_value(t, s.clicks, 2)
}

// Lines of the draw list that draw a border in One Dark's border_focused.
focus_borders :: proc(h: ^uitest.Harness) -> int {
	return strings.count(uitest.dump_draw(h, context.temp_allocator), "border #47679eff")
}

@(test)
the_focus_look_shows_after_tab_and_not_after_a_click :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {200, 200})
	defer uitest.destroy(&f.h)
	s: Focus_App
	uitest.run(&f.h, &s, focus_build)
	testing.expect_value(t, focus_borders(&f.h), 0)

	uitest.key(&f.h, "tab")
	uitest.run(&f.h, &s, focus_build)
	one, _ := uitest.find(&f.h, {role = .Button, name = "One"})
	testing.expect(t, one.focused)
	testing.expect_value(t, focus_borders(&f.h), 1)

	two, _ := uitest.find(&f.h, {role = .Button, name = "Two"})
	uitest.click(&f.h, two)
	uitest.run(&f.h, &s, focus_build)
	testing.expect_value(t, focused_button(&f.h), "Two")
	testing.expect_value(t, focus_borders(&f.h), 0)
}
