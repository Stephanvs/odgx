package ui_test

import "core:math"
import "core:testing"
import "odgx:draw"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

// Every harness here moves its clock 10 ms per frame, starting at 0, so the
// frames of a test run at 0, 10, 20 ms and so on unless it moves the clock
// itself. A click is two frames: the press in the first and the release, with
// the click, in the second.

Motion_App :: struct {
	tween:  ui.Tween,
	target: f32,
	motion: ui.Motion,
	value:  f32,
	phase:  f32,
	steps:  int,
	cycles: bool,
}

// A bar as wide as the tween's value, and a cycle of one second.
motion_build :: proc(cx: ^ui.Context, s: ^Motion_App) {
	s.value = ui.tween(cx, &s.tween, s.target, s.motion)
	if ui.div(cx, {w = ui.px(max(s.value, 0)), h = ui.px(10)}) {}
	if s.cycles {s.phase = ui.cycle(cx, 1000, s.steps)}
}

// Runs the frames at 0 and at 10 ms. The second one starts a move from 0
// toward 200 that takes 100 ms, so it is half over at 60 ms and over at 110.
// The next frame runs at 20 ms.
start_move :: proc(h: ^uitest.Harness, s: ^Motion_App, easing: ui.Easing) -> ui.Frame_Result {
	uitest.run(h, s, motion_build)
	s.target, s.motion = 200, {duration_ms = 100, easing = easing}
	return uitest.run(h, s, motion_build)
}

// A harness whose hover and press looks do not fade, so that a click asks for
// no frame of its own.
motion_instant_init :: proc(f: ^Instant) {
	f.theme = example_style.one_dark()
	f.theme.metrics.hover_fade_ms = 0
	fixtures.init(&f.h, {size = {400, 300}, theme = &f.theme, frame_ms = 10})
}

@(test)
a_tween_follows_its_curve_and_asks_for_frames_only_while_it_moves :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s: Motion_App
	r := uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 0)
	testing.expect(t, !r.next.asap, "a tween at rest asks for no frame")

	// The move starts in the frame at 10 ms, where the value is still 0.
	s.target, s.motion = 200, {duration_ms = 100, easing = .Linear}
	r = uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 0)
	testing.expect(t, r.next.asap, "a move that starts asks for the next frame")

	// At 60 ms half of the 100 ms have passed.
	uitest.advance(&h, 40)
	r = uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 100)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 100, 10}})
	testing.expect(t, r.next.asap, "a move in progress asks for the next frame")

	// At 120 ms the move has been over for 10 ms.
	uitest.advance(&h, 50)
	r = uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 200)
	testing.expect(t, !r.next.asap, "the frame that shows the target asks for no other")

	r = uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 200)
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

// The first move is at 100 at 60 ms and at 120 at 70 ms. A target of 0 in the
// frame at 70 ms starts from that 120, and is half of the way back 50 ms later.
@(test)
a_new_target_mid_flight_starts_where_the_value_is :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s: Motion_App
	start_move(&h, &s, .Linear)
	uitest.advance(&h, 40)
	uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 100)

	s.target = 0
	r := uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 120)
	testing.expect(t, r.next.asap, "the move back has begun")

	uitest.advance(&h, 40)
	uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 60)
}

// From 0 toward 200 over 100 ms, begun at 10 ms. At 60 ms half of the time has
// passed: Out is at 1 - 0.5^3 = 0.875 of the way, In at 0.5^3 = 0.125, and
// In_Out at its middle. At 35 ms a quarter has passed, and In_Out is at
// 4 * 0.25^3 = 0.0625 of the way.
@(test)
the_easings_are_exact_at_known_points :: proc(t: ^testing.T) {
	Case :: struct {
		easing:  ui.Easing,
		advance: i64, // ms from the frame at 20 ms
		want:    f32,
	}
	for c in ([?]Case{{.Out, 40, 175}, {.In, 40, 25}, {.In_Out, 40, 100}, {.In_Out, 15, 12.5}}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
		defer uitest.destroy(&h)
		s: Motion_App
		start_move(&h, &s, c.easing)
		uitest.advance(&h, c.advance)
		uitest.run(&h, &s, motion_build)
		testing.expectf(t, s.value == c.want, "%v, %d ms after the frame at 20 ms: %v, want %v", c.easing, c.advance, s.value, c.want)
	}
}

