package ui

import "core:math"

// Animation: a value that moves toward a target over a duration (Tween), and
// the phase of something that repeats (cycle).
//
// A value that animates is application state, like a List_State: a Tween in
// the application's own struct, lent to `tween` for one call. The core keeps
// nothing of it, so nothing is lost when the box that shows it is not built.
// A panel that slides shut, is left out of the build, and opens again later
// still animates. The State_Table holds only the core's own fades.
//
// Every value here is a function of application state and the frame clock
// (now_ns), which is the same in every build pass of a frame. So a pass that
// changes no state returns what the pass before it returned, the settle check
// finds the same window, and a test that moves the harness clock moves the
// animation exactly.
//
// Frames. A call asks for another frame only while what it returns still
// changes, and only when it is made in the pass that is shown. Each pass
// starts with nothing asked for (Frame.in_motion, Frame.next_step), and the
// last pass built is the one shown. So a call that an earlier pass made and
// the last one did not asks for nothing. A tween at rest, and a tween or a
// cycle that is not called, cost no frame: a window that shows them is idle.

// The shape of a move: how far along it is, from 0 to 1, for the share of its
// duration that has passed, from 0 to 1. Each curve is a cubic. The zero value
// is Out, the usual choice for what moves because a person asked.
Easing :: enum u8 {
	Out, // starts fast and slows into the target: 1 - (1 - p)^3
	In_Out, // starts slow, is fastest at half time, and slows into the target: 4p^3 up to the half, then 1 - (2 - 2p)^3 / 2
	In, // starts slow and ends fast: p^3. For what moves out of view
	Linear, // one speed throughout: p
}

// How a Tween moves to a new target: for how long, and along which curve. A
// duration of zero or less moves at once, so the zero Motion does not animate.
Motion :: struct {
	duration_ms: f32,
	easing:      Easing,
}

// A move in progress. `tween` writes it. Its value at a time is
//   from + (to - from) * ease(motion.easing, (time - start_ns) / duration)
// until the duration has passed, and `to` from then on.
Tween_Run :: struct {
	from, to: f32,
	start_ns: i64, // what the frame clock (now_ns) read when the move began
	motion:   Motion, // what the move began with. It keeps it until the target changes again
}

// A value that moves toward a target. It belongs to the application: keep one
// per animated value in your own state, and pass it to `tween` where the
// value is used.
//
// A tween rests or moves, and `run` says which:
//   run == nil  it rests at `value`
//   run != nil  it moves as `run` says and comes to rest at run.to. `value`
//               holds that target too, and is not read while the tween moves
//
// The zero Tween rests at 0. Tween{value = 240} rests at 240, so a panel that
// starts open does not animate in its first frame. To put a tween somewhere
// at once, whatever it is doing, assign a new one: t = ui.Tween{value = 0}.
Tween :: struct {
	value: f32,
	run:   Maybe(Tween_Run),
}

// What a debug build stops with at a call to `tween` whose target or duration
// is not a finite number.
@(private = "file")
TWEEN_NOT_FINITE :: "ui.tween: the target and the duration must be finite numbers"

// What a debug build stops with at a call to `cycle` whose period is not a
// finite number above zero.
@(private = "file")
CYCLE_NOT_POSITIVE :: "ui.cycle: the period must be a finite number above zero"

// The longest period `cycle` tells apart, in nanoseconds: 104 days. A f64
// holds every whole number up to it, so the phase is computed exactly.
@(private = "file")
MAX_PERIOD_NS :: 1 << 53

// The most steps `cycle` cuts a period into: every whole number up to it is a
// f32, so a phase can name its step.
@(private = "file")
MAX_STEPS :: 1 << 24

// Moves `t` toward `target` and returns its value at the frame clock (now_ns).
// Call it in every frame, and in every pass, that uses the value.
//
//   - The target `t` already has: a tween at rest returns its value, and
//     nothing is written. A moving one returns where it is at the frame clock,
//     and comes to rest in the first call at or after the end of its move.
//   - A new target: the move starts at the frame clock, from the value `t`
//     has at that moment, so the value never jumps. Its speed can change
//     there: a curve over a duration carries no velocity over. The move takes
//     `motion` and keeps it until the target changes again, so another
//     `motion` in a later call does not disturb a move in progress.
//   - A new target equal to the value `t` has at that moment: `t` rests there
//     at once.
//   - A new target with a `motion` of zero duration or less: `t` rests at the
//     target at once, and the call returns the target.
//
// The value returned depends on `t` and the frame clock alone. A pass that
// changes nothing in `t` returns what the pass before it returned, and a pass
// that repeats one of the writes above writes the same again. When input
// changes the target between two passes of a frame, the later pass returns
// the value for the new target, and that pass is the one shown.
//
// While `t` moves, the call asks for the next frame, by the rule at the top
// of this file: the pass that is shown decides. At rest it asks for nothing.
//
// With OS_Settings.reduce_motion, `t` rests at `target` at once, whatever it
// was doing, and no frame is asked for.
//
// A target or a duration that is not a finite number is a programmer error. A
// debug build stops at the call. A release build leaves `t` as it is, returns
// its value at the frame clock, and asks for no frame.
tween :: proc(cx: ^Context, t: ^Tween, target: f32, motion: Motion, loc := #caller_location) -> f32 {
	now := now_ns(cx)
	if !finite(target) || !finite(motion.duration_ms) {
		when ODIN_DEBUG {
			panic(TWEEN_NOT_FINITE, loc)
		}
		return tween_value(t^, now)
	}
	if cx.desc.settings.reduce_motion {
		t^ = {value = target}
		return target
	}
	run, running := t.run.?
	value, over := t.value, true
	if running {value, over = run_value(run, now)}
	if target != (run.to if running else t.value) {
		if target == value || motion.duration_ms <= 0 {
			t^ = {value = target}
			return target
		}
		t^ = {value = target, run = Tween_Run{from = value, to = target, start_ns = now, motion = motion}}
		cx.curr.in_motion = true
		return value
	}
	if over {
		if running {t^ = {value = run.to}}
		return t.value
	}
	cx.curr.in_motion = true
	return value
}

