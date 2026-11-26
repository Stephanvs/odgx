package ui_test

import "core:image/png"
import "core:os"
import "core:testing"
import "odgx:gpu"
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

@(test)
choice_groups_keep_one_tab_stop_and_select_enabled_values_in_display_order :: proc(t: ^testing.T) {
	App :: struct {
		density, format: int,
		disabled, reversed: bool,
	}
	build :: proc(cx: ^ui.Context, s: ^App) {
		signal: ui.Signal
		if ui.radio_group(cx, "Density", &s.density, disabled = s.disabled) {
			values := [3]int{40, 90, 10}
			names := [3]string{"Small", "Medium", "Large"}
			for i in 0 ..< len(values) {
				index := len(values) - 1 - i if s.reversed else i
				value, name := values[index], names[index]
				if ui.div(cx, id = value) {
					if ui.radio_option(cx, name, value, &signal, disabled = value == 90) {ui.label(cx, name, {text_size = 14})}
				}
			}
		}
		if ui.listbox(cx, "Format", &s.format, style = {dir = .Column}) {
			for name, i in ([3]string{"PNG", "JPEG", "SVG"}) {
				if ui.option(cx, name, i + 1, &signal, disabled = i == 1) {ui.label(cx, name, {text_size = 14})}
			}
		}
	}
	h: uitest.Harness
	uitest.init(&h)
	defer uitest.destroy(&h)
	s := App{density = 10, format = 1}
	uitest.run(&h, &s, build)
	uitest.key(&h, "tab")
	uitest.run(&h, &s, build)
	large, found := uitest.find(&h, {role = .Radio, name = "Large", within = .Radio_Group})
	testing.expect(t, found && large.checked && large.focused)
	uitest.key(&h, "right")
	uitest.run(&h, &s, build)
	small, _ := uitest.find(&h, {role = .Radio, name = "Small"})
	testing.expect(t, small.checked && small.focused)
	testing.expect_value(t, s.density, 40)
	s.reversed = true
	uitest.run(&h, &s, build)
	moved, _ := uitest.find(&h, {role = .Radio, name = "Small"})
	testing.expect(t, moved.focused && moved.id == small.id)
	uitest.key(&h, "up")
	uitest.run(&h, &s, build)
	testing.expect_value(t, s.density, 10)

	uitest.key(&h, "tab")
	uitest.run(&h, &s, build)
	png, _ := uitest.find(&h, {role = .Option, name = "PNG", within = .Listbox})
	testing.expect(t, png.selected && png.focused)
	uitest.key(&h, "down")
	uitest.key(&h, "down")
	uitest.run(&h, &s, build)
	svg, _ := uitest.find(&h, {role = .Option, name = "SVG"})
	testing.expect(t, svg.selected && svg.focused)
	testing.expect_value(t, s.format, 3)
	uitest.key(&h, "home")
	uitest.run(&h, &s, build)
	testing.expect_value(t, s.format, 1)
	uitest.click(&h, svg)
	uitest.run(&h, &s, build)
	testing.expect_value(t, s.format, 3)
	jpeg, _ := uitest.find(&h, {role = .Option, name = "JPEG"})
	uitest.click(&h, jpeg)
	uitest.run(&h, &s, build)
	testing.expect_value(t, s.format, 3)

	uitest.key(&h, "shift-tab")
	uitest.run(&h, &s, build)
	large, _ = uitest.find(&h, {role = .Radio, name = "Large"})
	testing.expect(t, large.focused && large.checked)
	s.disabled = true
	uitest.key(&h, "end")
	uitest.run(&h, &s, build)
	large, _ = uitest.find(&h, {role = .Radio, name = "Large"})
	testing.expect(t, large.disabled && large.checked && !large.focused)
	testing.expect_value(t, s.density, 10)
}