// A Tween written with its value rests there: a panel that starts open is
// shown open, and its first frame asks for no other.
@(test)
a_tween_at_rest_does_not_animate_in_its_first_frame :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s := Motion_App{tween = {value = 240}, target = 240, motion = {duration_ms = 100}}
	r := uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 240)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 240, 10}})
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

Retarget_App :: struct {
	tween:  ui.Tween,
	target: f32,
	motion: ui.Motion,
	value:  f32,
}

// The tween is read before the button whose click changes its target. So the
// pass that takes the click still asks for the old target, and the pass after
// it asks for the new one. The button is under the bar, so it stays where it
// is whatever the bar's width.
retarget_build :: proc(cx: ^ui.Context, s: ^Retarget_App) {
	s.value = ui.tween(cx, &s.tween, s.target, s.motion)
	if ui.div(cx, {w = ui.px(s.value), h = ui.px(10)}) {}
	if test_button(cx, "Move").clicked {s.target = 200}
}

// The click arrives in the frame at 20 ms. Its first pass reads the tween at
// rest, the click sets the target, and its second pass starts the move. The
// harness then builds that frame a third time, and ends the test if the third
// pass differs from the second: starting the move twice must change nothing.
// The frame shows the value the tween had, and 50 ms later the move is half
// over, so it began at 20 ms.
@(test)
a_retarget_in_one_pass_is_repeatable :: proc(t: ^testing.T) {
	f: Instant
	motion_instant_init(&f)
	defer uitest.destroy(&f.h)
	s := Retarget_App{motion = {duration_ms = 100, easing = .Linear}}
	uitest.run(&f.h, &s, retarget_build)
	move, _ := uitest.find(&f.h, {role = .Button, name = "Move"})

	uitest.click(&f.h, move)
	r := uitest.run(&f.h, &s, retarget_build)
	testing.expect_value(t, s.target, 200)
	testing.expect_value(t, s.value, 0)
	testing.expect(t, r.next.asap, "the move has begun")

	uitest.advance(&f.h, 40)
	uitest.run(&f.h, &s, retarget_build)
	testing.expect_value(t, s.value, 100)
}

// Without reduced motion the tween would start at 0 and ask for the next
// frame, the cycle would be a quarter through its second at 250 ms, and the
// stepped one would ask for a frame at 500 ms.
@(test)
reduced_motion_jumps_and_asks_for_nothing :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10, settings = {reduce_motion = true}})
	defer uitest.destroy(&h)
	s := Motion_App{target = 200, motion = {duration_ms = 100}, cycles = true, phase = 1}
	uitest.advance(&h, 250)
	r := uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 200)
	expect_boxes(t, rects_of(&h, .Group), {{0, 0, 200, 10}})
	testing.expect_value(t, s.phase, 0)
	testing.expect_value(t, r.next, ui.Next_Frame{})

	s.steps, s.phase = 4, 1
	r = uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.phase, 0)
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

// A cycle of one second. Cut into four steps, it changes at 250, 500, and
// 750 ms, and asks for a frame at the next of those and for none before it.
@(test)
a_cycle_reads_the_clock_and_a_stepped_one_asks_for_its_next_step :: proc(t: ^testing.T) {
	{
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
		defer uitest.destroy(&h)
		s := Motion_App{cycles = true}
		uitest.advance(&h, 250)
		r := uitest.run(&h, &s, motion_build)
		testing.expect_value(t, s.phase, 0.25)
		testing.expect_value(t, r.next, ui.Next_Frame{asap = true})
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s := Motion_App{cycles = true, steps = 4}
	uitest.advance(&h, 260)
	r := uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.phase, 0.25)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 500_000_000})

	// The frame it asked for, at 500 ms.
	uitest.advance(&h, 230)
	r = uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.phase, 0.5)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 750_000_000})
}

@(test)
ease_is_exact_at_both_ends :: proc(t: ^testing.T) {
	for e in ui.Easing {
		testing.expectf(t, ui.ease(e, 0) == 0, "%v at 0 is %v", e, ui.ease(e, 0))
		testing.expectf(t, ui.ease(e, 1) == 1, "%v at 1 is %v", e, ui.ease(e, 1))
		testing.expectf(t, ui.ease(e, -1) == 0, "%v at -1 is %v", e, ui.ease(e, -1))
		testing.expectf(t, ui.ease(e, 2) == 1, "%v at 2 is %v", e, ui.ease(e, 2))
	}
	testing.expect_value(t, ui.ease(.Out, 0.5), 0.875)
	testing.expect_value(t, ui.ease(.In_Out, 0.25), 0.0625)
	testing.expect_value(t, ui.ease(.In_Out, 0.5), 0.5)
	testing.expect_value(t, ui.ease(.In_Out, 0.75), 0.9375)
	testing.expect_value(t, ui.ease(.In, 0.5), 0.125)
	testing.expect_value(t, ui.ease(.Linear, 0.25), 0.25)
}

