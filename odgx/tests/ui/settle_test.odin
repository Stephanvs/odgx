package ui_test

import "core:fmt"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Counter :: struct {
	count: int,
}

// The label that shows the count is built before the button that changes it.
counter_build :: proc(cx: ^ui.Context, s: ^Counter) {
	if ui.v_flex(cx, {gap = 4}) {
		ui.label(cx, fmt.tprintf("Count %d", s.count))
		if test_button(cx, "Add").clicked {s.count += 1}
	}
}

@(test)
a_click_shows_its_effect_on_a_label_built_before_the_button_in_the_same_frame :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Counter
	uitest.run(&h, &s, counter_build)
	add, _ := uitest.find(&h, {role = .Button, name = "Add"})

	uitest.click(&h, add)
	r := uitest.run(&h, &s, counter_build)
	testing.expect_value(t, s.count, 1) // the handler ran once, though the frame was built twice
	label, _ := uitest.find(&h, {role = .Label, contains = "Count"})
	testing.expect_value(t, label.text, "Count 1")
	testing.expect(t, r.present)
}

Width_App :: struct {
	shown: bool,
}

// Each box shows the width its own signal reports.
width_build :: proc(cx: ^ui.Context, s: ^Width_App) {
	if ui.v_flex(cx) {
		if ui.div(cx, {w = ui.px(80), h = ui.px(20)}) {
			r := ui.interact(cx, {.Hover}).rect
			ui.label(cx, fmt.tprintf("first %v", r.max.x - r.min.x))
		}
		if s.shown {
			if ui.div(cx, {w = ui.px(60), h = ui.px(20)}) {
				r := ui.interact(cx, {.Hover}).rect
				ui.label(cx, fmt.tprintf("second %v", r.max.x - r.min.x))
			}
		}
		if test_button(cx, "Show").clicked {s.shown = true}
	}
}

@(test)
a_build_that_reads_its_own_rect_shows_the_rect_it_was_laid_out_in :: proc(t: ^testing.T) {
	f: Instant // so the Show button's hover asks for no frames of its own
	instant_init(&f, {200, 100})
	defer uitest.destroy(&f.h)
	h := &f.h
	s: Width_App

	// The first pass reads a zero rect; layout moves the box, so the build runs
	// again, and the settle check that follows finds nothing to report.
	r := uitest.run(h, &s, width_build)
	first, _ := uitest.find(h, {role = .Label, contains = "first"})
	testing.expect_value(t, first.text, "first 80")
	testing.expect(t, !r.next.asap)

	// A box that appears in the second pass has had no layout yet when it is
	// built: the frame shows it with a zero rect and asks for the next one.
	show, _ := uitest.find(h, {role = .Button, name = "Show"})
	uitest.click(h, show)
	r = uitest.run(h, &s, width_build)
	second, _ := uitest.find(h, {role = .Label, contains = "second"})
	testing.expect_value(t, second.text, "second 0")
	testing.expect(t, r.next.asap, "a frame that ran out of passes asks for another")
	r = uitest.run(h, &s, width_build)
	second, _ = uitest.find(h, {role = .Label, contains = "second"})
	testing.expect_value(t, second.text, "second 60")
	testing.expect(t, !r.next.asap)
}
