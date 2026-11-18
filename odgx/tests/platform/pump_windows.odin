package platform_test

import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"
import "trellis:platform"
import "trellis:ui"

// A pump that never returns would hang the test run. This thread ends such a
// pump after RESCUE_AFTER with a message, which the test then sees as too late.
RESCUE_AFTER :: 2 * time.Second

Rescue :: struct {
	hwnd:     win32.HWND,
	done:     win32.HANDLE,
	wake:     ^platform.Platform, // rung after `delay`, when set
	signal:   win32.HANDLE, // set after `delay`, when set
	delay:    time.Duration,
	thread:   ^thread.Thread,
}

rescue_start :: proc(r: ^Rescue, hwnd: win32.HWND) {
	r.hwnd = hwnd
	r.done = win32.CreateEventW(nil, true, false, nil)
	r.thread = thread.create_and_start_with_data(r, proc(data: rawptr) {
		r := (^Rescue)(data)
		time.sleep(r.delay)
		if r.wake != nil {platform.wake(r.wake)}
		if r.signal != nil {win32.SetEvent(r.signal)}
		if win32.WaitForSingleObject(r.done, u32(RESCUE_AFTER / time.Millisecond)) != win32.WAIT_OBJECT_0 {
			win32.PostMessageW(r.hwnd, win32.WM_NULL, 0, 0)
		}
	})
}

rescue_stop :: proc(r: ^Rescue) {
	win32.SetEvent(r.done)
	thread.join(r.thread)
	thread.destroy(r.thread)
	win32.CloseHandle(r.done)
}

@(test)
wake_from_another_thread_ends_a_pump_that_waits_forever :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	r := Rescue{wake = &f.p, delay = 50 * time.Millisecond}
	rescue_start(&r, f.hwnd)
	start := time.tick_now()
	platform.pump(&f.p, -1, nil, &f.out)
	waited := time.tick_since(start)
	rescue_stop(&r)
	testing.expectf(t, waited >= 40 * time.Millisecond && waited < time.Second, "pump returned after %v", waited)
	expect_events(t, pump_events(&f), {})
}

@(test)
a_wake_before_the_pump_ends_its_wait :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	platform.wake(&f.p)
	r: Rescue
	rescue_start(&r, f.hwnd)
	start := time.tick_now()
	platform.pump(&f.p, -1, nil, &f.out)
	waited := time.tick_since(start)
	rescue_stop(&r)
	testing.expectf(t, waited < time.Second, "pump returned after %v", waited)
}

// A message another thread sends is delivered by the first look at the queue,
// even a look that finds nothing posted. Its event must end the pump.
@(test)
a_close_sent_from_another_thread_ends_a_pump_that_waits_forever :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	sender := thread.create_and_start_with_data(rawptr(f.hwnd), proc(hwnd: rawptr) {
		win32.SendMessageW(win32.HWND(hwnd), win32.WM_CLOSE, 0, 0)
	})
	// GetQueueStatus reports the sent message without delivering it.
	for _ in 0 ..< 2000 {
		if win32.GetQueueStatus(win32.QS_SENDMESSAGE) >> 16 != 0 {break}
		time.sleep(time.Millisecond)
	}
	r: Rescue
	rescue_start(&r, f.hwnd)
	start := time.tick_now()
	platform.pump(&f.p, -1, nil, &f.out)
	waited := time.tick_since(start)
	rescue_stop(&r)
	thread.join(sender)
	thread.destroy(sender)
	testing.expectf(t, waited < time.Second, "pump returned after %v", waited)
	events := make([dynamic]ui.Event, context.temp_allocator)
	for out in f.out {append(&events, out.event)}
	expect_events(t, events[:], {ui.Window_Event{kind = .Close_Requested}})
}

@(test)
a_signaled_waitable_ends_the_wait :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	waitable := win32.CreateEventW(nil, true, false, nil)
	defer win32.CloseHandle(waitable)
	r := Rescue{signal = waitable, delay = 50 * time.Millisecond}
	rescue_start(&r, f.hwnd)
	start := time.tick_now()
	platform.pump(&f.p, -1, {rawptr(waitable)}, &f.out)
	waited := time.tick_since(start)
	rescue_stop(&r)
	testing.expectf(t, waited >= 40 * time.Millisecond && waited < time.Second, "pump returned after %v", waited)
}

@(test)
the_timeout_ends_the_wait :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	start := time.tick_now()
	platform.pump(&f.p, 60, nil, &f.out)
	waited := time.tick_since(start)
	testing.expectf(t, waited >= 50 * time.Millisecond && waited < time.Second, "pump returned after %v", waited)
	expect_events(t, pump_events(&f), {})
}

Tick_Log :: struct {
	out:   ^[dynamic]platform.Event_Out,
	ticks: int,
	// What had arrived when the first tick ran.
	first: [dynamic]ui.Event,
}

// The OS loop is stood in for by its own messages: WM_ENTERSIZEMOVE, the sizes
// it sends, its end. The test cannot start the real loop without real input.
@(test)
the_size_move_loop_ticks_the_host_with_the_new_size :: proc(t: ^testing.T) {
	log := Tick_Log{first = make([dynamic]ui.Event, context.temp_allocator)}
	on_tick :: proc(user: rawptr) {
		log := (^Tick_Log)(user)
		if log.ticks == 0 {
			for out in log.out {append(&log.first, out.event)}
		}
		log.ticks += 1
	}
	f: Fixture
	if !fixture_open(&f, t, desc = {app_name = "platform_test", on_modal_tick = on_tick, user = &log}) {return}
	defer fixture_close(&f)
	log.out = &f.out

	post(&f, win32.WM_ENTERSIZEMOVE)
	post(&f, win32.WM_SIZE, win32.SIZE_RESTORED, point_lparam(TEST_SIZE_PX.x, TEST_SIZE_PX.y))
	pump_events(&f)
	expect_events(t, log.first[:], {ui.Window_Event{kind = .Resized}})
	testing.expect_value(t, log.ticks, 1)

	// The timer ticks while the loop runs and nothing else happens.
	platform.pump(&f.p, 100, nil, &f.out)
	testing.expectf(t, log.ticks >= 2, "%d ticks", log.ticks)

	post(&f, win32.WM_EXITSIZEMOVE)
	pump_events(&f)
	after := log.ticks
	platform.pump(&f.p, 60, nil, &f.out)
	testing.expect_value(t, log.ticks, after)

	// Outside pump the host is running already, so a size sends no tick.
	post(&f, win32.WM_ENTERSIZEMOVE)
	pump_events(&f)
	win32.SendMessageW(f.hwnd, win32.WM_SIZE, win32.SIZE_RESTORED, point_lparam(TEST_SIZE_PX.x, TEST_SIZE_PX.y))
	testing.expect_value(t, log.ticks, after)
	post(&f, win32.WM_EXITSIZEMOVE)
	pump_events(&f)
}
