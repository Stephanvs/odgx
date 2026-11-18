// The loop's decisions with literal inputs: which windows are due, how long
// pump may wait, and whether a frame is presented. No window, no GPU.
package host_test

import "core:testing"
import "trellis:host"

MS :: 1_000_000

@(test)
an_idle_window_is_not_due_and_the_loop_sleeps_until_input :: proc(t: ^testing.T) {
	idle := host.Schedule {
		drawable = true,
	}
	testing.expect_value(t, host.frame_reasons(idle, 5_000 * MS), host.Frame_Reasons{})
	windows := []host.Schedule{idle, {}}
	testing.expect_value(t, host.wait_for(windows, 5_000 * MS), host.Wait{timeout_ms = -1})
}

@(test)
queued_events_make_a_window_due_now :: proc(t: ^testing.T) {
	typing := host.Schedule {
		drawable = true,
		queued   = 3,
	}
	testing.expect_value(t, host.frame_reasons(typing, 0), host.Frame_Reasons{.Input})
	windows := []host.Schedule{{drawable = true}, typing}
	testing.expect_value(t, host.wait_for(windows, 0), host.Wait{timeout_ms = 0})
}

@(test)
first_frame_wake_and_resize_reasons_are_reported_as_recorded :: proc(t: ^testing.T) {
	s := host.Schedule {
		drawable = true,
		pending  = {.First, .Wake, .Window},
	}
	testing.expect_value(t, host.frame_reasons(s, 0), host.Frame_Reasons{.First, .Wake, .Window})
	testing.expect_value(t, host.wait_for([]host.Schedule{s}, 0), host.Wait{timeout_ms = 0})
}

@(test)
a_future_deadline_is_the_timeout_rounded_up_and_due_once_reached :: proc(t: ^testing.T) {
	s := host.Schedule {
		drawable = true,
		next     = {deadline_ns = 1_150 * MS + 1},
	}
	testing.expect_value(t, host.frame_reasons(s, 1_000 * MS), host.Frame_Reasons{})
	testing.expect_value(t, host.wait_for([]host.Schedule{s}, 1_000 * MS), host.Wait{timeout_ms = 151})
	testing.expect_value(t, host.frame_reasons(s, 1_150 * MS + 1), host.Frame_Reasons{.Timer})
	testing.expect_value(t, host.wait_for([]host.Schedule{s}, 1_150 * MS + 1), host.Wait{timeout_ms = 0})
}

@(test)
the_earliest_deadline_wins_and_the_hosts_own_deadline_counts :: proc(t: ^testing.T) {
	windows := []host.Schedule{{drawable = true, next = {deadline_ns = 900 * MS}}, {drawable = true, next = {deadline_ns = 400 * MS}}}
	testing.expect_value(t, host.wait_for(windows, 0), host.Wait{timeout_ms = 400})
	testing.expect_value(t, host.wait_for(windows, 0, host_deadline_ns = 250 * MS), host.Wait{timeout_ms = 250})
	testing.expect_value(t, host.wait_for(windows, 0, host_deadline_ns = 2_000 * MS), host.Wait{timeout_ms = 400})
	testing.expect_value(t, host.wait_for([]host.Schedule{{drawable = true}}, 300 * MS, host_deadline_ns = 250 * MS), host.Wait{timeout_ms = 0})
}

// The last frame finished at 1000 ms. The window is due once its display's
// refresh answered the request that frame made, 4 ms later at 240 Hz, and not
// before, however often the loop wakes. Until then the loop waits for the
// refresh, and for at most 50 ms if none comes.
@(test)
an_animating_window_waits_for_its_displays_refresh_and_not_for_a_timer :: proc(t: ^testing.T) {
	fading := host.Schedule {
		drawable    = true,
		next        = {asap = true},
		finished_ns = 1_000 * MS,
	}
	refreshed := fading
	refreshed.refreshed = true
	testing.expect_value(t, host.frame_reasons(fading, 1_000 * MS + MS / 2), host.Frame_Reasons{})
	testing.expect_value(t, host.frame_reasons(fading, 1_004 * MS), host.Frame_Reasons{})
	testing.expect_value(t, host.frame_reasons(refreshed, 1_004 * MS), host.Frame_Reasons{.Animation})
	testing.expect_value(t, host.frame_reasons(fading, 1_050 * MS - 1), host.Frame_Reasons{})
	testing.expect_value(t, host.frame_reasons(fading, 1_050 * MS), host.Frame_Reasons{.Animation})
	windows := []host.Schedule{{drawable = true}, fading, fading}
	testing.expect_value(t, host.wait_for(windows, 1_000 * MS + MS / 2), host.Wait{timeout_ms = 50, paced = {1, 2}})
	testing.expect_value(t, host.wait_for([]host.Schedule{{drawable = true}, fading, refreshed}, 1_004 * MS), host.Wait{timeout_ms = 0})

	timer_soon := host.Schedule {
		drawable = true,
		next     = {deadline_ns = 1_005 * MS},
	}
	testing.expect_value(t, host.wait_for([]host.Schedule{fading, timer_soon}, 1_000 * MS + MS / 2), host.Wait{timeout_ms = 5, paced = {0}})
}

// The animating window's last frame finished at 1000 ms. Another window's timer
// wakes the loop at 1002 ms, before the animating window's display refreshed:
// the timer's window is due, and the animating window is not.
@(test)
another_windows_timer_does_not_make_an_animating_window_due_before_its_refresh :: proc(t: ^testing.T) {
	fading := host.Schedule {
		drawable    = true,
		next        = {asap = true},
		finished_ns = 1_000 * MS,
	}
	timer := host.Schedule {
		drawable = true,
		next     = {deadline_ns = 1_002 * MS},
	}
	testing.expect_value(t, host.frame_reasons(timer, 1_002 * MS), host.Frame_Reasons{.Timer})
	testing.expect_value(t, host.frame_reasons(fading, 1_002 * MS), host.Frame_Reasons{})
}

@(test)
a_window_that_cannot_be_seen_is_never_due_and_never_wakes_the_loop :: proc(t: ^testing.T) {
	minimized := host.Schedule {
		drawable = false,
		pending  = {.Wake},
		queued   = 2,
		next     = {asap = true, deadline_ns = 10 * MS},
	}
	testing.expect_value(t, host.frame_reasons(minimized, 20 * MS), host.Frame_Reasons{})
	testing.expect_value(t, host.wait_for([]host.Schedule{minimized}, 0), host.Wait{timeout_ms = -1})
}

@(test)
only_the_last_frame_of_a_burst_is_presented_and_only_when_it_changed :: proc(t: ^testing.T) {
	testing.expect_value(t, host.should_present(changed = true, events_left = 0), true)
	testing.expect_value(t, host.should_present(changed = true, events_left = 2), false)
	testing.expect_value(t, host.should_present(changed = false, events_left = 0), false)
}