@(test)
select_previews_with_the_keyboard_and_commits_only_on_activation :: proc(t: ^testing.T) {
	App :: struct {
		format: ui.Select_State,
		panel_at: ui.Float,
		snap, disabled, svg_disabled: bool,
	}
	build :: proc(cx: ^ui.Context, s: ^App) {
		signal: ui.Signal
		if ui.div(cx, {dir = .Row, pad = ui.pad_all(8), gap = 8}) {
			if ui.select(cx, "Format", &s.format, &signal, style = {w = ui.px(70), h = ui.px(20)}, disabled = s.disabled) {
				ui.label(cx, "PNG" if s.format.value == 1 else "SVG")
				if ui.select_listbox(cx, &s.format, {dir = .Column}, placement = s.panel_at) {
					for name, i in ([3]string{"PNG", "JPEG", "SVG"}) {
						row := ui.Style{w = ui.px(70), h = ui.px(20)}
						if s.format.value == i + 1 {row.bg = GREEN}
						if open, ok := s.format.open.?; ok && open.highlighted == i + 1 {row.bg = BLUE}
						if ui.option(cx, name, i + 1, &signal, row, disabled = i == 1 || (i == 2 && s.svg_disabled)) {
							ui.label(cx, name)
						}
					}
				}
			}
			if ui.checkbox(cx, "Snap", &s.snap, &signal) {ui.label(cx, "Snap")}
		}
	}
	h: uitest.Harness
	uitest.init(&h, {size = {180, 100}})
	defer uitest.destroy(&h)
	s := App{format = {value = 1}}
	uitest.run(&h, &s, build)
	trigger, found := uitest.find(&h, {role = .Combobox, name = "Format"})
	testing.expect(t, found && !trigger.expanded)
	uitest.key(&h, "tab")
	uitest.key(&h, "down")
	uitest.run(&h, &s, build)
	trigger, _ = uitest.find(&h, {role = .Combobox})
	panel, visible := uitest.find(&h, {role = .Listbox, name = "Format"})
	testing.expect(t, visible && trigger.expanded && trigger.focused)
	testing.expect_value(t, panel.rect.min, ui.Logical{trigger.rect.min.x, trigger.rect.max.y})
	uitest.key(&h, "down")
	frame := uitest.run(&h, &s, build)
	for i := 0; frame.next.asap && i < 100; i += 1 {frame = uitest.run(&h, &s, build)}
	testing.expect(t, !frame.next.asap)
	png_option, _ := uitest.find(&h, {role = .Option, name = "PNG"})
	svg, _ := uitest.find(&h, {role = .Option, name = "SVG"})
	testing.expect(t, png_option.selected && !png_option.highlighted && svg.highlighted && !svg.selected)
	testing.expect_value(t, s.format.value, 1)
	{
		img, err := gpu.reference_render(uitest.last_draw(&h), nil)
		if !testing.expect_value(t, err, gpu.Error.None) {return}
		defer delete(img.pixels)
		testing.expect_value(t, canvas_pixel(img, 70, 38), GREEN)
		testing.expect_value(t, canvas_pixel(img, 70, 78), BLUE)
		os.make_directory_all(CAPTURE_DIR)
		testing.expect_value(t, png.save_to_file(CAPTURE_DIR + "/select-listbox.png", &img), nil)
	}
	uitest.key(&h, "escape")
	uitest.run(&h, &s, build)
	_, visible = uitest.find(&h, {role = .Listbox})
	testing.expect(t, !visible && s.format.value == 1)
	uitest.key(&h, "space")
	uitest.run(&h, &s, build)
	uitest.pointer_move(&h, center(svg))
	uitest.run(&h, &s, build)
	svg, _ = uitest.find(&h, {role = .Option, name = "SVG"})
	testing.expect(t, svg.highlighted && !svg.selected)
	s.svg_disabled = true
	uitest.key(&h, "enter")
	uitest.run(&h, &s, build)
	testing.expect(t, s.format.open != nil && s.format.value == 1)
	s.svg_disabled = false
	uitest.run(&h, &s, build)
	uitest.key(&h, "end")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, build)
	trigger, _ = uitest.find(&h, {role = .Combobox})
	testing.expect(t, trigger.focused && !trigger.expanded)
	testing.expect_value(t, s.format.value, 3)
	testing.expect_value(t, trigger.text, "SVG")

	uitest.click(&h, trigger)
	uitest.run(&h, &s, build)
	jpeg, found_jpeg := uitest.find(&h, {role = .Option, name = "JPEG"})
	testing.expect(t, found_jpeg && jpeg.disabled)
	uitest.click(&h, jpeg)
	uitest.run(&h, &s, build)
	testing.expect(t, s.format.open != nil && s.format.value == 3)
	uitest.click(&h, png_option)
	uitest.run(&h, &s, build)
	trigger, _ = uitest.find(&h, {role = .Combobox})
	testing.expect(t, trigger.focused && !trigger.expanded && s.format.value == 1)
	uitest.click(&h, trigger)
	uitest.run(&h, &s, build)
	snap, _ := uitest.find(&h, {role = .Checkbox})
	uitest.click(&h, snap)
	uitest.run(&h, &s, build)
	testing.expect(t, s.format.open == nil && !s.snap)
	uitest.key(&h, "enter")
	uitest.key(&h, "tab")
	uitest.run(&h, &s, build)
	snap, _ = uitest.find(&h, {role = .Checkbox})
	testing.expect(t, s.format.open == nil && snap.focused)
	s.panel_at = ui.Float_At_Point{{60, 6}}
	uitest.key(&h, "shift-tab")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, build)
	panel, visible = uitest.find(&h, {role = .Listbox, name = "Format"})
	testing.expect(t, visible)
	testing.expect_value(t, panel.rect.min, ui.Logical{60, 6})
	s.disabled = true
	uitest.key(&h, "enter")
	uitest.run(&h, &s, build)
	trigger, _ = uitest.find(&h, {role = .Combobox})
	testing.expect(t, trigger.disabled && !trigger.focused && !trigger.expanded && s.format.open == nil)
}
