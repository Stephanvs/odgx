package ui_test

import "core:strings"
import "core:testing"
import example_style "odgx:examples"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Menu_App :: struct {
	menu:         ui.Popup,
	below_clicks: int,
}

// The fill and shadows used by the opacity and drawing-limit tests.
painted_menu :: proc() -> ui.Style {
	return {
		dir = .Column, pad = ui.pad_all(4), shadows = example_style.palette.metrics.raised_shadows[:],
		bg = {0x2f, 0x34, 0x3e, 0xff}, border_w = 1,
	}
}

menu_build :: proc(cx: ^ui.Context, s: ^Menu_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(10)}) {
		below := test_button(cx, "Below", style = {w = ui.px(120)})
		if below.clicked {s.below_clicks += 1}
		if below.right_clicked {ui.popup_open(cx, &s.menu)}
		if ui.context_menu(cx, &s.menu, ui.Float_At_Point{ui.popup_anchor(s.menu)}, painted_menu()) {
			ui.label(cx, "Inside the menu")
		}
	}
}

@(test)
a_press_outside_an_open_menu_closes_it_and_reaches_nothing_else :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 200}})
	defer uitest.destroy(&h)
	s: Menu_App
	uitest.run(&h, &s, menu_build)
	below, _ := uitest.find(&h, {role = .Button, name = "Below"})

	uitest.click(&h, below, .Right)
	uitest.run(&h, &s, menu_build)
	testing.expect(t, ui.popup_is_open(s.menu))
	menu, found := uitest.find(&h, {role = .Menu})
	testing.expect(t, found)
	testing.expect_value(t, menu.rect.min, center(below)) // opened at the pointer

	// A press inside the menu keeps it open.
	uitest.click_at(&h, menu.rect.min + {6, 6})
	uitest.run(&h, &s, menu_build)
	testing.expect(t, ui.popup_is_open(s.menu))

	// The left end of the button is outside the menu: the press closes it and
	// is consumed, so the button under it is not clicked.
	uitest.click_at(&h, {14, below.rect.min.y + 4})
	uitest.run(&h, &s, menu_build)
	testing.expect(t, !ui.popup_is_open(s.menu))
	testing.expect_value(t, s.below_clicks, 0)
	_, still_built := uitest.find(&h, {role = .Menu})
	testing.expect(t, !still_built, "the same frame no longer builds the menu")

	uitest.click_at(&h, {14, below.rect.min.y + 4})
	uitest.run(&h, &s, menu_build)
	testing.expect_value(t, s.below_clicks, 1)
}

// A menu fades in over hover_fade_ms (60 ms) from the frame it opens: its fill
// is transparent there, then 1 - 2^(-16.7 / 60) = 17.5 percent opaque one
// 60 Hz frame later.
@(test)
a_menu_fades_in_from_the_frame_it_opens :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 200}})
	defer uitest.destroy(&h)
	s: Menu_App
	uitest.run(&h, &s, menu_build)
	below, _ := uitest.find(&h, {role = .Button, name = "Below"})
	uitest.click(&h, below, .Right)
	r := uitest.run(&h, &s, menu_build)
	testing.expect(t, ui.popup_is_open(s.menu))
	testing.expect(t, strings.contains(uitest.dump_draw(&h, context.temp_allocator), "#2f343e00 border"), "transparent in the frame it opens")
	testing.expect(t, r.next.asap)

	r = uitest.run(&h, &s, menu_build)
	testing.expect(t, strings.contains(uitest.dump_draw(&h, context.temp_allocator), "#2f343e2c border"), "17 percent one frame later")
	testing.expect(t, r.next.asap)

	uitest.advance(&h, 1000)
	r = uitest.run(&h, &s, menu_build)
	testing.expect(t, strings.contains(uitest.dump_draw(&h, context.temp_allocator), "#2f343eff border"), "opaque once the fade ends")
	testing.expect(t, !r.next.asap)
}
