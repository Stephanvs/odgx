// AppKit creates windows on the main thread only, and core:testing runs every
// test on a thread of its own. So the test runs this test program again with
// ODGX_PLATFORM_PROBE set: there an @(init) procedure, which runs on the main
// thread before the test runner starts, drives a hidden window, prints one
// line per check that failed, and exits. The test reads those lines.
package platform_test

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import NS "vendor:darwin/AppKit"
import "odgx:gpu"
import "odgx:platform"
import "odgx:ui"

PROBE_VARIABLE :: "ODGX_PLATFORM_PROBE"

// The scale the probe's window reports: not 1, and not the display's.
PROBE_SCALE :: "1.25"

@(test)
a_hidden_appkit_window_opens_wakes_and_changes_state_without_showing :: proc(t: ^testing.T) {
	environment, env_err := os.environ(context.temp_allocator)
	testing.expect_value(t, env_err, nil)
	env := make([dynamic]string, context.temp_allocator)
	append(&env, ..environment)
	append(&env, PROBE_VARIABLE + "=1", "ODGX_SCALE=" + PROBE_SCALE)
	self, path_err := os.get_executable_path(context.temp_allocator)
	if !testing.expect_value(t, path_err, nil) {return}
	state, stdout, stderr, err := os.process_exec({command = {self}, env = env[:]}, context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	report := string(stdout)
	testing.expectf(t, state.exited && state.exit_code == 0, "the probe exited with %d; it printed:\n%s%s", state.exit_code, report, string(stderr))
	testing.expectf(t, strings.has_suffix(report, "probe done\n"), "the probe did not finish; it printed:\n%s%s", report, string(stderr))
	for line in strings.split_lines_iterator(&report) {
		testing.expectf(t, !strings.has_prefix(line, "FAIL"), "%s", line)
	}
}

@(init, private = "file")
probe_on_the_main_thread :: proc "contextless" () {
	context = runtime.default_context()
	if value, found := os.lookup_env(PROBE_VARIABLE, context.temp_allocator); !found || value == "" {return}
	probe()
	fmt.println("probe done")
	os.exit(0)
}

@(private = "file")
check :: proc(ok: bool, format: string, args: ..any) {
	if ok {return}
	fmt.print("FAIL ")
	fmt.printfln(format, ..args)
}

@(private = "file")
probe :: proc() {
	p: platform.Platform
	if err := platform.init(&p, {app_name = "platform_test", hidden = true}); err != .None {
		check(false, "platform.init: %v", err)
		return
	}
	defer platform.destroy(&p)
	size := ui.Logical{256, 64}
	w, open_err := platform.window_open(&p, {title = "platform_test", size = size, chrome = .Custom})
	if open_err != .None {
		check(false, "platform.window_open: %v", open_err)
		return
	}
	out: [dynamic]platform.Event_Out
	defer delete(out)

	info := platform.window_info(&p, w)
	check(info.size == size, "a new window's client size is %v, want %v", info.size, size)
	check(info.scale == 1.25, "the window's scale is %v, want ODGX_SCALE's 1.25", info.scale)
	check(!info.visible && !info.occluded, "a hidden window is visible %v and occluded %v, want neither", info.visible, info.occluded)
	target, is_layer := platform.surface_target(&p, w).(gpu.Metal_Layer_Target)
	check(is_layer && target.layer != nil, "the surface target is %v, want a CAMetalLayer", platform.surface_target(&p, w))

	// Shown, a hidden window stays hidden and nothing takes the focus.
	platform.window_show(&p, w, activate = true)
	platform.pump(&p, 0, nil, &out)
	info = platform.window_info(&p, w)
	check(!info.visible && !info.active, "after window_show a hidden window is visible %v and active %v", info.visible, info.active)

	// A timeout with nothing to do ends the wait after about that long.
	start := time.tick_now()
	clear(&out)
	platform.pump(&p, 100, nil, &out)
	waited := time.duration_milliseconds(time.tick_since(start))
	check(waited >= 95 && waited < 1000, "a pump with a 100 ms timeout waited %.1f ms", waited)

	// A wake from another thread ends the wait. Any AppKit event also ends it,
	// so the pumps go on until the wake has rung, each with a long timeout.
	Wake :: struct {
		p:    ^platform.Platform,
		rung: bool,
	}
	wake := Wake{p = &p}
	waker := thread.create_and_start_with_poly_data(&wake, proc(wake: ^Wake) {
		time.sleep(50 * time.Millisecond)
		sync.atomic_store(&wake.rung, true)
		platform.wake(wake.p)
	})
	start = time.tick_now()
	for !sync.atomic_load(&wake.rung) && time.tick_since(start) < 5 * time.Second {platform.pump(&p, 2000, nil, &out)}
	waited = time.duration_milliseconds(time.tick_since(start))
	thread.join(waker)
	thread.destroy(waker)
	check(waited >= 45 && waited < 1000, "a wake 50 ms in ended the wait after %.1f ms", waited)

	probe_keys(&p, w, &out)

	// Maximize and restore change the state and the size, and show nothing.
	platform.window_act(&p, w, ui.Toggle_Maximize{})
	platform.pump(&p, 0, nil, &out)
	info = platform.window_info(&p, w)
	check(info.maximized && info.size.x > size.x && info.size.y > size.y && !info.visible, "maximized: %v", info)
	platform.window_act(&p, w, ui.Toggle_Maximize{})
	platform.pump(&p, 0, nil, &out)
	info = platform.window_info(&p, w)
	check(!info.maximized && info.size == size && !info.visible, "restored: %v", info)

	// A minimized hidden window is occluded, and cannot be restored unseen.
	platform.window_act(&p, w, ui.Minimize_Window{})
	platform.window_act(&p, w, ui.Toggle_Maximize{})
	info = platform.window_info(&p, w)
	check(info.occluded && !info.maximized && !info.visible, "minimized: %v", info)

	// Closing is the host's decision: the request arrives as an event.
	clear(&out)
	platform.window_act(&p, w, ui.Close_Window{})
	platform.pump(&p, 0, nil, &out)
	close_requested := false
	for e in out {
		if event, ok := e.event.(ui.Window_Event); ok && e.window == w && event.kind == .Close_Requested {close_requested = true}
	}
	check(close_requested, "Close_Window gave the events %v, want a Close_Requested", out[:])
	platform.window_close(&p, w)
}

// Key presses sent to the probe's own window, as AppKit delivers them, and the
// text input client's methods called the way an input method calls them.
@(private = "file")
probe_keys :: proc(p: ^platform.Platform, w: platform.Window, out: ^[dynamic]platform.Event_Out) {
	window := (^NS.Window)(p.windows[w - 1].native)
	view := window->contentView()
	press :: proc(p: ^platform.Platform, window: ^NS.Window, out: ^[dynamic]platform.Event_Out, kind: NS.EventType, code: u16, characters: string, flags: NS.EventModifierFlags = {}) -> []platform.Event_Out {
		clear(out)
		keys := NS.String.alloc()->initWithOdinString(characters)
		defer keys->release()
		event := NS.Event.keyEventWithType(kind, {}, flags, 0, window->windowNumber(), nil, keys, keys, false, code)
		window->sendEvent(event)
		platform.pump(p, 0, nil, out)
		return out[:]
	}
	expect_key :: proc(events: []platform.Event_Out, want: ui.Key_Event, what: string) {
		for e in events {
			if got, ok := e.event.(ui.Key_Event); ok {
				check(got.key == want.key && got.mods == want.mods && got.down == want.down && got.text == want.text, "%s: %v, want %v", what, got, want)
				return
			}
		}
		check(false, "%s: no Key_Event among %v", what, events)
	}

	// No text field has focus: AppKit's characters are what the press types.
	expect_key(press(p, window, out, .KeyDown, 0x00, "a"), {key = .A, down = true, text = "a"}, "a press of A")
	expect_key(press(p, window, out, .KeyUp, 0x00, "a"), {key = .A}, "a release of A")
	expect_key(press(p, window, out, .KeyDown, 0x08, "c", {.Command}), {key = .C, mods = {.Super}, down = true}, "Cmd+C, a command")
	expect_key(press(p, window, out, .KeyDown, 0x7B, "\uF702"), {key = .Left, down = true}, "the left arrow")

	// With a text field focused, the press goes through the input method.
	focused := ui.Window_Out{ime = {active = true, caret = {{40, 10}, {41, 30}}}}
	platform.window_publish(p, w, &focused)
	expect_key(press(p, window, out, .KeyDown, 0x00, "a"), {key = .A, down = true, text = "a"}, "A through interpretKeyEvents")
	expect_key(press(p, window, out, .KeyDown, 0x24, "\r"), {key = .Enter, down = true}, "Enter through interpretKeyEvents")

	// A composition, then its commit, as an input method sends them.
	clear(out)
	marked := NS.String.alloc()->initWithOdinString("かな")
	defer marked->release()
	intrinsics.objc_send(nil, view, "setMarkedText:selectedRange:replacementRange:", marked, NS.Range{1, 0}, NS.Range{NS.NotFound, 0})
	composing := intrinsics.objc_send(bool, view, "hasMarkedText")
	committed := NS.String.alloc()->initWithOdinString("仮名")
	defer committed->release()
	intrinsics.objc_send(nil, view, "insertText:replacementRange:", committed, NS.Range{NS.NotFound, 0})
	platform.pump(p, 0, nil, out)
	check(composing && !intrinsics.objc_send(bool, view, "hasMarkedText"), "hasMarkedText was %v while composing and is %v after the commit", composing, intrinsics.objc_send(bool, view, "hasMarkedText"))
	ime: [dynamic]ui.Ime_Event
	defer delete(ime)
	for e in out {
		if event, ok := e.event.(ui.Ime_Event); ok {append(&ime, event)}
	}
	check(len(ime) == 2 && ime[0].kind == .Compose && ime[0].text == "かな" && ime[0].caret == 3 && ime[1].kind == .Commit && ime[1].text == "仮名", "the composition gave %v, want Compose かな with its caret at byte 3, then Commit 仮名", ime[:])

	unfocused := ui.Window_Out{}
	platform.window_publish(p, w, &unfocused)
}
