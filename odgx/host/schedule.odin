package host

import "trellis:ui"

// What the loop decides, apart from what it does. Each procedure here reads
// plain data and returns plain data, so tests/host checks the decisions with
// literal values and no window.

// Why a window runs a frame. Causes often coincide, so a frame has a set.
Frame_Reason :: enum u8 {
	First, // the window's first frame, rendered before the window is shown
	Input, // events are queued for it
	Window, // resized, exposed, rescaled, a lost device recovered, or a tick that could not run it
	Wake, // its waker rang
	Animation, // its last frame set Next_Frame.asap, and its display has refreshed since (see MIN_ANIMATION_GAP_NS)
	Timer, // its Next_Frame.deadline_ns has passed
}
Frame_Reasons :: bit_set[Frame_Reason; u8]

// What the loop knows of one window when it decides.
Schedule :: struct {
	drawable:    bool, // alive and not occluded: a window that cannot be seen is never due
	pending:     Frame_Reasons, // First, Window, and Wake, recorded as they happen
	queued:      int, // events waiting for a frame
	next:        ui.Next_Frame, // what the window's last frame asked for
	finished_ns: i64, // when the window's last frame was presented or dropped
}

// An animating window runs one frame per refresh of its own display: the loop
// waits on the window's platform.window_refresh, which signals at that
// display's next refresh. Pump does not say which waitable ended a wait, so
// any wake at least this long after the window's last frame finished runs its
// next animation frame, and a sooner wake (another window's input, a waker)
// leaves it waiting for the refresh. A frame of up to about 3 ms still gets
// every refresh of a 240 Hz display; a heavier one gets every other refresh.
MIN_ANIMATION_GAP_NS :: 1_000_000

// The longest an animating window waits for its refresh. A window whose
// display sends none still animates, at 20 frames a second.
REFRESH_TIMEOUT_NS :: 50_000_000

// The reasons the window is due at `now_ns`. Empty when it is not due.
frame_reasons :: proc(s: Schedule, now_ns: i64) -> Frame_Reasons {
	if !s.drawable {return {}}
	reasons := s.pending
	if s.queued > 0 {reasons += {.Input}}
	if s.next.asap && now_ns >= s.finished_ns + MIN_ANIMATION_GAP_NS {reasons += {.Animation}}
	if s.next.deadline_ns != 0 && now_ns >= s.next.deadline_ns {reasons += {.Timer}}
	return reasons
}

Wait :: struct {
	timeout_ms: i64, // -1 = until an event arrives; 0 = poll
	paced:      bit_set[0 ..< MAX_WINDOWS], // animating windows, whose display's next refresh also ends the wait
}

// How long pump may sleep, for the windows in slot order. A window that is
// due ends the wait at once. Otherwise the earliest moment one becomes due is
// the timeout: its deadline, or the end of its wait for a refresh.
// `host_deadline_ns` is the host's own next moment (a script's next step);
// 0 = none.
wait_for :: proc(windows: []Schedule, now_ns: i64, host_deadline_ns: i64 = 0) -> Wait {
	w := Wait {
		timeout_ms = -1,
	}
	earliest := host_deadline_ns
	for s, i in windows {
		if frame_reasons(s, now_ns) != {} {return {timeout_ms = 0}}
		if !s.drawable {continue}
		if s.next.asap {
			w.paced += {i}
			earliest = earliest_of(earliest, s.finished_ns + REFRESH_TIMEOUT_NS)
		}
		if s.next.deadline_ns != 0 {earliest = earliest_of(earliest, s.next.deadline_ns)}
	}
	if earliest != 0 {
		// Rounded up: waking before the moment would only wait again.
		w.timeout_ms = max((earliest - now_ns + 999_999) / 1_000_000, 0)
	}
	return w
}

// The earlier of two moments, where 0 means none.
@(private)
earliest_of :: proc(a, b: i64) -> i64 {
	if a == 0 {return b}
	if b == 0 {return a}
	return min(a, b)
}

// Whether a finished frame goes to the screen. Only the last frame of a burst
// does, and only when it would change what the window shows.
should_present :: proc(changed: bool, events_left: int) -> bool {
	return changed && events_left == 0
}
