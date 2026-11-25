#+private
package platform

// SDL3 events to ui.Event. A key press is named by the rule written on ui.Key,
// and the text event SDL sends right after a key press joins that press as its
// Key_Event.text. Text with no press before it is a Text_Event, or an input
// method's commit when a composition is showing.
//
// An event is translated as it was when it happened, not as things are when
// the pump drains it: it goes to the window its own record names, its
// modifiers are those of Sdl.mods at its place in the queue, and a pinch,
// which carries no position, is at the window's pointer as the events before
// it left it.

import "base:runtime"
import "core:math"
import "core:strings"
import sdl "vendor:sdl3"
import "odgx:ui"

// A wheel notch scrolls three lines of 20 logical pixels, as Windows does by
// default. SDL3 reports no system setting for it.
WHEEL_STEP :: 3 * 20

// The SDL event most recently translated into a key press, so the text event
// that follows it can join it. Its index in the pump's out, or -1.
last_key_event := -1

translate :: proc(p: ^Platform, b: ^Sdl, event: ^sdl.Event, out: ^[dynamic]Event_Out, event_allocator: runtime.Allocator) {
	key_event := last_key_event
	last_key_event = -1
	if u32(event.type) == b.wake_type {return}

	#partial switch event.type {
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED, .WINDOW_EXPOSED, .WINDOW_MINIMIZED, .WINDOW_MAXIMIZED, .WINDOW_RESTORED, .WINDOW_FOCUS_GAINED, .WINDOW_FOCUS_LOST, .WINDOW_CLOSE_REQUESTED, .WINDOW_MOUSE_LEAVE:
		w := window_of(p, b, event.window.windowID)
		if w == 0 {return}
		window_event(p, b, w, event.type, out)
	case .MOUSE_MOTION:
		w := window_of(p, b, event.motion.windowID)
		if w == 0 {return}
		pos := to_logical(&b.windows[w - 1], event.motion.x, event.motion.y)
		b.windows[w - 1].pointer = pos
		append(out, Event_Out{w, ui.Pointer_Event{kind = .Move, pos = pos, mods = b.mods, time_ns = event_time(event)}})
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		w := window_of(p, b, event.button.windowID)
		if w == 0 {return}
		button, known := mouse_button(event.button.button)
		if !known {return}
		win := &b.windows[w - 1]
		pos := to_logical(win, event.button.x, event.button.y)
		win.pointer = pos
		down := event.type == .MOUSE_BUTTON_DOWN
		append(out, Event_Out{w, ui.Pointer_Event{kind = .Down if down else .Up, pos = pos, button = button, mods = b.mods, time_ns = event_time(event)}})
		if button == .Left && win.chrome == .Custom {
			zone := zone_at(&win.state.published, pos)
			if down {
				win.caption_press = zone if zone in CAPTION_BUTTONS else .Client
			} else {
				pressed := win.caption_press
				win.caption_press = .Client
				if pressed != .Client && zone == pressed {caption_button_clicked(p, w, pressed)}
			}
		}
	case .MOUSE_WHEEL:
		w := window_of(p, b, event.wheel.windowID)
		if w == 0 {return}
		pos := to_logical(&b.windows[w - 1], event.wheel.mouse_x, event.wheel.mouse_y)
		b.windows[w - 1].pointer = pos
		x, y := event.wheel.x, event.wheel.y
		append(out, Event_Out{w, ui.Scroll_Event{pos = pos, delta = {x * WHEEL_STEP, -y * WHEEL_STEP}, precise = x != math.trunc(x) || y != math.trunc(y), mods = b.mods}})
	case .PINCH_UPDATE:
		w := window_of(p, b, event.pinch.windowID)
		if w == 0 || event.pinch.scale <= 0 {return}
		append(out, Event_Out{w, ui.Pinch_Event{pos = b.windows[w - 1].pointer, delta_log2 = math.log2(event.pinch.scale)}})
	case .KEY_DOWN, .KEY_UP:
		w := window_of(p, b, event.key.windowID)
		if w == 0 {return}
		key := key_from_scancode(event.key.scancode)
		down := event.type == .KEY_DOWN
		b.mods = mods_of(event.key.mod)
		append(out, Event_Out{w, ui.Key_Event{key = key, mods = b.mods, down = down, repeat = event.key.repeat, time_ns = event_time(event)}})
		if down {last_key_event = len(out) - 1}
	case .TEXT_INPUT:
		w := window_of(p, b, event.text.windowID)
		if w == 0 {return}
		text := typed_text(string(event.text.text), event_allocator)
		if text == "" {return}
		win := &b.windows[w - 1]
		if win.composing {
			win.composing = false
			append(out, Event_Out{w, ui.Ime_Event{kind = .Commit, text = text}})
			return
		}
		if key_event >= 0 && out[key_event].window == w {
			if press, is_key := &out[key_event].event.(ui.Key_Event); is_key && press.text == "" {
				press.text = text
				return
			}
		}
		append(out, Event_Out{w, ui.Text_Event{text = text}})
	case .TEXT_EDITING:
		w := window_of(p, b, event.edit.windowID)
		if w == 0 {return}
		win := &b.windows[w - 1]
		text := string(event.edit.text)
		if text == "" {
			if win.composing {
				win.composing = false
				append(out, Event_Out{w, ui.Ime_Event{kind = .Cancel}})
			}
			return
		}
		win.composing = true
		caret := len(text)
		if event.edit.start >= 0 {caret = byte_offset(text, int(event.edit.start))}
		append(out, Event_Out{w, ui.Ime_Event{kind = .Compose, text = strings.clone(text, event_allocator), caret = caret}})
	}
}

