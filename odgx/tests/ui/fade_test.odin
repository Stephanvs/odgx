package ui_test

import "core:testing"
import "odgx:draw"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Fade_App :: struct {
	shown: bool,
}

fade_build :: proc(cx: ^ui.Context, s: ^Fade_App) {
	if s.shown {test_button(cx, "Fade", style = filled_test_style(cx))}
}

// The first Rect instance is the button's fill.
fill_of :: proc(r: ui.Frame_Result) -> draw.Color {
	for inst in r.draw.instances {
		if inst.kind == .Rect {return inst.color}
	}
	return {}
}

@(test)
a_hover_fades_in_over_real_time_and_stops_asking_for_frames_when_it_ends :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}}) // 60 ms half-life, 60 frames a second
	defer uitest.destroy(&h)
	s := Fade_App{shown = true}
	r := uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2e, 0x34, 0x3e, 0xff}) // element_background
	testing.expect(t, !r.next.asap)
	button, _ := uitest.find(&h, {role = .Button, name = "Fade"})

	// The fade starts where it is in the frame the hover begins, and each
	// frame of 16.67 ms after it moves the look 1 - 2^(-16.67 / 60) = 17.5% of
	// the way.
	uitest.pointer_move(&h, center(button))
	r = uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2e, 0x34, 0x3e, 0xff})
	testing.expect(t, r.next.asap, "a fade that starts asks for the next frame")
	r = uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2f, 0x35, 0x3f, 0xff})
	testing.expect(t, r.next.asap, "a running fade asks for the next frame")

	// The two fills are 8 levels apart in every channel, so the last frame that
	// changes a pixel is the first with 8 * 0.825^n under half a level: n = 15.
	// That frame ends the fade, and no frame after it is asked for.
	frames := 1
	for r.next.asap && frames < 100 {
		r = uitest.run(&h, &s, fade_build)
		frames += 1
	}
	testing.expect_value(t, frames, 15)
	testing.expect(t, r.present, "the frame that ends the fade changes the screen")
	testing.expect_value(t, fill_of(r), draw.Color{0x36, 0x3c, 0x46, 0xff}) // element_hover
	idle := uitest.run(&h, &s, fade_build)
	testing.expect(t, !idle.next.asap && !idle.present, "a finished fade asks for nothing")
}

// A frame that comes a second after the last one finds the fade long over:
// a 60 ms half-life leaves 2^(-1000 / 60) of the way to go.
@(test)
a_fade_takes_all_the_time_since_the_last_frame_however_long :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s := Fade_App{shown = true}
	uitest.run(&h, &s, fade_build)
	button, _ := uitest.find(&h, {role = .Button, name = "Fade"})
	uitest.pointer_move(&h, center(button))
	r := uitest.run(&h, &s, fade_build)
	testing.expect(t, r.next.asap, "the fade has begun")

	uitest.advance(&h, 1000)
	r = uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x36, 0x3c, 0x46, 0xff}) // element_hover
	testing.expect(t, !r.next.asap, "a finished fade asks for no frame")
}

@(test)
a_key_press_hides_hover_looks_until_the_pointer_moves_somewhere_else :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {200, 100})
	defer uitest.destroy(&f.h)
	s := Fade_App{shown = true}
	uitest.run(&f.h, &s, fade_build)
	uitest.pointer_move(&f.h, {10, 10})
	r := uitest.run(&f.h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x36, 0x3c, 0x46, 0xff})

	uitest.send(&f.h, ui.Key_Event{key = .A, down = true})
	r = uitest.run(&f.h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2e, 0x34, 0x3e, 0xff})
	uitest.pointer_move(&f.h, {10, 10}) // a move to where the pointer already is
	r = uitest.run(&f.h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2e, 0x34, 0x3e, 0xff})
	uitest.pointer_move(&f.h, {11, 10})
	r = uitest.run(&f.h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x36, 0x3c, 0x46, 0xff})
}

@(test)
a_box_that_appears_under_the_pointer_starts_with_its_hover_look :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Fade_App
	uitest.run(&h, &s, fade_build)
	uitest.pointer_move(&h, {10, 10})
	uitest.run(&h, &s, fade_build)

	s.shown = true
	r := uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x36, 0x3c, 0x46, 0xff})
	testing.expect(t, !r.next.asap, "a new box never asks for frames")
}

// A black button whose hover look is black too and whose active look is red.
press_fade_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	test_button(cx, "Press", style = {bg = {0, 0, 0, 255}, hover = {bg = ui.Color{0, 0, 0, 255}}, active = {bg = ui.Color{255, 0, 0, 255}}})
}

// The press frame steps toward the target the active fade had before it, 0,
// and starts toward 1 from there. The release frame, 16.67 ms later, first
// steps 17.5% of the way toward that 1 and then starts back toward 0, so it
// paints a fifth of the red: 255 * 0.175 = 44.6.
@(test)
a_press_released_one_frame_later_paints_part_of_the_active_look :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	n: Nothing
	uitest.run(&h, &n, press_fade_build)
	button, _ := uitest.find(&h, {role = .Button, name = "Press"})
	uitest.pointer_move(&h, center(button))
	uitest.run(&h, &n, press_fade_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = center(button), button = .Left, time_ns = h.time_ns})
	r := uitest.run(&h, &n, press_fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0, 0, 0, 255})
	testing.expect(t, r.next.asap, "the fade toward the active look has begun")
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = center(button), button = .Left, time_ns = h.time_ns})
	r = uitest.run(&h, &n, press_fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{45, 0, 0, 255})
	testing.expect(t, r.next.asap, "the fade back has begun")
}

// A hover that turns on and off in successive frames: each frame steps toward
// the target of the frame before, so the look moves, first up 17.5%, then
// down 17.5% of what it holds, and so on.
@(test)
a_hover_that_turns_on_and_off_in_successive_frames_makes_progress :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s := Fade_App{shown = true}
	uitest.run(&h, &s, fade_build)
	button, _ := uitest.find(&h, {role = .Button, name = "Fade"})

	r: ui.Frame_Result
	for k in 0 ..< 8 {
		uitest.pointer_move(&h, center(button) if k % 2 == 0 else {190, 90})
		r = uitest.run(&h, &s, fade_build)
	}
	// After eight frames the hover fade stands at 0.43: 3.4 of the 8 levels
	// between element_background and element_hover.
	testing.expect_value(t, fill_of(r), draw.Color{0x31, 0x37, 0x41, 0xff})
	testing.expect(t, r.next.asap, "the fade still moves")
}

// The time since the last frame includes the idle period before the hover,
// so the frame where a fade starts moves it no step at all, and the frames
// after it step by the time between them.
@(test)
a_fade_that_starts_after_an_idle_period_starts_at_its_beginning :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s := Fade_App{shown = true}
	uitest.run(&h, &s, fade_build)
	button, _ := uitest.find(&h, {role = .Button, name = "Fade"})

	uitest.advance(&h, 300)
	uitest.pointer_move(&h, center(button))
	r := uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2e, 0x34, 0x3e, 0xff}) // element_background
	testing.expect(t, r.next.asap, "the fade has begun")
	r = uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2f, 0x35, 0x3f, 0xff}) // 17.5% of the way
}
