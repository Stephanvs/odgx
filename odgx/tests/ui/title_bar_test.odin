package ui_test

import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Title_App :: struct {
	runs: int,
	leading: f32,
}

// In a 400 px window: the caption buttons are 46 px each from x = 262, and the
// 60 px button sits 8 px before them, centered in the 34 px bar.
title_build :: proc(cx: ^ui.Context, s: ^Title_App) {
	if ui.title_bar(cx, {w = ui.grow(), h = ui.px(34), align = .Center, gap = 8, pad = {0, 0, 0, s.leading}}) {
		ui.label(cx, "App")
		ui.spacer(cx)
		run: ui.Signal
		if ui.button(cx, "Run", &run, style = {w = ui.px(60), h = ui.px(22)}) {ui.label(cx, "Run")}
		if run.clicked {s.runs += 1}
		if ui.div(cx, {h = ui.grow()}) {
			names := [ui.Caption_Control]string{.Minimize = "Minimize", .Maximize = "Maximize", .Close = "Close"}
			for control in ui.Caption_Control {
				signal: ui.Signal
				if ui.caption_region(cx, control, names[control], &signal, {w = ui.px(46), h = ui.grow()}) {
					ui.label(cx, names[control])
				}
			}
		}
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
	r := uitest.run(&h, &s, proc(cx: ^ui.Context, s: ^Title_App) {ui.label(cx, "App")})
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
		controls := [?]struct{name: string, action: ui.Window_Action}{
			{"Minimize", ui.Minimize_Window{}}, {"Maximize", ui.Toggle_Maximize{}}, {"Close", ui.Close_Window{}},
		}
		for control in controls {
			button, found := uitest.find(&h, {role = .Button, name = control.name})
			if !testing.expect(t, found) {return}
			uitest.click(&h, button)
			r := uitest.run(&h, &s, title_build)
			if os == .Windows {
				testing.expect_value(t, len(r.actions), 0)
			} else if testing.expect_value(t, len(r.actions), 1) {
				testing.expect_value(t, r.actions[0], control.action)
			}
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

@(test)
a_mac_title_bar_uses_app_padding_and_native_controls :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {400, 300}, os = .Mac})
	defer uitest.destroy(&h)
	s: Title_App
	r := uitest.run(&h, &s, title_build)
	title, found := uitest.find(&h, {role = .Label, name = "App"})
	testing.expect(t, found)
	testing.expect_value(t, title.rect.min.x, 0)
	testing.expect_value(t, len(uitest.find_all(&h, {role = .Button})), 1)
	testing.expect_value(t, r.out.region_count, 2) // Run and the drag region
	s.leading = 96
	uitest.run(&h, &s, title_build)
	title, _ = uitest.find(&h, {role = .Label, name = "App"})
	testing.expect_value(t, title.rect.min.x, 96)
}

@(test)
caption_and_tab_controls_paint_only_the_application_content :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		signal: ui.Signal
		swatch := ui.Style{w = ui.px(5), h = ui.px(4), bg = {190, 20, 90, 255}}
		if ui.title_bar(cx) {
			if ui.caption_region(cx, .Close, "Exit", &signal) {ui.div(cx, swatch)}
		}
		if ui.tab_bar(cx) {
			if ui.tab(cx, "Document", true, &signal) {
				if ui.div(cx, swatch) {}
				if ui.tab_close(cx, "Discard", &signal) {ui.div(cx, swatch)}
			}
		}
	}
	h: uitest.Harness
	uitest.init(&h, {size = {20, 16}, os = .Windows})
	defer uitest.destroy(&h)
	state: Nothing
	r := uitest.run(&h, &state, build)
	img, err := gpu.reference_render(r.draw, nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	background := canvas_pixel(img, 19, 15)
	for y in 0 ..< 16 {
		for x in 0 ..< 20 {
			want := background
			if y < 4 && x < 5 || 4 <= y && y < 8 && x < 10 {want = {190, 20, 90, 255}}
			if got := canvas_pixel(img, x, y); got != want {
				testing.expectf(t, false, "pixel (%d, %d) is %v, want %v", x, y, got, want)
				return
			}
		}
	}
}
