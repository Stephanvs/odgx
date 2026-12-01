#+private
package platform

import "core:strings"
import win32 "core:sys/windows"
import "core:unicode/utf8"
import "odgx:draw"
import "odgx:ui"

// UTF-16 units one key press may type: a dead key and the letter after it, or
// a surrogate pair, fit with room to spare.
MAX_TYPED_UNITS :: 8

// The longest composition read from an input method, in UTF-16 units. A
// longer one is cut at this length.
MAX_COMPOSITION_UNITS :: 512

// How far one line of a wheel notch scrolls, in logical pixels.
WHEEL_LINE :: 20
WHEEL_PAGESCROLL :: max(u32)

// Keys that type nothing, or that every layout names the same way, by
// virtual-key code. A code missing here is named by what it types.
@(rodata)
FIXED_KEYS := [256]ui.Key {
	win32.VK_RETURN  = .Enter,
	win32.VK_ESCAPE  = .Escape,
	win32.VK_BACK    = .Backspace,
	win32.VK_TAB     = .Tab,
	win32.VK_SPACE   = .Space,
	win32.VK_DELETE  = .Delete,
	win32.VK_INSERT  = .Insert,
	win32.VK_LEFT    = .Left,
	win32.VK_RIGHT   = .Right,
	win32.VK_UP      = .Up,
	win32.VK_DOWN    = .Down,
	win32.VK_HOME    = .Home,
	win32.VK_END     = .End,
	win32.VK_PRIOR   = .Page_Up,
	win32.VK_NEXT    = .Page_Down,
	win32.VK_APPS    = .Menu,
	win32.VK_F1      = .F1,
	win32.VK_F2      = .F2,
	win32.VK_F3      = .F3,
	win32.VK_F4      = .F4,
	win32.VK_F5      = .F5,
	win32.VK_F6      = .F6,
	win32.VK_F7      = .F7,
	win32.VK_F8      = .F8,
	win32.VK_F9      = .F9,
	win32.VK_F10     = .F10,
	win32.VK_F11     = .F11,
	win32.VK_F12     = .F12,
	win32.VK_NUMPAD0 = .Num_0,
	win32.VK_NUMPAD1 = .Num_1,
	win32.VK_NUMPAD2 = .Num_2,
	win32.VK_NUMPAD3 = .Num_3,
	win32.VK_NUMPAD4 = .Num_4,
	win32.VK_NUMPAD5 = .Num_5,
	win32.VK_NUMPAD6 = .Num_6,
	win32.VK_NUMPAD7 = .Num_7,
	win32.VK_NUMPAD8 = .Num_8,
	win32.VK_NUMPAD9 = .Num_9,
}

// The US legend of each character key, by its scan code (set 1, not extended).
@(rodata)
US_KEYS_BY_SCAN := [0x57]ui.Key {
	0x02 = .Num_1, 0x03 = .Num_2, 0x04 = .Num_3, 0x05 = .Num_4, 0x06 = .Num_5,
	0x07 = .Num_6, 0x08 = .Num_7, 0x09 = .Num_8, 0x0A = .Num_9, 0x0B = .Num_0,
	0x0C = .Minus, 0x0D = .Equal,
	0x10 = .Q, 0x11 = .W, 0x12 = .E, 0x13 = .R, 0x14 = .T,
	0x15 = .Y, 0x16 = .U, 0x17 = .I, 0x18 = .O, 0x19 = .P,
	0x1A = .Left_Bracket, 0x1B = .Right_Bracket,
	0x1E = .A, 0x1F = .S, 0x20 = .D, 0x21 = .F, 0x22 = .G,
	0x23 = .H, 0x24 = .J, 0x25 = .K, 0x26 = .L,
	0x27 = .Semicolon, 0x28 = .Apostrophe, 0x29 = .Grave, 0x2B = .Backslash,
	0x2C = .Z, 0x2D = .X, 0x2E = .C, 0x2F = .V, 0x30 = .B, 0x31 = .N, 0x32 = .M,
	0x33 = .Comma, 0x34 = .Period, 0x35 = .Slash,
	0x56 = .Backslash,
}

