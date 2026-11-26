package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"

@(test)
disclosures_toggle_independently_and_leave_panel_controls_interactive :: proc(t: ^testing.T) {
	App :: struct {account, history, pinned, disabled: bool}
	build :: proc(cx: ^ui.Context, s: ^App) {
		signal: ui.Signal
		row := ui.Style{w = ui.px(120), h = ui.px(24)}
		if ui.v_flex(cx) {
			if ui.disclosure(cx, "Account", &s.account, &signal, row) {
				ui.label(cx, "Account details")
			}
			if s.account {
				if ui.checkbox(cx, "Pin account", &s.pinned, &signal, row) {ui.label(cx, "Pin")}
			}
			if ui.disclosure(cx, "History", &s.history, &signal, row, disabled = s.disabled) {
				ui.label(cx, "Recent activity")
			}
			if s.history {ui.label(cx, "Last sign-in")}
		}
	}
	h: uitest.Harness
	uitest.init(&h)
	defer uitest.destroy(&h)
	s := App{history = true}
	uitest.run(&h, &s, build)
	account, found := uitest.find(&h, {role = .Disclosure, name = "Account"})
	if !testing.expect(t, found && !account.expanded) {return}
	_, found = uitest.find(&h, {role = .Checkbox})
	testing.expect(t, !found)
	uitest.click(&h, account)
	uitest.run(&h, &s, build)
	account, _ = uitest.find(&h, {role = .Disclosure, name = "Account"})
	history, _ := uitest.find(&h, {role = .Disclosure, name = "History"})
	pin, visible := uitest.find(&h, {role = .Checkbox, name = "Pin account"})
	if !testing.expectf(t, s.account && account.expanded && account.focused && history.expanded && visible,
	                    "clicking the account trigger should reveal its panel:\n%s", uitest.dump_tree(&h, context.temp_allocator)) {return}
	testing.expect_value(t, account.text, "Account details")

	uitest.key(&h, "tab")
	uitest.key(&h, "space")
	uitest.run(&h, &s, build)
	pin, _ = uitest.find(&h, {role = .Checkbox})
	testing.expect(t, pin.focused && s.pinned && s.account)
	uitest.key(&h, "shift-tab")
	uitest.key(&h, "enter")
	uitest.run(&h, &s, build)
	account, _ = uitest.find(&h, {role = .Disclosure, name = "Account"})
	_, visible = uitest.find(&h, {role = .Checkbox})
	testing.expect(t, !s.account && !account.expanded && account.focused && !visible && s.history)
	uitest.key(&h, "tab")
	uitest.key(&h, "space")
	uitest.run(&h, &s, build)
	history, _ = uitest.find(&h, {role = .Disclosure, name = "History"})
	testing.expect(t, history.focused && !history.expanded && !s.history)

	s.history, s.disabled = true, true
	uitest.run(&h, &s, build)
	history, _ = uitest.find(&h, {role = .Disclosure, name = "History"})
	uitest.click(&h, history)
	uitest.run(&h, &s, build)
	history, _ = uitest.find(&h, {role = .Disclosure, name = "History"})
	testing.expect(t, history.disabled && history.expanded && !history.focused && s.history)
}

@(test)
progress_exposes_the_applications_range_and_value_without_taking_keyboard_focus :: proc(t: ^testing.T) {
	App :: struct {value: Maybe(f32)}
	build :: proc(cx: ^ui.Context, s: ^App) {
		signal: ui.Signal
		if ui.button(cx, "Start", &signal) {ui.label(cx, "Start")}
		if ui.progress(cx, "Upload", s.value, {w = ui.px(88), h = ui.px(24)}, min_value = -20, max_value = 80) {
			ui.label(cx, "Transferring")
		}
		if ui.button(cx, "Cancel", &signal) {ui.label(cx, "Cancel")}
	}
	h: uitest.Harness
	uitest.init(&h)
	defer uitest.destroy(&h)
	s: App
	uitest.run(&h, &s, build)
	bar, found := uitest.find(&h, {role = .Progress_Bar, name = "Upload"})
	if !testing.expect(t, found && bar.indeterminate) {return}
	testing.expect_value(t, bar.text, "Transferring")
	testing.expect_value(t, bar.rect.max - bar.rect.min, ui.Logical{88, 24})
	testing.expect_value(t, bar.range_value.min, f32(-20))
	testing.expect_value(t, bar.range_value.max, f32(80))

	for value in ([?]f32{-20, 0, 80}) {
		s.value = value
		uitest.run(&h, &s, build)
		bar, _ = uitest.find(&h, {role = .Progress_Bar, name = "Upload"})
		testing.expect(t, !bar.indeterminate)
		testing.expect_value(t, bar.range_value.value, value)
	}
	s.value = nil
	uitest.click(&h, bar)
	uitest.key(&h, "tab")
	uitest.key(&h, "tab")
	uitest.run(&h, &s, build)
	bar, _ = uitest.find(&h, {role = .Progress_Bar})
	cancel, _ := uitest.find(&h, {role = .Button, name = "Cancel"})
	testing.expect(t, bar.indeterminate && !bar.focused && cancel.focused)
}
