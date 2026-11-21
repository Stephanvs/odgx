package ui_test

import "core:testing"
import "odgx:draw"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Title_App :: struct {
	runs: int,
}

// In a 400 px window: the caption buttons are 46 px each from x = 262, and the
// 60 px button sits 8 px before them, centered in the 34 px bar.
title_build :: proc(cx: ^ui.Context, s: ^Title_App) {
	if ui.title_bar(cx) {
		ui.label(cx, "App")
		ui.spacer(cx)
		if test_button(cx, "Run", style = {w = ui.px(60)}).clicked {s.runs += 1}
	}
}

@(test)
the_title_bar_publishes_its_hit_regions_topmost_first :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, os = .Windows})
	defer uitest.destroy(&h)
	s: Title_App
	r := uitest.run(&h, &s, title_build)
	want := [?]ui.Hit_Region {
		{{{354, 0}, {400, 34}}, .Close},
		{{{308, 0}, {354, 34}}, .Maximize},
		{{{262, 0}, {308, 34}}, .Minimize},
		{{{194, 6}, {254, 28}}, .Client},
		{{{0, 0}, {400, 34}}, .Caption},
	}
	testing.expect_value(t, r.out.region_count, len(want))
	for w, i in want {
		testing.expectf(t, r.out.regions[i] == w, "region %d is %v, want %v", i, r.out.regions[i], w)
	}
	names: [3]string
	for n, i in uitest.find_all(&h, {role = .Button, within = .Title_Bar})[1:] {names[i] = n.name}
	testing.expect_value(t, names, [3]string{"Minimize", "Maximize", "Close"})
}

@(test)
a_window_without_a_title_bar_publishes_no_regions :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Title_App
	r := uitest.run(&h, &s, proc(cx: ^ui.Context, s: ^Title_App) {test_button(cx, "Run")})
	testing.expect_value(t, r.out.region_count, 0)
}

// Windows performs a click on a caption button itself, so the frame emits
// nothing for it; on Linux the click becomes the window action.
@(test)
a_caption_button_click_is_a_window_action_on_linux_and_none_on_windows :: proc(t: ^testing.T) {
	for os in ([2]ui.OS{.Windows, .Linux}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}, os = os})
		defer uitest.destroy(&h)
		s: Title_App
		uitest.run(&h, &s, title_build)
		maximize, _ := uitest.find(&h, {role = .Button, name = "Maximize"})
		uitest.click(&h, maximize)
		r := uitest.run(&h, &s, title_build) // the release's frame
		if os == .Windows {
			testing.expectf(t, len(r.actions) == 0, "Windows: %v", r.actions)
		} else if testing.expectf(t, len(r.actions) == 1, "Linux: %v", r.actions) {
			_, toggles := r.actions[0].(ui.Toggle_Maximize)
			testing.expect(t, toggles)
		}
	}
}

// The zone the OS gets for a physical pixel column, found the way the
// platform finds it: the first region that holds the pixel in logical px.
zone_at_column :: proc(out: ^ui.Window_Out, x: f32, scale: f32) -> ui.Hit_Zone {
	p := draw.to_logical({x, 10}, scale)
	for region in out.regions[:out.region_count] {
		if draw.rect_contains(region.rect, p) {return region.zone}
	}
	return .Client
}

// At 125% in a 399 px window, Close starts at x = 353, which paint snaps to
// physical column round(441.25) = 441, and Maximize at 307, column 384. A
// column answers with the zone of the button painted in it.
@(test)
a_caption_button_answers_for_every_pixel_it_paints_at_a_fractional_scale :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {399, 300}, scale = 1.25, os = .Windows})
	defer uitest.destroy(&h)
	s: Title_App
	r := uitest.run(&h, &s, title_build)
	testing.expect_value(t, zone_at_column(r.out, 440, 1.25), ui.Hit_Zone.Maximize)
	testing.expect_value(t, zone_at_column(r.out, 441, 1.25), ui.Hit_Zone.Close)
	testing.expect_value(t, zone_at_column(r.out, 383, 1.25), ui.Hit_Zone.Minimize)
	testing.expect_value(t, zone_at_column(r.out, 384, 1.25), ui.Hit_Zone.Maximize)
}
