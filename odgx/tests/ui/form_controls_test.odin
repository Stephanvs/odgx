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

@(test)
slider_drags_past_its_edges_and_steps_back_from_a_short_last_interval :: proc(t: ^testing.T) {
	App :: struct {volume: f32, disabled: bool}
	build :: proc(cx: ^ui.Context, s: ^App) {
		signal: ui.Signal
		if ui.div(cx, {pad = ui.pad_all(10)}) {
			if ui.slider(cx, "Volume", &s.volume, {min = 2, max = 12, step = 3}, &signal,
			             style = {w = ui.px(100), h = ui.px(20)}, disabled = s.disabled) {
				if ui.div(cx, {w = ui.px((s.volume - 2) * 10), h = ui.grow()}) {}
			}
		}
	}
	h: uitest.Harness
	uitest.init(&h)
	defer uitest.destroy(&h)
	s := App{volume = 2}
	uitest.run(&h, &s, build)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {68, 20}})
	uitest.run(&h, &s, build)
	n, found := uitest.find(&h, {role = .Slider, name = "Volume"})
	testing.expect(t, found && n.focused)
	testing.expect_value(t, n.range_value, ui.Slider_Value{{2, 12, 3}, 8})
	uitest.pointer_move(&h, {200, 160})
	uitest.run(&h, &s, build)
	testing.expect_value(t, s.volume, f32(12))
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {0, 160}})
	uitest.run(&h, &s, build)
	testing.expect_value(t, s.volume, f32(2))
	for step in ([?]struct{key: string, value: f32}{
		{"up", 5}, {"right", 8}, {"end", 12}, {"left", 11}, {"down", 8},
		{"pageup", 12}, {"pagedown", 2}, {"left", 2}, {"end", 12}, {"home", 2},
	}) {
		uitest.key(&h, step.key)
		uitest.run(&h, &s, build)
		testing.expect_value(t, s.volume, step.value)
	}
	s.disabled = true
	uitest.key(&h, "end")
	uitest.run(&h, &s, build)
	n, _ = uitest.find(&h, {role = .Slider})
	testing.expect(t, n.disabled && !n.focused)
	uitest.click(&h, n)
	uitest.run(&h, &s, build)
	testing.expect_value(t, s.volume, f32(2))
}
