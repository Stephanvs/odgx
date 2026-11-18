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
}

// The reasons the window is due at `now_ns`. Empty when it is not due.
frame_reasons :: proc(s: Schedule, now_ns: i64) -> Frame_Reasons {
	if !s.drawable {return {}}
	reasons := s.pending
	if s.queued > 0 {reasons += {.Input}}
	if s.next.asap {reasons += {.Animation}}
	if s.next.deadline_ns != 0 && now_ns >= s.next.deadline_ns {reasons += {.Timer}}
	return reasons
}

// The longest an animating window waits for its frame-latency waitable. A
// frame that changed no pixel presents nothing, so no waitable signals after
// it, and the animation would otherwise stall until the next input.
PACE_MS :: 16

Wait :: struct {
	timeout_ms: i64, // -1 = until an event arrives; 0 = poll
	paced:      bit_set[0 ..< MAX_WINDOWS], // windows whose frame-latency waitable also ends the wait
}

// How long pump may sleep, for the windows in slot order. A window due for
// any reason but animation ends the wait at once. An animating window ends it
// at the display's pace: when its waitable signals, or after PACE_MS. A
// future deadline is a timeout. `host_deadline_ns` is the host's own next
// moment (a script's next step); 0 = none.
wait_for :: proc(windows: []Schedule, now_ns: i64, host_deadline_ns: i64 = 0) -> Wait {
	w := Wait {
		timeout_ms = -1,
	}
	earliest := host_deadline_ns
	for s, i in windows {
		reasons := frame_reasons(s, now_ns)
		if reasons - {.Animation} != {} {return {timeout_ms = 0}}
		if .Animation in reasons {
			w.paced += {i}
			w.timeout_ms = PACE_MS
		}
		if s.drawable && s.next.deadline_ns != 0 && (earliest == 0 || s.next.deadline_ns < earliest) {
			earliest = s.next.deadline_ns
		}
	}
	if earliest != 0 {
		// Rounded up: waking before the deadline would only wait again.
		until := max((earliest - now_ns + 999_999) / 1_000_000, 0)
		if w.timeout_ms < 0 || until < w.timeout_ms {w.timeout_ms = until}
	}
	return w
}

// Whether a finished frame goes to the screen. Only the last frame of a burst
// does, and only when it would change what the window shows.
should_present :: proc(changed: bool, events_left: int) -> bool {
	return changed && events_left == 0
}