@(rodata)
CAPTION_BUTTONS := bit_set[ui.Hit_Zone]{.Minimize, .Maximize, .Close}

window_event :: proc(p: ^Platform, b: ^Sdl, w: Window, type: sdl.EventType, out: ^[dynamic]Event_Out) {
	win := &b.windows[w - 1]
	state := &p.windows[w - 1]
	emit :: proc(out: ^[dynamic]Event_Out, w: Window, kind: ui.Window_Event_Kind) {
		append(out, Event_Out{w, ui.Window_Event{kind = kind}})
	}
	#partial switch type {
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED:
		// A hidden window keeps the size its emulated maximize gave it: SDL may
		// not apply a size to a window that is not mapped.
		if !p.desc.hidden {read_size(win)}
		emit(out, w, .Resized)
	case .WINDOW_DISPLAY_SCALE_CHANGED:
		read_size(win)
		emit(out, w, .Scale_Changed)
	case .WINDOW_EXPOSED:
		emit(out, w, .Exposed)
	case .WINDOW_MINIMIZED:
		win.minimized = true
		state.info.occluded = true
	case .WINDOW_MAXIMIZED:
		state.info.maximized = true
		win.minimized, state.info.occluded = false, false
	case .WINDOW_RESTORED:
		state.info.maximized = false
		win.minimized, state.info.occluded = false, false
	case .WINDOW_FOCUS_GAINED:
		// Keys may have changed while another program had the keyboard.
		b.mods = mods_of(sdl.GetModState())
		state.info.active = true
		emit(out, w, .Focus_Gained)
	case .WINDOW_FOCUS_LOST:
		state.info.active = false
		// The releases of keys held now go to the window that gains focus.
		append(out, Event_Out{w, ui.Key_Event{time_ns = _now_ns_impl()}})
		emit(out, w, .Focus_Lost)
	case .WINDOW_CLOSE_REQUESTED:
		emit(out, w, .Close_Requested)
	case .WINDOW_MOUSE_LEAVE:
		append(out, Event_Out{w, ui.Pointer_Event{kind = .Leave, pos = win.pointer, mods = b.mods, time_ns = _now_ns_impl()}})
	}
}

// Text input is on while a text field has focus, as the published IME state
// says. Then a key press carries what it types and an input method composes;
// otherwise every key reaches the UI as a key, as on Windows, where the input
// method is off while no field has focus. Only a focused field reads the text
// a press carries.
start_text_input :: proc(win: ^Sdl_Window, on: bool) {
	window := (^sdl.Window)(win.state.native)
	if on && !win.text_input {
		win.text_input = sdl.StartTextInput(window)
	} else if !on && win.text_input {
		_ = sdl.StopTextInput(window)
		win.text_input = false
	}
}

// SDL stamps events in nanoseconds on its own clock, which is CLOCK_MONOTONIC
// counted from SDL_Init; now_ns is the same clock from boot. The event's age
// is what carries over.
event_time :: proc(event: ^sdl.Event) -> i64 {
	age := i64(sdl.GetTicksNS()) - i64(event.common.timestamp)
	return _now_ns_impl() - max(age, 0)
}

mouse_button :: proc(button: u8) -> (ui.Mouse_Button, bool) {
	switch button {
	case 1:
		return .Left, true
	case 2:
		return .Middle, true
	case 3:
		return .Right, true
	case 4:
		return .Back, true
	case 5:
		return .Forward, true
	}
	return .Left, false
}

mods_of :: proc(mod: sdl.Keymod) -> ui.Mods {
	mods: ui.Mods
	if mod & {.LCTRL, .RCTRL} != {} {mods += {.Ctrl}}
	if mod & {.LSHIFT, .RSHIFT} != {} {mods += {.Shift}}
	if mod & {.LALT, .RALT} != {} {mods += {.Alt}}
	if mod & {.LGUI, .RGUI} != {} {mods += {.Super}}
	return mods
}