// The rule written on ui.Key: what the key types on the active layout,
// unshifted, when ui.Key names that character; else the US legend at the key's
// position.
key_from_message :: proc(wparam: win32.WPARAM, lparam: win32.LPARAM) -> ui.Key {
	vk := u32(wparam) & 0xFF
	if key := FIXED_KEYS[vk]; key != .None {return key}
	// The top bit marks a dead key; the character is still the one it types.
	typed := rune(win32.MapVirtualKeyW(vk, win32.MAPVK_VK_TO_CHAR) & 0x7FFF_FFFF)
	if key := key_from_char(typed); key != .None {return key}
	scan := (u32(lparam) >> 16) & 0xFF
	extended := lparam & (1 << 24) != 0
	return US_KEYS_BY_SCAN[scan] if !extended && scan < len(US_KEYS_BY_SCAN) else .None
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

// The modifiers as the thread's key state has them for the message being handled.
key_mods :: proc() -> ui.Mods {
	mods: ui.Mods
	if win32.GetKeyState(win32.VK_CONTROL) < 0 {mods += {.Ctrl}}
	if win32.GetKeyState(win32.VK_SHIFT) < 0 {mods += {.Shift}}
	if win32.GetKeyState(win32.VK_MENU) < 0 {mods += {.Alt}}
	if win32.GetKeyState(win32.VK_LWIN) < 0 || win32.GetKeyState(win32.VK_RWIN) < 0 {mods += {.Super}}
	return mods
}

// A mouse message carries Ctrl and Shift itself. A touchpad pinch sets
// MK_CONTROL, so this is where it becomes a scroll with Ctrl held.
pointer_mods :: proc(wparam: win32.WPARAM) -> ui.Mods {
	mods := key_mods() - {.Ctrl, .Shift}
	if wparam & win32.MK_CONTROL != 0 {mods += {.Ctrl}}
	if wparam & win32.MK_SHIFT != 0 {mods += {.Shift}}
	return mods
}

// UTF-16 to UTF-8, without control characters and without an unpaired surrogate.
typed_string :: proc(units: []u16, b: ^Win32) -> string {
	bytes: [MAX_TYPED_UNITS * 4]u8
	n := 0
	for i := 0; i < len(units); i += 1 {
		c := rune(units[i])
		if c >= 0xD800 && c < 0xDC00 && i + 1 < len(units) && units[i + 1] >= 0xDC00 && units[i + 1] < 0xE000 {
			c = 0x10000 + (c - 0xD800) << 10 + (rune(units[i + 1]) - 0xDC00)
			i += 1
		}
		if c < 0x20 || (c >= 0x7F && c < 0xA0) || (c >= 0xD800 && c < 0xE000) {continue}
		encoded, size := utf8.encode_rune(c)
		if n + size > len(bytes) {break}
		copy(bytes[n:], encoded[:size])
		n += size
	}
	if n == 0 {return ""}
	return strings.clone(string(bytes[:n]), text_allocator(b))
}

// Takes the characters TranslateMessage queued for the key press being handled,
// so the press carries them. TranslateMessage gives them the press's own
// lParam, and they lead the queued characters, because posted messages are
// read before the next input. A character with another lParam came from
// elsewhere: it stays queued and arrives as its own Text_Event. A dead key
// queues WM_DEADCHAR, which types nothing. WM_SYSCHAR (an Alt mnemonic) stays
// queued for DefWindowProc.
typed_text :: proc(b: ^Win32, hwnd: win32.HWND, lparam: win32.LPARAM) -> string {
	units: [MAX_TYPED_UNITS]u16
	n := 0
	msg: win32.MSG
	for _ in 0 ..< MAX_TYPED_UNITS {
		if !win32.PeekMessageW(&msg, hwnd, win32.WM_CHAR, win32.WM_DEADCHAR, win32.PM_NOREMOVE) || msg.lParam != lparam {break}
		win32.PeekMessageW(&msg, hwnd, win32.WM_CHAR, win32.WM_DEADCHAR, win32.PM_REMOVE)
		if msg.message == win32.WM_CHAR {
			units[n] = u16(msg.wParam)
			n += 1
		}
	}
	return typed_string(units[:n], b)
}

// Emits `event` once for each press a key or character message stands for:
// Windows merges repeats the program has not read yet into one message and
// counts them in the low word of lParam. Every press after the first is a
// repeat. Each copy owns its text, because an event held for the next pump is
// freed on its own.
emit_presses :: proc(b: ^Win32, w: Window, event: ui.Event, lparam: win32.LPARAM) {
	emit_input(b, w, event)
	for _ in 1 ..< int(lparam & 0xFFFF) {
		again := event
		#partial switch &e in again {
		case ui.Key_Event:
			e.repeat = true
		}
		if text := event_text(&again); text != nil && text^ != "" {text^ = strings.clone(text^, text_allocator(b))}
		emit_input(b, w, again)
	}
}