// The value `t` has when the frame clock reads `time_ns`. Pure: it moves
// nothing and asks for no frame. For a value that is read in more than one
// place, or at a time other than now. Before a move began it is where the
// move starts from, and after its end it is where the move ends.
tween_value :: proc(t: Tween, time_ns: i64) -> f32 {
	run, running := t.run.?
	if !running {return t.value}
	value, _ := run_value(run, time_ns)
	return value
}

// Whether `t` is in a move whose end `tween` has not seen yet. Pure. It turns
// true in the call to `tween` that starts a move, and false in the first call
// at or after the move's end. It changes nowhere else, so a build reads it
// after its call to `tween`, where every pass of a frame reads the same.
tween_moving :: proc(t: Tween) -> bool {
	return t.run != nil
}

// How far along a move with `easing` is, from 0 to 1, when the share `p` of
// its duration has passed. Pure. A `p` below 0 counts as 0 and one above 1 as
// 1. Exact at both ends: ease(e, 0) is 0 and ease(e, 1) is 1 for every easing.
//
// For a curve of its own, an application moves a tween from 0 to 1 with
// Linear and maps the result itself.
ease :: proc(easing: Easing, p: f32) -> f32 {
	return f32(curve(easing, f64(p)))
}

// The phase, in [0, 1), of something that repeats every `period_ms`: a
// spinner, a bar that sweeps, a pulse. It is read from the frame clock and
// stored nowhere. So every cycle of one period is in step with every other,
// in every window, and a cycle that is no longer called leaves nothing behind.
//
//   steps <= 0  The phase changes with every frame, and the call asks for the
//               next one.
//   steps > 0   The period is cut into that many equal steps, and the phase
//               is where the step the clock is in begins: k / steps for step
//               k, counted from 0. The call asks for a frame when the next
//               step begins and for none before it, so a spinner of 12 steps
//               a second runs 12 frames a second at any refresh rate.
//               int(phase * f32(steps)) is k: where a f32 cannot hold
//               k / steps, the phase is the next f32 above it. A step is
//               never shorter than a nanosecond, and a period has at most
//               16,777,216 of them.
//
// As for `tween`, the pass that is shown decides which frame is asked for.
//
// With OS_Settings.reduce_motion the phase is 0 and no frame is asked for.
//
// A period that is not a finite number above zero is a programmer error. A
// debug build stops at the call. A release build returns 0 and asks for no
// frame.
cycle :: proc(cx: ^Context, period_ms: f32, steps := 0, loc := #caller_location) -> f32 {
	if !finite(period_ms) || period_ms <= 0 {
		when ODIN_DEBUG {
			panic(CYCLE_NOT_POSITIVE, loc)
		}
		return 0
	}
	if cx.desc.settings.reduce_motion {return 0}
	// The clock counts whole nanoseconds, so a shorter period counts as one.
	period := i64(clamp(f64(period_ms) * 1e6, 1, MAX_PERIOD_NS))
	now := now_ns(cx)
	into := now %% period
	if steps <= 0 {
		cx.curr.in_motion = true
		return below_one(f32(f64(into) / f64(period)))
	}
	// A step lasts a whole number of nanoseconds, and the last step of a
	// period takes what that division leaves over.
	count := min(i64(steps), period, MAX_STEPS)
	step := period / count
	k := min(into / step, count - 1)
	next := now - into + ((k + 1) * step if k + 1 < count else period)
	cx.curr.next_step = min(cx.curr.next_step.? or_else next, next)
	phase := f32(f64(k) / f64(count))
	if i64(phase * f32(count)) < k {phase = math.nextafter(phase, 1)}
	return below_one(phase)
}

// Where `run` is at `time_ns`, and whether it is over by then. The value is
// computed in f64 and rounded once: in f32, 60 percent of the way from 0 to
// 200 comes out one step above 120.
@(private = "file")
run_value :: proc(run: Tween_Run, time_ns: i64) -> (value: f32, over: bool) {
	duration := f64(run.motion.duration_ms) * 1e6
	elapsed := f64(time_ns - run.start_ns)
	if !(duration > 0) || elapsed >= duration {return run.to, true}
	from, to := f64(run.from), f64(run.to)
	return f32(from + (to - from) * curve(run.motion.easing, elapsed / duration)), false
}

// `ease` in f64.
@(private = "file")
curve :: proc(easing: Easing, p: f64) -> f64 {
	if !(p > 0) {return 0}
	if p >= 1 {return 1}
	switch easing {
	case .Out:
		rest := 1 - p
		return 1 - rest * rest * rest
	case .In_Out:
		if p < 0.5 {return 4 * p * p * p}
		rest := 2 - 2 * p
		return 1 - rest * rest * rest / 2
	case .In:
		return p * p * p
	case .Linear:
		return p
	}
	return p
}

// A phase is below 1. A share of a period that a f32 rounds up to 1 is the
// largest f32 under it.
@(private = "file")
below_one :: proc(phase: f32) -> f32 {
	return phase if phase < 1 else math.nextafter(f32(1), 0)
}

@(private = "file")
finite :: proc(v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}
