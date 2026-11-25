package platform_test

// What a pump delivers and when it returns, told by the events it delivers and
// never by a clock.

import "base:runtime"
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
// asks window_refreshed. Each pump is given a key that a timer pushes later
// and a timeout far beyond that: a pump that waits for the key returns with
// it, and one that something else ended returns without it. The first pump
// must end without the key and with the request answered, so the signal and
// nothing else ended it.
@(test)
a_refresh_request_ends_one_pump_and_is_then_gone :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	signal := platform.window_refresh(&f.p, f.w)
	if !testing.expect(t, signal != nil) {return}
	if !testing.expect(t, sdl.AddTimer(1000, release_key, rawptr(uintptr(id))) != 0) {return}
	clear(&f.out)
	platform.pump(&f.p, 5000, {signal}, &f.out)
	keys := count_keys(f.out[:])
	answered := platform.window_refreshed(&f.p, f.w)
	// The timer's key still comes, and the pumps below must not meet it.
	for count_keys(f.out[:]) == 0 {platform.pump(&f.p, 5000, nil, &f.out)}
	if !testing.expectf(t, keys == 0 && answered, "the first pump given the signal returned with %d keys and the request answered %v, so the signal did not end it", keys, answered) {return}

	for waitables, i in ([2][]rawptr{{signal}, nil}) {
		clear(&f.out)
		if !testing.expect(t, sdl.AddTimer(50, release_key, rawptr(uintptr(id))) != 0) {return}
		platform.pump(&f.p, 5000, waitables, &f.out)
		later := count_keys(f.out[:])
		if !testing.expectf(t, later == 1, "pump %d after the answer, passing the signal %v: it returned with %d keys, so it did not wait for the timer's key", i + 1, len(waitables) > 0, later) {return}
	}
	testing.expect(t, platform.window_refreshed(&f.p, f.w), "the request stays answered")
}

@(private = "file")
Refresh_Ask :: struct {
	p: ^platform.Platform,
	w: platform.Window,
}

@(private = "file")
ask_refresh :: proc "c" (userdata: rawptr) {
	context = runtime.default_context()
	ask := (^Refresh_Ask)(userdata)
	_ = platform.window_refresh(ask.p, ask.w)
}

// Asks for a refresh on the main thread, from inside the pump that waits there.
@(private = "file")
ask_refresh_on_main_thread :: proc "c" (userdata: rawptr, id: sdl.TimerID, interval: u32) -> u32 {
	_ = sdl.RunOnMainThread(ask_refresh, userdata, false)
	return 0
}

// A pump given a spent signal and no time limit waits. A refresh asked for
// from a callback the pump runs 30 ms into that wait ends it at the refresh,
// before a key that a timer pushes 2 s in.
@(test)
a_refresh_asked_for_during_a_pump_ends_that_pump :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	signal := platform.window_refresh(&f.p, f.w)
	for _ in 0 ..< 100 {
		if platform.window_refreshed(&f.p, f.w) {break}
		platform.pump(&f.p, 10, {signal}, &f.out)
	}
	platform.pump(&f.p, 0, {signal}, &f.out)
	if !testing.expect(t, platform.window_refreshed(&f.p, f.w), "the first request was answered") {return}

	ask := Refresh_Ask{&f.p, f.w}
	if !testing.expect(t, sdl.AddTimer(30, ask_refresh_on_main_thread, &ask) != 0) {return}
	if !testing.expect(t, sdl.AddTimer(2000, release_key, rawptr(uintptr(id))) != 0) {return}
	clear(&f.out)
	platform.pump(&f.p, -1, {signal}, &f.out)
	keys := count_keys(f.out[:])
	answered := platform.window_refreshed(&f.p, f.w)
	// The timer's key still comes, and no later test may meet it.
	for count_keys(f.out[:]) == 0 {platform.pump(&f.p, 5000, nil, &f.out)}
	testing.expectf(t, keys == 0, "the pump returned with %d keys, so it slept until the timer's key", keys)
	testing.expect(t, answered, "the pump ended with the request answered")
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