// One string of the input method's composition (GCS_COMPSTR, GCS_RESULTSTR)
// as UTF-8, and the byte offset of its caret.
composition_string :: proc(b: ^Win32, himc: HIMC, index: u32) -> (text: string, caret: int) {
	units: [MAX_COMPOSITION_UNITS]u16
	bytes := ImmGetCompositionStringW(himc, index, &units[0], size_of(units))
	if bytes <= 0 {return "", 0}
	n := int(bytes) / 2
	text, _ = win32.utf16_to_utf8(units[:n], text_allocator(b))
	caret = len(text)
	if index == GCS_COMPSTR {
		// GCS_CURSORPOS is not a string: the call returns the caret in UTF-16 units.
		at := int(ImmGetCompositionStringW(himc, GCS_CURSORPOS, nil, 0))
		if at >= 0 && at < n {caret = utf8_offset(units[:n], at)}
	}
	return text, caret
}

// The UTF-8 length of the first `index` UTF-16 units.
utf8_offset :: proc(units: []u16, index: int) -> int {
	offset := 0
	for i := 0; i < index; i += 1 {
		c := rune(units[i])
		if c >= 0xD800 && c < 0xDC00 && i + 1 < len(units) {
			offset += 4
			i += 1
		} else {
			offset += utf8.rune_size(c)
		}
	}
	return offset
}

Button_Change :: struct {
	button: ui.Mouse_Button,
	down:   bool,
}

button_change :: proc(msg: win32.UINT, wparam: win32.WPARAM) -> (change: Button_Change, ok: bool) {
	switch msg {
	case win32.WM_LBUTTONDOWN:
		return {.Left, true}, true
	case win32.WM_LBUTTONUP:
		return {.Left, false}, true
	case win32.WM_RBUTTONDOWN:
		return {.Right, true}, true
	case win32.WM_RBUTTONUP:
		return {.Right, false}, true
	case win32.WM_MBUTTONDOWN:
		return {.Middle, true}, true
	case win32.WM_MBUTTONUP:
		return {.Middle, false}, true
	case win32.WM_XBUTTONDOWN, win32.WM_XBUTTONUP:
		button: ui.Mouse_Button = .Back if win32.GET_XBUTTON_WPARAM(wparam) == win32.XBUTTON1 else .Forward
		return {button, msg == win32.WM_XBUTTONDOWN}, true
	}
	return {}, false
}

client_point :: proc(lparam: win32.LPARAM, scale: f32) -> ui.Logical {
	return draw.to_logical({f32(win32.GET_X_LPARAM(lparam)), f32(win32.GET_Y_LPARAM(lparam))}, scale)
}

// For the messages that report the pointer in screen coordinates.
screen_point :: proc(hwnd: win32.HWND, lparam: win32.LPARAM, scale: f32) -> ui.Logical {
	point := win32.POINT{win32.GET_X_LPARAM(lparam), win32.GET_Y_LPARAM(lparam)}
	win32.ScreenToClient(hwnd, &point)
	return draw.to_logical({f32(point.x), f32(point.y)}, scale)
}

// One wheel notch, in logical pixels along the axis the setting covers.
wheel_step :: proc(setting: u32, page: f32) -> f32 {
	return page if setting == WHEEL_PAGESCROLL else f32(setting) * WHEEL_LINE
}

