package platform

// A display link callback that found no request this many times in a row
// stops its link, so a window that stopped animating costs nothing.
REFRESH_IDLE_CALLBACKS :: 8

// What a window's display link does at one callback. It is decided from counts
// alone, with no AppKit or Core Video object, so the rule can be checked
// without a display.
Refresh_Callback :: struct {
	answer: bool, // a request waits: this refresh answers it and wakes the loop
	unused: u32, // refreshes in a row that answered no request, this one included
	stop:   bool, // the link has been unused long enough to stop
}

// `requested` counts window_refresh calls, `answered` the last request a
// refresh answered, and `unused` comes from the previous callback.
refresh_callback_rule :: proc "contextless" (requested, answered: u64, unused: u32) -> Refresh_Callback {
	if requested > answered {return {answer = true}}
	counted := min(unused + 1, REFRESH_IDLE_CALLBACKS)
	return {unused = counted, stop = counted == REFRESH_IDLE_CALLBACKS}
}
