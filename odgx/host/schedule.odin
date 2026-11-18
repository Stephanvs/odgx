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
	Animation, // its last frame set Next_Frame.asap
	Timer, // its Next_Frame.deadline_ns has passed
}
Frame_Reasons :: bit_set[Frame_Reason; u8]

// What the loop knows of one window when it decides.
Schedule :: struct {
	drawable: bool, // alive and not occluded: a window that cannot be seen is never due
	pending:  Frame_Reasons, // First, Window, and Wake, recorded as they happen
	queued:   int, // events waiting for a frame
	next:     ui.Next_Frame, // what the window's last frame asked for
	last_ns:  i64, // when the window's last frame started
}

// The shortest time between two animation frames of a window. Animation
// frames run no faster than this, so a wake that comes soon after a frame
// (another window's input, a frame-latency waitable that signals as soon as
// the compositor takes the frame) does not run a frame nobody can see. Waits
// round up to the OS timer, so with Windows' default 15.6 ms timer an
// animation runs at about 64 frames a second.
ANIMATION_INTERVAL_NS :: 1_000_000_000 / 120

// The reasons the window is due at `now_ns`. Empty when it is not due.
frame_reasons :: proc(s: Schedule, now_ns: i64) -> Frame_Reasons {
	if !s.drawable {return {}}
	reasons := s.pending
	if s.queued > 0 {reasons += {.Input}}
	if s.next.asap && now_ns >= s.last_ns + ANIMATION_INTERVAL_NS {reasons += {.Animation}}
	if s.next.deadline_ns != 0 && now_ns >= s.next.deadline_ns {reasons += {.Timer}}
	return reasons
}

Wait :: struct {
	timeout_ms: i64, // -1 = until an event arrives; 0 = poll
	paced:      bit_set[0 ..< MAX_WINDOWS], // animating windows, whose frame-latency waitable also ends the wait
}

// How long pump may sleep, for the windows in slot order. A window that is
// due ends the wait at once. Otherwise the earliest moment one becomes due is
// the timeout: its next animation frame or its deadline. `host_deadline_ns` is
// the host's own next moment (a script's next step); 0 = none.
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
			earliest = earliest_of(earliest, s.last_ns + ANIMATION_INTERVAL_NS)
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