track_leave :: proc(hwnd: win32.HWND, win: ^Win32_Window, area: Tracking) {
	if area in win.tracking {return}
	track := win32.TRACKMOUSEEVENT {
		cbSize    = size_of(win32.TRACKMOUSEEVENT),
		dwFlags   = win32.TME_LEAVE | (win32.TME_NONCLIENT if area == .Non_Client else 0),
		hwndTrack = hwnd,
	}
	if win32.TrackMouseEvent(&track) {win.tracking = {area}}
}

// Whether the pointer is over this window's client area right now. With the
// custom frame that includes the title bar and its buttons.
cursor_in_client :: proc(hwnd: win32.HWND) -> bool {
	cursor: win32.POINT
	if !win32.GetCursorPos(&cursor) || win32.WindowFromPoint(cursor) != hwnd {return false}
	win32.ScreenToClient(hwnd, &cursor)
	client: win32.RECT
	win32.GetClientRect(hwnd, &client)
	return cursor.x >= client.left && cursor.y >= client.top && cursor.x < client.right && cursor.y < client.bottom
}

pointer_moved :: proc(b: ^Win32, w: Window, win: ^Win32_Window, pos: ui.Logical, mods: ui.Mods) {
	win.pointer = pos
	win.pointer_inside = true
	emit_input(b, w, ui.Pointer_Event{kind = .Move, pos = pos, mods = mods, time_ns = _now_ns_impl()})
}

pointer_left :: proc(b: ^Win32, w: Window, win: ^Win32_Window) {
	if !win.pointer_inside {return}
	win.pointer_inside = false
	emit_input(b, w, ui.Pointer_Event{kind = .Leave, pos = win.pointer, mods = key_mods(), time_ns = _now_ns_impl()})
}

// Every button still held is cancelled where the pointer was last seen: the
// window lost the capture, so their releases will never arrive. A cancel is
// not a release, so it clicks nothing and drops no drag.
release_held :: proc(b: ^Win32, w: Window, win: ^Win32_Window) {
	for button in win.held {
		emit_input(b, w, ui.Pointer_Event{kind = .Cancel, pos = win.pointer, button = button, mods = key_mods(), time_ns = _now_ns_impl()})
	}
	win.held = {}
}

