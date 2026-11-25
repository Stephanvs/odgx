package platform_test

// The SDL3 platform as a host drives it. Each test opens one window that is
// never shown, under the display server tools/linux/headless.sh starts, and
// feeds it events through SDL's own queue, so nothing reaches the session.

import "core:image"
import "core:log"
import "core:os"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import sdl "vendor:sdl3"
import "odgx:draw"
import "odgx:gpu"
import "odgx:platform"
import "odgx:ui"

// The platform is one per process, and the test runner runs tests on several
// threads, so the tests take turns.
@(private = "file")
one_platform_at_a_time: sync.Mutex

@(private = "file")
TEST_SIZE :: ui.Logical{256, 64}

@(private = "file")
Fixture :: struct {
	p:      platform.Platform,
	w:      platform.Window,
	window: ^sdl.Window,
	out:    [dynamic]platform.Event_Out,
}

@(private = "file")
fixture_open :: proc(f: ^Fixture, t: ^testing.T, chrome := ui.Chrome.System) -> bool {
	sync.mutex_lock(&one_platform_at_a_time)
	if err := platform.init(&f.p, {app_name = "platform_test", hidden = true}); err != .None {
		sync.mutex_unlock(&one_platform_at_a_time)
		testing.expect_value(t, err, platform.Error.None)
		return false
	}
	w, err := platform.window_open(&f.p, {title = "platform_test", size = TEST_SIZE, min_size = {16, 16}, chrome = chrome})
	if err != .None {
		platform.destroy(&f.p)
		sync.mutex_unlock(&one_platform_at_a_time)
		testing.expect_value(t, err, platform.Error.None)
		return false
	}
	f.w = w
	f.window = (^sdl.Window)(platform.surface_target(&f.p, w).(gpu.Gl_Target).window)
	drain(f)
	return true
}

@(private = "file")
fixture_close :: proc(f: ^Fixture) {
	platform.destroy(&f.p)
	delete(f.out)
	sync.mutex_unlock(&one_platform_at_a_time)
}

@(private = "file")
drain :: proc(f: ^Fixture) {
	clear(&f.out)
	platform.pump(&f.p, 0, nil, &f.out)
}

@(private = "file")
push :: proc(event: sdl.Event) {
	event := event
	_ = sdl.PushEvent(&event)
}

@(private = "file")
shown :: proc(f: ^Fixture) -> bool {
	return .HIDDEN not_in sdl.GetWindowFlags(f.window)
}

@(test)
a_hidden_window_opens_at_its_logical_size_and_is_never_shown :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	info := platform.window_info(&f.p, f.w)
	testing.expect_value(t, info.size, TEST_SIZE)
	testing.expect(t, info.scale > 0)
	platform.window_show(&f.p, f.w, activate = true)
	drain(&f)
	testing.expect_value(t, shown(&f), false)
	testing.expect_value(t, platform.window_info(&f.p, f.w).visible, false)
}

// A press on the maximize button of a custom title bar and the release over it
// maximize the window to its display's usable area; the next click restores
// the size it had. The window is never shown.
@(test)
a_hidden_window_maximizes_restores_and_minimizes_through_its_caption_buttons :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t, chrome = .Custom) {return}
	defer fixture_close(&f)
	out: ui.Window_Out
	out.regions[0] = {rect = {{160, 0}, {200, 32}}, zone = .Maximize}
	out.regions[1] = {rect = {{0, 0}, {256, 32}}, zone = .Caption}
	out.region_count = 2
	platform.window_publish(&f.p, f.w, &out)
	click := proc(f: ^Fixture, x, y: f32) {
		id := sdl.GetWindowID(f.window)
		scale := platform.window_info(&f.p, f.w).scale
		w, pixel_w: i32
		_ = sdl.GetWindowSize(f.window, &w, nil)
		_ = sdl.GetWindowSizeInPixels(f.window, &pixel_w, nil)
		to_window := scale * f32(w) / f32(pixel_w)
		for down in ([2]bool{true, false}) {
			e: sdl.Event
			e.button = {type = .MOUSE_BUTTON_DOWN if down else .MOUSE_BUTTON_UP, windowID = id, button = 1, down = down, x = x * to_window, y = y * to_window}
			push(e)
		}
		drain(f)
	}

	click(&f, 180, 16)
	maximized := platform.window_info(&f.p, f.w)
	testing.expect_value(t, maximized.maximized, true)
	testing.expect(t, maximized.size.x > TEST_SIZE.x && maximized.size.y > TEST_SIZE.y, "the maximized window is larger than the one it was")
	testing.expect_value(t, shown(&f), false)
	resized := false
	for e in f.out {
		if we, ok := e.event.(ui.Window_Event); ok && we.kind == .Resized {resized = true}
	}
	testing.expect(t, resized, "the maximize reported a resize")

	click(&f, 180, 16)
	restored := platform.window_info(&f.p, f.w)
	testing.expect_value(t, restored.maximized, false)
	testing.expect_value(t, restored.size, TEST_SIZE)

	platform.window_act(&f.p, f.w, ui.Minimize_Window{})
	testing.expect_value(t, platform.window_info(&f.p, f.w).occluded, true)
	testing.expect_value(t, shown(&f), false)
}

