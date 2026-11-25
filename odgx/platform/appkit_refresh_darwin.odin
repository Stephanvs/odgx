#+private
package platform

import "core:sync"
import NS "vendor:darwin/AppKit"
import CV "vendor:darwin/CoreVideo"

foreign import core_video "system:CoreVideo.framework"

@(default_calling_convention = "c")
foreign core_video {
	CVDisplayLinkSetCurrentCGDisplay :: proc(link: CV.DisplayLinkRef, display: u32) -> CV.Return ---
}

// A display link callback that found no request this many times in a row lets
// pump stop the link, so a window that stopped animating costs nothing.
REFRESH_IDLE_CALLBACKS :: 8

// One window's refresh signal. A CVDisplayLink of the window's display calls
// back on a thread of its own at each refresh. What counts as evidence: a
// callback that runs after a request answers it, because the link calls back
// only at a refresh of its display. A request made while the link is stopped
// starts it, and the first callback after that is a refresh after the request.
Refresh_Clock :: struct {
	platform:  ^Platform,
	link:      CV.DisplayLinkRef,
	display:   u32, // the display the link follows; 0 before it follows one
	// Atomic. requested counts window_refresh calls, answered the last request
	// a refresh answered, idle the callbacks since the last request.
	requested: u64,
	answered:  u64,
	idle:      u32,
	running:   bool, // only the main thread starts and stops the link
}

_window_refresh_impl :: proc(p: ^Platform, w: Window) -> rawptr {
	b := (^AppKit)(p.backend)
	win := &b.windows[w - 1]
	if win.refresh == nil {
		clock := new(Refresh_Clock)
		if clock == nil {return nil}
		clock.platform = p
		if CV.DisplayLinkCreateWithActiveCGDisplays(&clock.link) != 0 || clock.link == nil {
			free(clock)
			return nil
		}
		CV.DisplayLinkSetOutputCallback(clock.link, refresh_callback, clock)
		refresh_clock_follow(clock, win.window)
		win.refresh = clock
	}
	clock := win.refresh
	sync.atomic_add(&clock.requested, 1)
	sync.atomic_store(&clock.idle, 0)
	if !clock.running {
		clock.running = CV.DisplayLinkStart(clock.link) == 0
	}
	return clock
}

_window_refreshed_impl :: proc(p: ^Platform, w: Window) -> bool {
	clock := (^AppKit)(p.backend).windows[w - 1].refresh
	if clock == nil {return false}
	requested := sync.atomic_load(&clock.requested)
	return requested > 0 && sync.atomic_load(&clock.answered) == requested
}

refresh_callback :: proc "c" (link: CV.DisplayLinkRef, now: CV.TimeStamp, output: CV.TimeStamp, flags_in: CV.OptionFlags, flags_out: ^CV.OptionFlags, data: rawptr) -> CV.Return {
	clock := (^Refresh_Clock)(data)
	requested := sync.atomic_load(&clock.requested)
	if requested > sync.atomic_load(&clock.answered) {
		sync.atomic_store(&clock.answered, requested)
		_wake_impl(clock.platform)
	} else {
		sync.atomic_add(&clock.idle, 1)
	}
	return 0
}

// The link follows the display the window is on; a hidden window, which is
// on none, follows the main display.
refresh_clock_follow :: proc(clock: ^Refresh_Clock, window: ^NS.Window) {
	screen := window->screen()
	if screen == nil {screen = NS.Screen.mainScreen()}
	if screen == nil {return}
	number := (^NS.Number)(screen->deviceDescription()->objectForKey(NS.id(NS.AT("NSScreenNumber"))))
	if number == nil {return}
	display := u32(number->unsignedIntValue())
	if display == clock.display {return}
	clock.display = display
	CVDisplayLinkSetCurrentCGDisplay(clock.link, display)
}

// Called by pump on the main thread: a link with no request for a while stops.
refresh_clock_idle :: proc(clock: ^Refresh_Clock) {
	if !clock.running || sync.atomic_load(&clock.idle) < REFRESH_IDLE_CALLBACKS {return}
	CV.DisplayLinkStop(clock.link)
	clock.running = false
}

refresh_clock_stop :: proc(clock: ^Refresh_Clock) {
	// Stop waits for a callback in progress, so none runs after the free.
	CV.DisplayLinkStop(clock.link)
	CV.DisplayLinkRelease(clock.link)
	free(clock)
}
