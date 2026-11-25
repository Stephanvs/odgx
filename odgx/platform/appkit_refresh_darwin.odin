#+private
package platform

import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import NS "vendor:darwin/AppKit"
import CV "vendor:darwin/CoreVideo"

foreign import core_video "system:CoreVideo.framework"

@(default_calling_convention = "c")
foreign core_video {
	CVDisplayLinkSetCurrentCGDisplay :: proc(link: CV.DisplayLinkRef, display: u32) -> CV.Return ---
}

// One window's refresh signal. A CVDisplayLink of the window's display calls
// back on a thread of its own at each refresh. What counts as evidence: a
// callback that runs after a request answers it, because the link calls back
// only at a refresh of its display. A request made while the link is stopped
// starts it, and the first callback after that is a refresh after the request.
//
// A link stops itself when refresh_callback_rule says so: the callback sets
// `stop_asked` and signals the platform's idle source, whose perform stops the
// link on the main thread. The main thread is the only one that starts and
// stops a link, so a stop never races a start, and the perform runs while
// the main thread waits in pump with no time limit, without ending that wait.
// Stopping from the link's own thread would race window_refresh's start.
Refresh_Clock :: struct {
	platform:   ^Platform,
	link:       CV.DisplayLinkRef,
	display:    u32, // the display the link follows; 0 before it follows one
	// Atomic. requested counts window_refresh calls, answered the last request
	// a refresh answered.
	requested:  u64,
	answered:   u64,
	stop_asked: bool, // atomic: the callback found the link unused long enough
	unused:     u32, // only the link's thread reads and writes it
	running:    bool, // only the main thread reads and writes it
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
	rule := refresh_callback_rule(requested, sync.atomic_load(&clock.answered), clock.unused)
	clock.unused = rule.unused
	if rule.answer {
		sync.atomic_store(&clock.answered, requested)
		_wake_impl(clock.platform)
	}
	if rule.stop {
		sync.atomic_store(&clock.stop_asked, true)
		b := (^AppKit)(clock.platform.backend)
		CF.RunLoopSourceSignal(b.idle_source)
		CF.RunLoopWakeUp(b.main_loop)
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

// The idle source's perform, on the main thread: stops each link whose
// callback asked, unless a request arrived since, which the link must answer.
idle_performed :: proc "c" (info: rawptr) {
	p := (^Platform)(info)
	b := (^AppKit)(p.backend)
	for w in b.windows {
		clock := w.refresh
		if clock == nil || !sync.atomic_exchange(&clock.stop_asked, false) {continue}
		if !clock.running || sync.atomic_load(&clock.requested) != sync.atomic_load(&clock.answered) {continue}
		CV.DisplayLinkStop(clock.link)
		clock.running = false
	}
}

refresh_clock_stop :: proc(clock: ^Refresh_Clock) {
	// Stop waits for a callback in progress, so none runs after the free.
	CV.DisplayLinkStop(clock.link)
	CV.DisplayLinkRelease(clock.link)
	free(clock)
}