// A pump with no timeout returns when another thread calls wake.
@(test)
wake_from_another_thread_ends_a_pump_that_waits_forever :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	waker := thread.create_and_start_with_poly_data(&f.p, proc(p: ^platform.Platform) {
		time.sleep(50 * time.Millisecond)
		platform.wake(p)
	})
	defer thread.destroy(waker)
	start := time.tick_now()
	platform.pump(&f.p, -1, nil, &f.out)
	waited := time.tick_since(start)
	thread.join(waker)
	testing.expectf(t, waited >= 40 * time.Millisecond && waited < 2 * time.Second, "pump returned after %v", waited)
}

// SDL sends a key press and then the text it typed as two events. They become
// one Key_Event that carries its text, and text with no press before it is a
// Text_Event.
@(test)
a_key_press_carries_the_text_it_types :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	e: sdl.Event
	e.key = {type = .KEY_DOWN, windowID = id, scancode = .X, key = 'x', down = true}
	push(e)
	e = {}
	e.text = {type = .TEXT_INPUT, windowID = id, text = "x"}
	push(e)
	e = {}
	e.key = {type = .KEY_UP, windowID = id, scancode = .X, key = 'x'}
	push(e)
	e = {}
	e.text = {type = .TEXT_INPUT, windowID = id, text = "é"}
	push(e)
	drain(&f)

	events: [dynamic]ui.Event
	defer delete(events)
	for out in f.out {
		#partial switch _ in out.event {
		case ui.Key_Event, ui.Text_Event:
			append(&events, out.event)
		}
	}
	if !testing.expect_value(t, len(events), 3) {return}
	press := events[0].(ui.Key_Event)
	testing.expect_value(t, press.key, ui.Key.X)
	testing.expect_value(t, press.down, true)
	testing.expect_value(t, press.text, "x")
	release := events[1].(ui.Key_Event)
	testing.expect_value(t, release.down, false)
	testing.expect_value(t, release.text, "")
	testing.expect_value(t, events[2].(ui.Text_Event).text, "é")
}

// A refresh request is not answered when it is made, and a pump that waits for
// nothing else returns once it is, within one period of a 30 to 240 Hz display.
@(test)
a_refresh_request_is_answered_at_the_next_tick :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	signal := platform.window_refresh(&f.p, f.w)
	testing.expect(t, signal != nil)
	testing.expect_value(t, platform.window_refreshed(&f.p, f.w), false)
	start := time.tick_now()
	for !platform.window_refreshed(&f.p, f.w) && time.tick_since(start) < time.Second {
		platform.pump(&f.p, -1, {signal}, &f.out)
	}
	waited := time.tick_since(start)
	testing.expect_value(t, platform.window_refreshed(&f.p, f.w), true)
	testing.expectf(t, waited < 40 * time.Millisecond, "answered after %v", waited)
}

