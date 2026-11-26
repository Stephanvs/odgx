package ui_test

import "core:testing"
import "odgx:ui"

// Each call describes the window differently, which a build must never do
// without input to react to.
unrepeatable_build :: proc(cx: ^ui.Context, user: rawptr) {
	calls := (^int)(user)
	calls^ += 1
	if ui.v_flex(cx) {
		ui.label(cx, "even" if calls^ % 2 == 0 else "odd")
	}
}

@(test)
a_build_that_is_not_repeatable_is_an_unsettled_finding_at_its_call_site :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	calls := 0
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, unrepeatable_build, &calls)
	testing.expect_value(t, calls, 2) // the settled pass, then the check
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok := r.findings[0].(ui.Unsettled)
	testing.expect(t, ok)
	testing.expect_value(t, finding.reason, ui.Unsettled_Reason.Content)
	testing.expect_value(t, finding.loc.line, 12)
}

unnamed_build :: proc(cx: ^ui.Context, _: rawptr) {
	if ui.div(cx, {w = ui.px(20), h = ui.px(20)}) {
		ui.interact(cx, {.Focus, .Click})
	}
}

@(test)
a_focusable_clickable_box_without_a_name_is_a_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, unnamed_build, nil)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok := r.findings[0].(ui.Unnamed_Control)
	testing.expect(t, ok)
	testing.expect_value(t, finding.role, ui.Role.Group)
	testing.expect_value(t, finding.loc.line, 32)
}

@(test)
a_repeatable_build_has_no_findings :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	r := ui.frame(&d.cx, {size = {200, 100}, scale = 1}, twenty_filled_boxes, nil)
	testing.expect_value(t, len(r.findings), 0)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{})
}

Drift_App :: struct {
	menu: ui.Popup,
}

// The menu's anchor moves each time the build runs again, which a repeatable
// build never does.
drifting_menu_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Drift_App)(user)
	if open, ok := &s.menu.(ui.Popup_Open); ok && ui.settling(cx) {open.anchor.x += 10}
	if ui.context_menu(cx, &s.menu, ui.Float_At_Point{ui.popup_anchor(s.menu)}) {
		ui.label(cx, "Item")
	}
}

@(test)
a_menu_that_the_check_places_elsewhere_is_an_unsettled_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s := Drift_App{menu = ui.Popup_Open{anchor = {10, 10}}}
	// The menu's first frame moves it into place and runs out of passes.
	ui.frame(&d.cx, {size = {200, 100}, scale = 1}, drifting_menu_build, &s)
	r := ui.frame(&d.cx, {time_ns = 16_000_000, size = {200, 100}, scale = 1}, drifting_menu_build, &s)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, ok := r.findings[0].(ui.Unsettled)
	testing.expect(t, ok)
	testing.expect_value(t, finding.reason, ui.Unsettled_Reason.Content)
	testing.expect_value(t, finding.loc.line, 69)
}