// tween_value reads a tween at any time and moves nothing. The move of
// start_move begins at 10 ms and ends at 110 ms. Read at 60 ms it is half
// over, and In_Out at 35 ms is at 0.0625 of the way.
@(test)
tween_value_is_pure :: proc(t: ^testing.T) {
	Case :: struct {
		easing:  ui.Easing,
		time_ns: i64,
		want:    f32,
	}
	cases := [?]Case{{.Linear, 60_000_000, 100}, {.Out, 60_000_000, 175}, {.In, 60_000_000, 25}, {.In_Out, 60_000_000, 100}, {.In_Out, 35_000_000, 12.5}}
	for c in cases {
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
		defer uitest.destroy(&h)
		s: Motion_App
		start_move(&h, &s, c.easing)
		got := ui.tween_value(s.tween, c.time_ns)
		testing.expectf(t, got == c.want, "%v at %d ns: %v, want %v", c.easing, c.time_ns, got, c.want)
	}

	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s: Motion_App
	start_move(&h, &s, .Linear)
	testing.expect_value(t, ui.tween_value(s.tween, 0), 0) // before the move began
	testing.expect_value(t, ui.tween_value(s.tween, 110_000_000), 200) // at its end
	testing.expect_value(t, ui.tween_value(s.tween, 500_000_000), 200)
	testing.expect(t, ui.tween_moving(s.tween))
	testing.expect(t, !ui.tween_moving(ui.Tween{value = 5}))
	testing.expect_value(t, ui.tween_value(ui.Tween{value = 5}, 60_000_000), 5)

	// A target of 0 in the frame at 70 ms starts from the 120 the move is at.
	uitest.advance(&h, 50)
	s.target = 0
	uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 120)
	testing.expect_value(t, ui.tween_value(s.tween, 70_000_000), 120)
	testing.expect_value(t, ui.tween_value(s.tween, 120_000_000), 60)

	// Reading moved nothing: the frame at 120 ms finds the move where the
	// reads said it would be. The frame at 170 ms ends it.
	uitest.advance(&h, 40)
	uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 60)
	testing.expect(t, ui.tween_moving(s.tween))
	uitest.advance(&h, 40)
	uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 0)
	testing.expect(t, !ui.tween_moving(s.tween))
}

// The move from 0 toward 200 is at 100 in the frame at 60 ms. A target of 100
// in that frame is where the tween already is, so there is nothing to move:
// it rests, and the frame asks for no other.
@(test)
a_new_target_equal_to_the_value_rests_at_once :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s: Motion_App
	start_move(&h, &s, .Linear)

	uitest.advance(&h, 40)
	s.target = 100
	r := uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 100)
	testing.expect_value(t, r.next, ui.Next_Frame{})
	testing.expect(t, !ui.tween_moving(s.tween))

	r = uitest.run(&h, &s, motion_build)
	testing.expect_value(t, s.value, 100)
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

Shown_App :: struct {
	tween:   ui.Tween,
	shown:   bool,
	stepped: bool, // the bar follows a cycle of four steps a second, and not the tween
}

// A track that keeps its room, and inside it a bar that is built, and
// animated, only while `shown` is set. The bar comes before the button that
// hides it, so the pass that takes the click has already animated it.
shown_build :: proc(cx: ^ui.Context, s: ^Shown_App) {
	if ui.div(cx, {w = ui.px(300), h = ui.px(10)}) {
		if s.shown {
			width: f32
			if s.stepped {
				width = 200 * ui.cycle(cx, 1000, 4)
			} else {
				width = ui.tween(cx, &s.tween, 200, {duration_ms = 1000, easing = .Linear})
			}
			if ui.div(cx, {w = ui.px(width), h = ui.grow()}) {}
		}
	}
	if test_button(cx, "Hide").clicked {s.shown = false}
}

