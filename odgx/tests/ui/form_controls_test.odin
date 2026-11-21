package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"

@(test)
checkbox_and_switch_expose_the_application_value_and_toggle_once_per_activation :: proc(t: ^testing.T) {
	App :: struct {snap, sound, disabled: bool}
	build :: proc(cx: ^ui.Context, s: ^App) {
		signal: ui.Signal
		if ui.checkbox(cx, "Snap", &s.snap, &signal, disabled = s.disabled) {
			ui.label(cx, "On" if s.snap else "Off")
		}
		if ui.toggle(cx, "Sound", &s.sound, &signal, style = {w = ui.px(51), h = ui.px(18)}) {
			if ui.div(cx, {w = ui.px(5), h = ui.px(5)}) {}
		}
	}
	h: uitest.Harness
	uitest.init(&h)
	defer uitest.destroy(&h)
	s := App{sound = true}
	uitest.run(&h, &s, build)
	sound, found := uitest.find(&h, {role = .Switch, name = "Sound"})
	testing.expect(t, found && sound.checked)
	testing.expect_value(t, sound.rect.max - sound.rect.min, ui.Logical{51, 18})
	uitest.click(&h, sound)
	uitest.run(&h, &s, build)
	sound, _ = uitest.find(&h, {role = .Switch, name = "Sound"})
	testing.expect(t, sound.focused && !sound.checked && !s.sound)

	uitest.key(&h, "tab")
	uitest.key(&h, "space")
	uitest.run(&h, &s, build)
	snap, _ := uitest.find(&h, {role = .Checkbox, name = "Snap"})
	testing.expect(t, s.snap && snap.checked && snap.focused)
	testing.expect_value(t, snap.text, "On")

	at := (snap.rect.min + snap.rect.max) / 2
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = at})
	uitest.run(&h, &s, build)
	s.disabled = true
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = at})
	uitest.run(&h, &s, build)
	snap, _ = uitest.find(&h, {role = .Checkbox, name = "Snap"})
	testing.expect(t, snap.checked && snap.disabled && !snap.focused && s.snap)
	uitest.key(&h, "tab")
	uitest.run(&h, &s, build)
	sound, _ = uitest.find(&h, {role = .Switch, name = "Sound"})
	testing.expect(t, sound.focused)
}
