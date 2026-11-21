package ui_test

import "core:testing"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

Tip_App :: struct {
	saves: int,
}

tip_build :: proc(cx: ^ui.Context, s: ^Tip_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(10)}) {
		save := test_button(cx, "Save")
		if save.clicked {s.saves += 1}
		if ui.tooltip(cx, save.id, ui.Float_At_Point{save.rect.min}, 500, {w = ui.px(120)}) {
			// Even a child that ordinarily takes clicks passes input through the tooltip.
			test_button(cx, "Save the file", style = {w = ui.grow()})
		}
	}
}

// Frames run 10 ms apart, and looks change at once, so only the tooltip asks
// for frames. The pointer reaches the button in the frame at 10 ms, so the
// tooltip is due at 510 ms.
@(test)
a_tooltip_shows_after_its_delay_on_a_deadline_and_a_press_hides_it :: proc(t: ^testing.T) {
	theme := example_style.one_dark()
	theme.metrics.hover_fade_ms = 0
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 200}, frame_ms = 10, theme = &theme})
	defer uitest.destroy(&h)
	s: Tip_App
	uitest.run(&h, &s, tip_build)
	save, _ := uitest.find(&h, {role = .Button, name = "Save"})

	uitest.pointer_move(&h, center(save))
	r := uitest.run(&h, &s, tip_build)
	_, shown := uitest.find(&h, {role = .Tooltip})
	testing.expect(t, !shown)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 510_000_000})

	uitest.advance(&h, 400) // the frame at 420 ms
	r = uitest.run(&h, &s, tip_build)
	_, shown = uitest.find(&h, {role = .Tooltip})
	testing.expect(t, !shown)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 510_000_000})

	uitest.advance(&h, 100) // the frame at 530 ms
	r = uitest.run(&h, &s, tip_build)
	tip, found := uitest.find(&h, {role = .Tooltip})
	testing.expect(t, found)
	testing.expect_value(t, tip.text, "Save the file")
	testing.expect_value(t, tip.rect.min, save.rect.min)
	testing.expect_value(t, tip.rect.max.x - tip.rect.min.x, f32(120))
	testing.expect_value(t, r.next, ui.Next_Frame{})
	save, _ = uitest.find(&h, {role = .Button, name = "Save"})
	testing.expect(t, save.hovered, "the tooltip takes no hover from its target")

	uitest.click(&h, save)
	uitest.run(&h, &s, tip_build)
	testing.expect_value(t, s.saves, 1)
	_, shown = uitest.find(&h, {role = .Tooltip})
	testing.expect(t, !shown, "a press hides the tooltip")
	uitest.advance(&h, 1000)
	r = uitest.run(&h, &s, tip_build)
	_, shown = uitest.find(&h, {role = .Tooltip})
	testing.expect(t, !shown, "and it stays hidden while the pointer stays")
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

disabled_tip_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	if ui.v_flex(cx, {pad = ui.pad_all(10)}) {
		save := test_button(cx, "Save", disabled = true)
		if ui.tooltip(cx, save.id, ui.Float_Below{save.id}, 500) {ui.label(cx, "Nothing to save")}
	}
}

@(test)
a_press_on_a_disabled_control_hides_its_tooltip :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {300, 200})
	defer uitest.destroy(&f.h)
	nothing: Nothing
	uitest.run(&f.h, &nothing, disabled_tip_build)
	save, _ := uitest.find(&f.h, {role = .Button, name = "Save"})
	uitest.pointer_move(&f.h, center(save))
	uitest.run(&f.h, &nothing, disabled_tip_build)
	uitest.advance(&f.h, 600)
	uitest.run(&f.h, &nothing, disabled_tip_build)
	_, shown := uitest.find(&f.h, {role = .Tooltip})
	testing.expect(t, shown)

	uitest.click(&f.h, save)
	uitest.run(&f.h, &nothing, disabled_tip_build)
	_, shown = uitest.find(&f.h, {role = .Tooltip})
	testing.expect(t, !shown, "a press hides the tooltip")
}