// The bar's move takes a second. In the frame of the click the first pass
// still calls `tween`, which is moving, and the click hides the bar. The
// frame is built again without the bar, and that pass is the one shown: it
// animates nothing, so the frame asks for no other.
@(test)
a_tween_called_only_in_an_earlier_pass_asks_for_no_frame :: proc(t: ^testing.T) {
	f: Instant
	motion_instant_init(&f)
	defer uitest.destroy(&f.h)
	s := Shown_App{shown = true}
	r := uitest.run(&f.h, &s, shown_build)
	testing.expect(t, r.next.asap, "the bar moves")
	hide, _ := uitest.find(&f.h, {role = .Button, name = "Hide"})

	uitest.click(&f.h, hide)
	r = uitest.run(&f.h, &s, shown_build)
	testing.expect(t, !s.shown)
	expect_boxes(t, rects_of(&f.h, .Group), {{0, 0, 300, 10}}) // the track, and no bar
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

// The same for a cycle of four steps a second, which asks for a frame at
// 250 ms while it is called.
@(test)
a_stepped_cycle_called_only_in_an_earlier_pass_leaves_no_deadline :: proc(t: ^testing.T) {
	f: Instant
	motion_instant_init(&f)
	defer uitest.destroy(&f.h)
	s := Shown_App{shown = true, stepped = true}
	r := uitest.run(&f.h, &s, shown_build)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 250_000_000})
	hide, _ := uitest.find(&f.h, {role = .Button, name = "Hide"})

	uitest.click(&f.h, hide)
	r = uitest.run(&f.h, &s, shown_build)
	testing.expect(t, !s.shown)
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

// A ruling of the design (arena S, synthesis.md): a tween with no duration
// shows a new target in the frame of the click that sets it. The pass that
// takes the click returns the old value, 100. The click sets the target, the
// frame is built again without input, and that pass returns 200 and is the
// one shown. That is the frame contract at work, and no fault of the tween:
// its value depends on its state and the clock alone, and input changed the
// state. So the run reports no finding, the bar is 200 wide, and nothing is
// left to animate. Holding the old value for the rest of the frame would show
// the target a frame late.
@(test)
a_tween_with_no_duration_shows_a_new_target_in_the_frame_of_the_click_that_sets_it :: proc(t: ^testing.T) {
	f: Instant
	motion_instant_init(&f)
	defer uitest.destroy(&f.h)
	s := Retarget_App{tween = {value = 100}, target = 100}
	r := uitest.run(&f.h, &s, retarget_build)
	testing.expect_value(t, s.value, 100)
	expect_boxes(t, rects_of(&f.h, .Group), {{0, 0, 100, 10}})
	testing.expect_value(t, r.next, ui.Next_Frame{})
	move, _ := uitest.find(&f.h, {role = .Button, name = "Move"})

	uitest.click(&f.h, move)
	r = uitest.run(&f.h, &s, retarget_build)
	testing.expect_value(t, s.value, 200)
	expect_boxes(t, rects_of(&f.h, .Group), {{0, 0, 200, 10}})
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

// Reduced motion stops what moves. A hover look changes a color, so it fades
// as it does without the setting: with a half-life of 60 ms, the frame after
// the one in which the hover begins shows the fill 17.5% of the way from
// element_background to element_hover, and asks for the next one.
@(test)
reduced_motion_leaves_the_fade_of_a_hover_look_running :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}, settings = {reduce_motion = true}})
	defer uitest.destroy(&h)
	s := Fade_App{shown = true}
	uitest.run(&h, &s, fade_build)
	button, _ := uitest.find(&h, {role = .Button, name = "Fade"})

	uitest.pointer_move(&h, center(button))
	r := uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2e, 0x34, 0x3e, 0xff}) // element_background
	testing.expect(t, r.next.asap, "the fade has begun")
	r = uitest.run(&h, &s, fade_build)
	testing.expect_value(t, fill_of(r), draw.Color{0x2f, 0x35, 0x3f, 0xff}) // between the two; element_hover is 36 3c 46
	testing.expect(t, r.next.asap, "the fade is still running")
}

Period_App :: struct {
	period: f32, // ms
	steps:  int,
	phase:  f32,
}

period_build :: proc(cx: ^ui.Context, s: ^Period_App) {
	s.phase = ui.cycle(cx, s.period, s.steps)
}