// Turns input messages into ui events. `handled` false sends the message on
// to the window procedure's own cases and DefWindowProc.
input_message :: proc(p: ^Platform, w: Window, hwnd: win32.HWND, msg: win32.UINT, wparam: win32.WPARAM, lparam: win32.LPARAM) -> (result: win32.LRESULT, handled: bool) {
	b := (^Win32)(p.backend)
	win := &b.windows[w - 1]
	scale := p.windows[w - 1].info.scale

	switch msg {
	case win32.WM_KEYDOWN, win32.WM_SYSKEYDOWN:
		// The input method owns this press.
		if wparam == win32.VK_PROCESSKEY {return 0, false}
		text := typed_text(b, hwnd, lparam)
		if wparam == win32.VK_PACKET {
			// Characters sent as keystrokes by an emoji picker or another program.
			if text != "" {emit_presses(b, w, ui.Text_Event{text = text}, lparam)}
			return 0, true
		}
		key := key_from_message(wparam, lparam)
		if key != .None || text != "" {
			repeat := lparam & (1 << 30) != 0
			emit_presses(b, w, ui.Key_Event{key = key, mods = key_mods(), down = true, repeat = repeat, text = text, time_ns = _now_ns_impl()}, lparam)
		}
		// Alt+F4 and Alt+Space still reach DefWindowProc.
		return 0, msg == win32.WM_KEYDOWN

	case win32.WM_KEYUP, win32.WM_SYSKEYUP:
		if wparam == win32.VK_PROCESSKEY {return 0, false}
		// ui.Key names no modifier, but the UI keeps the modifiers of the last
		// event it saw, so a modifier's release arrives as a release of key None.
		modifier := wparam == win32.VK_SHIFT || wparam == win32.VK_CONTROL || wparam == win32.VK_MENU || wparam == win32.VK_LWIN || wparam == win32.VK_RWIN
		if key := key_from_message(wparam, lparam); key != .None || modifier {
			emit_input(b, w, ui.Key_Event{key = key, mods = key_mods(), time_ns = _now_ns_impl()})
		}
		return 0, msg == win32.WM_KEYUP

	case win32.WM_CHAR:
		// No key press took this character: an Alt+numpad code, or a program
		// that posted it. A surrogate pair arrives as two messages.
		unit := u16(wparam)
		if unit >= 0xD800 && unit < 0xDC00 {
			win.high_surrogate = unit
			return 0, true
		}
		units := [2]u16{win.high_surrogate, unit}
		pair := units[:] if win.high_surrogate != 0 && unit >= 0xDC00 && unit < 0xE000 else units[1:]
		win.high_surrogate = 0
		if text := typed_string(pair, b); text != "" {emit_presses(b, w, ui.Text_Event{text = text}, lparam)}
		return 0, true

	case win32.WM_UNICHAR:
		if wparam == win32.UNICODE_NOCHAR {return 1, true}
		units: [2]u16
		n := 1
		if c := u32(wparam); c >= 0x10000 {
			units = {u16(0xD800 + (c - 0x10000) >> 10), u16(0xDC00 + (c - 0x10000) & 0x3FF)}
			n = 2
		} else {
			units[0] = u16(c)
		}
		if text := typed_string(units[:n], b); text != "" {emit_presses(b, w, ui.Text_Event{text = text}, lparam)}
		return 0, true

	case win32.WM_MOUSEMOVE:
		track_leave(hwnd, win, .Client)
		pointer_moved(b, w, win, client_point(lparam, scale), pointer_mods(wparam))
		return 0, true

	case win32.WM_LBUTTONDOWN, win32.WM_LBUTTONUP, win32.WM_RBUTTONDOWN, win32.WM_RBUTTONUP, win32.WM_MBUTTONDOWN, win32.WM_MBUTTONUP, win32.WM_XBUTTONDOWN, win32.WM_XBUTTONUP:
		change, _ := button_change(msg, wparam)
		pos := client_point(lparam, scale)
		win.pointer = pos
		if change.down {
			if win.held == {} {win32.SetCapture(hwnd)}
			win.held += {change.button}
		} else {
			win.held -= {change.button}
			// Cleared first, so the WM_CAPTURECHANGED this sends releases nothing.
			if win.held == {} {win32.ReleaseCapture()}
		}
		kind: ui.Pointer_Kind = .Down if change.down else .Up
		emit_input(b, w, ui.Pointer_Event{kind = kind, pos = pos, button = change.button, mods = pointer_mods(wparam), time_ns = _now_ns_impl()})
		// A caption button acts when the press that began on it ends on it.
		if !change.down && change.button == .Left && win.caption_press != .Client {
			pressed := win.caption_press
			win.caption_press = .Client
			if zone_at(&p.windows[w - 1].published, pos) == pressed {caption_button_clicked(p, w, pressed)}
		}
		// The X buttons report that they were handled by returning TRUE.
		return 1 if msg == win32.WM_XBUTTONDOWN || msg == win32.WM_XBUTTONUP else 0, true

	case win32.WM_CAPTURECHANGED:
		// Only a capture lost mid-press: the release that ends a press clears
		// `held` before it lets the capture go.
		if win32.HWND(uintptr(lparam)) != hwnd && win.held != {} {
			release_held(b, w, win)
			win.caption_press = .Client
		}
		return 0, true

	// With the custom frame, the caption and its buttons lie inside the client
	// area but Windows reports the pointer over them as non-client. The UI still
	// gets the pointer there, for hover and pressed looks.
	case win32.WM_NCMOUSEMOVE:
		pos := screen_point(hwnd, lparam, scale)
		if draw.rect_contains(ui.Rect{max = p.windows[w - 1].info.size}, pos) {
			track_leave(hwnd, win, .Non_Client)
			pointer_moved(b, w, win, pos, key_mods())
		}
		// DefWindowProc still sees the move: it shows the snap layouts over HTMAXBUTTON.
		return 0, false

	case win32.WM_NCLBUTTONDOWN, win32.WM_NCLBUTTONDBLCLK:
		zone: ui.Hit_Zone
		switch wparam {
		case win32.HTMINBUTTON:
			zone = .Minimize
		case win32.HTMAXBUTTON:
			zone = .Maximize
		case win32.HTCLOSE:
			zone = .Close
		}
		pos := screen_point(hwnd, lparam, scale)
		if zone == .Client || !draw.rect_contains(ui.Rect{max = p.windows[w - 1].info.size}, pos) {return 0, false}
		win.pointer = pos
		win.caption_press = zone
		if win.held == {} {win32.SetCapture(hwnd)}
		win.held += {.Left}
		emit_input(b, w, ui.Pointer_Event{kind = .Down, pos = pos, button = .Left, mods = key_mods(), time_ns = _now_ns_impl()})
		return 0, true

	case win32.WM_MOUSEWHEEL, win32.WM_MOUSEHWHEEL:
		wheel := i32(win32.GET_WHEEL_DELTA_WPARAM(wparam))
		notches := f32(wheel) / win32.WHEEL_DELTA
		page := p.windows[w - 1].info.size
		delta: ui.Logical
		if msg == win32.WM_MOUSEWHEEL {
			delta.y = -notches * wheel_step(b.wheel_lines, page.y)
		} else {
			delta.x = notches * wheel_step(b.wheel_chars, page.x)
		}
		event := ui.Scroll_Event {
			pos     = screen_point(hwnd, lparam, scale),
			delta   = delta,
			precise = wheel % win32.WHEEL_DELTA != 0,
			mods    = pointer_mods(wparam),
		}
		emit_input(b, w, event)
		return 0, true

	// The UI draws the composition inside the text field, so the input
	// method shows only its candidate list.
	case win32.WM_IME_SETCONTEXT:
		return win32.DefWindowProcW(hwnd, msg, wparam, lparam & ~win32.LPARAM(ISC_SHOWUICOMPOSITIONWINDOW)), true

	case win32.WM_IME_STARTCOMPOSITION:
		// Some input methods forget where they were placed between compositions.
		published := p.windows[w - 1].published.ime
		if published.active {place_ime_windows(hwnd, published.caret, scale)}
		return 0, true

	case win32.WM_IME_COMPOSITION:
		himc := ImmGetContext(hwnd)
		if himc == nil {return 0, false}
		defer ImmReleaseContext(hwnd, himc)
		flags := u32(lparam)
		// A Japanese input method reports a composition emptied this way.
		if flags == 0 {
			emit_input(b, w, ui.Ime_Event{kind = .Compose})
			return 0, true
		}
		if flags & GCS_RESULTSTR != 0 {
			text, _ := composition_string(b, himc, GCS_RESULTSTR)
			if text != "" {
				emit_input(b, w, ui.Ime_Event{kind = .Commit, text = text})
			} else if win.composing {
				emit_input(b, w, ui.Ime_Event{kind = .Cancel})
			}
			win.composing = false
		}
		// A caret moved inside an unchanged composition comes as GCS_CURSORPOS
		// alone. Compose carries the caret, so it is read the same way.
		if flags & (GCS_COMPSTR | GCS_CURSORPOS) != 0 {
			text, caret := composition_string(b, himc, GCS_COMPSTR)
			emit_input(b, w, ui.Ime_Event{kind = .Compose, text = text, caret = caret})
			win.composing = text != ""
		}
		// Handled here, DefWindowProc does not turn the result into WM_IME_CHAR
		// and then WM_CHAR, which would type it twice.
		return 0, flags & (GCS_RESULTSTR | GCS_COMPSTR | GCS_CURSORPOS) != 0

	case win32.WM_IME_ENDCOMPOSITION:
		if win.composing {
			emit_input(b, w, ui.Ime_Event{kind = .Cancel})
			win.composing = false
		}
		return 0, false

	case win32.WM_IME_CHAR:
		// The composition arrived as Ime_Event already.
		return 0, true

	case win32.WM_MOUSELEAVE, win32.WM_NCMOUSELEAVE:
		win.tracking -= {.Client if msg == win32.WM_MOUSELEAVE else .Non_Client}
		// Moving onto a caption button leaves the client area for the
		// non-client one while the pointer stays over the UI.
		if !cursor_in_client(hwnd) {pointer_left(b, w, win)}
		return 0, true
	}
	return 0, false
}