// The UTF-8 text without control characters, in the event allocator.
typed_text :: proc(text: string, allocator: runtime.Allocator) -> string {
	builder := strings.builder_make(0, len(text), allocator)
	for c in text {
		if c < 0x20 || (c >= 0x7F && c < 0xA0) {continue}
		strings.write_rune(&builder, c)
	}
	return strings.to_string(builder)
}

// The byte offset of the `chars`-th code point of `text`, or its length.
byte_offset :: proc(text: string, chars: int) -> int {
	count := 0
	for _, offset in text {
		if count == chars {return offset}
		count += 1
	}
	return len(text)
}

// The rule written on ui.Key: what the key types on the active layout,
// unshifted, when ui.Key names that character; else the US legend at the key's
// position. SDL's scancodes are USB usage codes, which name positions on a US
// keyboard.
key_from_scancode :: proc(scancode: sdl.Scancode) -> ui.Key {
	code := int(scancode)
	if code < len(FIXED_KEYS) {
		if key := FIXED_KEYS[code]; key != .None {return key}
	}
	typed := sdl.GetKeyFromScancode(scancode, sdl.KMOD_NONE, false)
	if typed < 0x80 {
		if key := key_from_char(rune(typed)); key != .None {return key}
	}
	return US_KEYS[code] if code < len(US_KEYS) else .None
}

// Keys that type nothing, by USB usage code: the same on every layout.
@(rodata)
FIXED_KEYS := [0x66]ui.Key {
	40 = .Enter, 41 = .Escape, 42 = .Backspace, 43 = .Tab, 44 = .Space,
	58 = .F1, 59 = .F2, 60 = .F3, 61 = .F4, 62 = .F5, 63 = .F6,
	64 = .F7, 65 = .F8, 66 = .F9, 67 = .F10, 68 = .F11, 69 = .F12,
	73 = .Insert, 74 = .Home, 75 = .Page_Up, 76 = .Delete, 77 = .End, 78 = .Page_Down,
	79 = .Right, 80 = .Left, 81 = .Down, 82 = .Up,
	88 = .Enter, // keypad Enter
	89 = .Num_1, 90 = .Num_2, 91 = .Num_3, 92 = .Num_4, 93 = .Num_5,
	94 = .Num_6, 95 = .Num_7, 96 = .Num_8, 97 = .Num_9, 98 = .Num_0,
	101 = .Menu,
}

// The US legend of each character key, by USB usage code.
@(rodata)
US_KEYS := [0x65]ui.Key {
	4 = .A, 5 = .B, 6 = .C, 7 = .D, 8 = .E, 9 = .F, 10 = .G, 11 = .H, 12 = .I,
	13 = .J, 14 = .K, 15 = .L, 16 = .M, 17 = .N, 18 = .O, 19 = .P, 20 = .Q,
	21 = .R, 22 = .S, 23 = .T, 24 = .U, 25 = .V, 26 = .W, 27 = .X, 28 = .Y, 29 = .Z,
	30 = .Num_1, 31 = .Num_2, 32 = .Num_3, 33 = .Num_4, 34 = .Num_5,
	35 = .Num_6, 36 = .Num_7, 37 = .Num_8, 38 = .Num_9, 39 = .Num_0,
	45 = .Minus, 46 = .Equal, 47 = .Left_Bracket, 48 = .Right_Bracket, 49 = .Backslash,
	50 = .Backslash, // the ISO key left of Enter
	51 = .Semicolon, 52 = .Apostrophe, 53 = .Grave, 54 = .Comma, 55 = .Period, 56 = .Slash,
	100 = .Backslash, // the ISO key right of left Shift
}

key_from_char :: proc(c: rune) -> ui.Key {
	switch c {
	case 'a' ..= 'z':
		return ui.Key(u16(ui.Key.A) + u16(c - 'a'))
	case 'A' ..= 'Z':
		return ui.Key(u16(ui.Key.A) + u16(c - 'A'))
	case '0' ..= '9':
		return ui.Key(u16(ui.Key.Num_0) + u16(c - '0'))
	case '-':
		return .Minus
	case '=':
		return .Equal
	case '[':
		return .Left_Bracket
	case ']':
		return .Right_Bracket
	case '\\':
		return .Backslash
	case ';':
		return .Semicolon
	case '\'':
		return .Apostrophe
	case ',':
		return .Comma
	case '.':
		return .Period
	case '/':
		return .Slash
	case '`':
		return .Grave
	}
	return .None
}
