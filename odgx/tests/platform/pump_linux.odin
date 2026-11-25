package platform_test

// What a pump delivers and when it returns, told by the events it delivers and
// never by a clock.

import "core:testing"
import sdl "vendor:sdl3"
import "odgx:platform"
import "odgx:ui"

@(private = "file")
count_keys :: proc(out: []platform.Event_Out) -> int {
	keys := 0
	for item in out {
		if _, ok := item.event.(ui.Key_Event); ok {keys += 1}
	}
	return keys
}

// Pushes a key release into the window whose id `userdata` holds, from SDL's
// timer thread.
@(private = "file")
release_key :: proc "c" (userdata: rawptr, id: sdl.TimerID, interval: u32) -> u32 {
	e: sdl.Event
	e.key = {type = .KEY_UP, windowID = sdl.WindowID(uintptr(userdata)), scancode = .X}
	_ = sdl.PushEvent(&e)
	return 0
}

// A refresh request that has come due ends one pump and is then gone, whether
// or not the pumps after it still pass its signal and whether or not anybody
// asks window_refreshed. Each pump after the answer is given a key that a
// timer pushes 50 ms later and a timeout far beyond that: a pump that waits
// returns with the key, and one that does not returns with nothing.
@(test)
a_refresh_request_ends_one_pump_and_is_then_gone :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	signal := platform.window_refresh(&f.p, f.w)
	if !testing.expect(t, signal != nil) {return}
	// A pump that delivers nothing ended at the request or at its timeout.
	answered := false
	for _ in 0 ..< 8 {
		clear(&f.out)
		platform.pump(&f.p, 1000, {signal}, &f.out)
		if len(f.out) == 0 {
			answered = true
			break
		}
	}
	if !testing.expect(t, answered, "a pump waiting on the refresh request ended with nothing delivered") {return}

	for waitables, i in ([2][]rawptr{{signal}, nil}) {
		clear(&f.out)
		if !testing.expect(t, sdl.AddTimer(50, release_key, rawptr(uintptr(id))) != 0) {return}
		platform.pump(&f.p, 5000, waitables, &f.out)
		keys := count_keys(f.out[:])
		if !testing.expectf(t, keys == 1, "pump %d after the answer, passing the signal %v: it returned with %d keys, so it did not wait for the timer's key", i + 1, len(waitables) > 0, keys) {return}
	}
	testing.expect(t, platform.window_refreshed(&f.p, f.w), "the request stays answered")
}

// A pump takes at most a fixed number of events and leaves the rest queued, so
// 4,097 key releases all arrive over the pumps it takes.
@(test)
every_queued_event_arrives_over_the_pumps_it_takes :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	PUSHED :: 4097
	for _ in 0 ..< PUSHED {
		e: sdl.Event
		e.key = {type = .KEY_UP, windowID = id, scancode = .X}
		if !testing.expect(t, sdl.PushEvent(&e), "SDL queued the key") {return}
	}
	keys := 0
	for _ in 0 ..< 8 {
		clear(&f.out)
		platform.pump(&f.p, 0, nil, &f.out)
		keys += count_keys(f.out[:])
	}
	testing.expect_value(t, keys, PUSHED)
}