// The window's GL target draws a frame and the capture reads it back.
@(test)
a_window_surface_draws_and_captures_a_frame :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	device, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(device)
	info := platform.window_info(&f.p, f.w)
	size := draw.to_target(info.size, info.scale)
	size_px := [2]i32{i32(size.x + 0.5), i32(size.y + 0.5)}
	surface, surface_err := gpu.surface_create(device, platform.surface_target(&f.p, f.w), size_px)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	defer gpu.surface_destroy(device, surface)
	testing.expect_value(t, gpu.surface_presentation(device, surface), gpu.Presentation.Window)

	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, size_px, draw.hex(0x204060FF))
	draw.push(&list, draw.rect_instance({{0, 0}, {8, 8}}, draw.hex(0xFF8000FF)))
	testing.expect_value(t, gpu.render(device, surface, &list), gpu.Status.Ok)
	img, err := gpu.capture(device, surface)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	testing.expect_value(t, [2]int{img.width, img.height}, [2]int{int(size_px.x), int(size_px.y)})
	at := proc(img: ^image.Image, x, y: int) -> [4]u8 {
		i := (y * img.width + x) * 4
		return {img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
	}
	testing.expect_value(t, at(&img, 3, 3), [4]u8{0xFF, 0x80, 0x00, 0xFF})
	testing.expect_value(t, at(&img, img.width - 1, img.height - 1), [4]u8{0x20, 0x40, 0x60, 0xFF})
}

// Text input is on only while the published state says a text field has focus.
@(test)
text_input_follows_the_published_ime_state :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	testing.expect_value(t, sdl.TextInputActive(f.window), false)
	out: ui.Window_Out
	out.ime = {active = true, caret = {{40, 8}, {41, 26}}}
	platform.window_publish(&f.p, f.w, &out)
	testing.expect_value(t, sdl.TextInputActive(f.window), true)
	out.ime = {}
	platform.window_publish(&f.p, f.w, &out)
	testing.expect_value(t, sdl.TextInputActive(f.window), false)
}

// An input method's editing text is a composition with its caret as a byte
// offset, the text it then sends is the commit, and an empty editing text
// while composing cancels.
@(test)
a_composition_its_commit_and_a_cancel_become_ime_events :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	id := sdl.GetWindowID(f.window)
	edit :: proc(id: sdl.WindowID, text: cstring, start: i32) {
		e: sdl.Event
		e.edit = {type = .TEXT_EDITING, windowID = id, text = text, start = start, length = 0}
		push(e)
	}
	edit(id, "にほ", 1)
	e: sdl.Event
	e.text = {type = .TEXT_INPUT, windowID = id, text = "日本"}
	push(e)
	edit(id, "か", 1)
	edit(id, "", 0)
	drain(&f)

	got: [dynamic]ui.Ime_Event
	defer delete(got)
	for out in f.out {
		if ime, ok := out.event.(ui.Ime_Event); ok {append(&got, ime)}
	}
	want := []ui.Ime_Event{{kind = .Compose, text = "にほ", caret = 3}, {kind = .Commit, text = "日本"}, {kind = .Compose, text = "か", caret = 3}, {kind = .Cancel}}
	if !testing.expect_value(t, len(got), len(want)) {return}
	for w, i in want {
		testing.expect_value(t, got[i].kind, w.kind)
		testing.expect_value(t, got[i].text, w.text)
		testing.expect_value(t, got[i].caret, w.caret)
	}
}

// The rule written on ui.Key, on the layout tools/linux/headless.sh gave the
// X11 server through ODGX_XKB_LAYOUT: a key is named by what it types, and a
// key that types no Latin letter by its US legend.
@(test)
keys_are_named_by_the_active_layout :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	layout, _ := os.lookup_env("ODGX_XKB_LAYOUT", context.temp_allocator)
	if sdl.GetCurrentVideoDriver() != "x11" {layout = ""}
	positions := [3]sdl.Scancode{.Q, .Y, .Z}
	want: [3]ui.Key
	switch layout {
	case "", "us", "ru":
		want = {.Q, .Y, .Z}
	case "de":
		want = {.Q, .Z, .Y}
	case "fr":
		want = {.A, .Y, .W}
	case:
		log.infof("skipped: no expectation for the layout %q", layout)
		return
	}
	id := sdl.GetWindowID(f.window)
	for scancode in positions {
		e: sdl.Event
		e.key = {type = .KEY_DOWN, windowID = id, scancode = scancode, down = true}
		push(e)
	}
	drain(&f)
	got: [dynamic]ui.Key
	defer delete(got)
	for out in f.out {
		if key, ok := out.event.(ui.Key_Event); ok {append(&got, key.key)}
	}
	testing.expectf(t, slice.equal(got[:], want[:]), "layout %q: the keys at Q, Y, Z are %v, want %v", layout, got[:], want)
}