// A second in 22 steps: a step lasts 45,454,545 ns, so the clock at 600 ms is
// in step 13, which begins at 590,909,085 ns and ends at 636,363,630. The
// phase names its step: the f32 nearest to 13 / 22 times 22 is a little under
// 13, and would name step 12.
@(test)
the_phase_of_a_stepped_cycle_times_its_steps_is_the_step :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s := Period_App{period = 1000, steps = 22}
	uitest.advance(&h, 600)
	r := uitest.run(&h, &s, period_build)
	testing.expect_value(t, int(s.phase * 22), 13)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 636_363_630})
}

// A period of 5,000,000,000 ms, read one ms before its end: that share of the
// period is 0.9999999998, which a f32 rounds to 1. A phase is below 1, so that
// a caller can index with it: this one is the largest f32 under 1.
@(test)
a_phase_stays_below_one :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s := Period_App{period = 5_000_000_000}
	uitest.advance(&h, 4_999_999_999)
	uitest.run(&h, &s, period_build)
	testing.expect_value(t, s.phase, 0.99999994)
	testing.expect(t, s.phase < 1)
}

// What a debug build stops with when a cycle has no period to repeat in.
CYCLE_PERIOD_MESSAGE :: "ui.cycle: the period must be a finite number above zero"

// A period of zero or less, or one that is not a finite number, is a
// programmer error: a debug build stops at the call. A release build returns 0
// and asks for no frame, where a cycle of one second would be a quarter
// through at 250 ms and ask for the next frame.
@(test)
a_cycle_with_a_period_of_zero_or_less_is_a_programmer_error :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	uitest.advance(&h, 250)
	for period in ([?]f32{0, -1000, math.inf_f32(1), math.nan_f32()}) {
		s := Period_App{period = period, phase = 1}
		when ODIN_DEBUG {testing.expect_assert(t, CYCLE_PERIOD_MESSAGE)}
		r := uitest.run(&h, &s, period_build)
		testing.expectf(t, !ODIN_DEBUG, "a debug build goes on past a period of %v", period)
		testing.expectf(t, s.phase == 0, "a period of %v gives the phase %v", period, s.phase)
		testing.expectf(t, r.next == {}, "a period of %v asks for %v", period, r.next)
	}
}

// What a debug build stops with when a tween is given a target or a duration
// that is not a finite number.
TWEEN_NUMBER_MESSAGE :: "ui.tween: the target and the duration must be finite numbers"

// A target that is not a number is a programmer error: a debug build stops at
// the call. A release build leaves the tween as it is. Here it is in a move
// from 0 toward 200 that is half over at 60 ms: the call returns that 100 and
// asks for no frame, and with its target back, the move is over at 110 ms as
// if nothing had happened.
@(test)
a_tween_toward_a_target_that_is_not_a_number_is_a_programmer_error :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s: Motion_App
	start_move(&h, &s, .Linear)

	uitest.advance(&h, 40)
	s.target = math.nan_f32()
	when ODIN_DEBUG {testing.expect_assert(t, TWEEN_NUMBER_MESSAGE)}
	r := uitest.run(&h, &s, motion_build)
	testing.expect(t, !ODIN_DEBUG, "a debug build goes on past a target that is not a number")
	testing.expect_value(t, s.value, 100)
	testing.expect_value(t, r.next, ui.Next_Frame{})

	s.target = math.inf_f32(1)
	r = uitest.run(&h, &s, motion_build) // at 70 ms
	testing.expect_value(t, s.value, 120)
	testing.expect_value(t, r.next, ui.Next_Frame{})

	uitest.advance(&h, 30)
	s.target = 200
	r = uitest.run(&h, &s, motion_build) // at 110 ms
	testing.expect_value(t, s.value, 200)
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

// The same for a duration: the tween rests at 0 and stays there.
@(test)
a_tween_with_a_duration_that_is_not_a_number_is_a_programmer_error :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, frame_ms = 10})
	defer uitest.destroy(&h)
	s := Motion_App{target = 200}
	for duration in ([?]f32{math.nan_f32(), math.inf_f32(1)}) {
		s.motion = {duration_ms = duration}
		when ODIN_DEBUG {testing.expect_assert(t, TWEEN_NUMBER_MESSAGE)}
		r := uitest.run(&h, &s, motion_build)
		testing.expectf(t, !ODIN_DEBUG, "a debug build goes on past a duration of %v", duration)
		testing.expectf(t, s.value == 0, "a duration of %v moves the tween to %v", duration, s.value)
		testing.expectf(t, r.next == {}, "a duration of %v asks for %v", duration, r.next)
	}
}
