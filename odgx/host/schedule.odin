package host

import "trellis:ui"

// The pacing rule. A frame paced by the display runs when the window's own
// display has refreshed for the window's own request, and for no other reason.
// The request is the one window_refresh the loop asks at the end of each frame
// that sets Next_Frame.asap. The platform answers it only with a refresh whose
// wait began after it, on the display the window is on, and
// platform.window_refreshed says whether it has been answered. So a wake for
// another window, a wait begun for an earlier request, and a wait on a display
// the window has left all answer nothing. A display that sends no refresh
// answers nothing either, and REFRESH_TIMEOUT_NS paces the window instead.
// Input, a timer, or a waker still run a frame at once, without waiting for a
// refresh.

// What the loop decides, apart from what it does. Each procedure here reads
// plain data and returns plain data, so tests/host checks the decisions with
// literal values and no window.

// Why a window runs a frame. Causes often coincide, so a frame has a set.
Frame_Reason :: enum u8 {
	First, // the window's first frame, rendered before the window is shown
	Input, // events are queued for it
	Window, // resized, exposed, rescaled, or a tick that could not run it
	Device, // its device is new: the windows moved to the hardware device, or a lost device was recreated
	Wake, // its waker rang
	Animation, // its last frame set Next_Frame.asap, and its display has refreshed for it since (the pacing rule)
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
	refreshed:   bool, // the refresh asked for at the end of the window's last frame has come
}

// The longest an animating window waits for its refresh. A window whose
// display sends none still animates: each frame starts this long after the
// last one ended, a little under 20 frames a second (50.3 ms apart, measured
// for a small window on Windows).
REFRESH_TIMEOUT_NS :: 50_000_000

// The reasons the window is due at `now_ns`. Empty when it is not due.
frame_reasons :: proc(s: Schedule, now_ns: i64) -> Frame_Reasons {
	if !s.drawable {return {}}
	reasons := s.pending
	if s.queued > 0 {reasons += {.Input}}
	if s.next.asap && (s.refreshed || now_ns >= s.finished_ns + REFRESH_TIMEOUT_NS) {reasons += {.Animation}}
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
