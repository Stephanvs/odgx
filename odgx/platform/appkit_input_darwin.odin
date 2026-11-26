#+private
package platform

import "base:intrinsics"
import "core:math"
import "core:strings"
import NS "vendor:darwin/AppKit"
import ObjC "core:sys/darwin/ObjectiveC"
import "odgx:ui"

// What a wheel line scrolls, in logical pixels, for a wheel that sends lines.
SCROLL_LINE :: 20

// The text input client's one record, which its window's view owns. Every
// question AppKit asks is answered from it alone, so the answers agree at any
// moment, also right after a call and before the next frame. Ranges count
// UTF-16 units of the focused field's text as it shows, with the composition
// in place of the selection.
//
// Its inputs, and what each does to each field:
//   setMarkedText       starts or changes the composition (marked,
//                       marked_selection), or ends it when its text is empty,
//                       which leaves the selection as it was. Sends a Compose or
//                       a Cancel, so sent rises.
//   insertText          commits: the composition ends and the selection is an
//                       empty one after the text. Sends a Commit or a Text_Event,
//                       or inside interpretKeyEvents adds to typed for the
//                       press's Key_Event, so sent rises.
//   unmarkText          commits the composition as it stands, as insertText does.
//   a button press      on the view, during a composition: commits it as
//                       unmarkText does and then discards AppKit's marked
//                       text, before the press goes to the UI.
//   the seven queries   hasMarkedText, markedRange, selectedRange,
//                       firstRectForCharacterRange, validAttributesForMarkedText,
//                       attributedSubstringForProposedRange, and
//                       characterIndexForPoint change nothing.
//   a published frame   caret, always. Then by its case:
//     another field     it names another field, or none: the composition ends,
//                       AppKit's input context discards its marked text, and
//                       focused, field, and selection start again from the frame.
//                       A composition that began after the frame's handled_serial
//                       stays: the UI gives it to the frame's field, so focused,
//                       field, and selection start again from the frame around it.
//     a stale count     its handled_serial is below sent: it has not seen the
//                       record's last events, so its selection is older than the
//                       record's, which stands.
//     a current count   selection, unless the record or the frame shows a
//                       composition, whose selection is the caret inside it.
//   view_key_down       interpreting, typed, and taken, for the one press it
//                       interprets; setMarkedText and a commit set taken.
Text_Input :: struct {
	focused:          bool, // a text field has focus
	field:            ui.Id, // which one: Ime_State.field of the frame the record started from
	// The serial of the last text or composition event sent to the UI.
	sent:             u64,
	began:            u64, // the serial of the Compose that began the composition
	caret:            ui.Rect, // window space: where the candidate window goes
	selection:        [2]int, // lo <= hi; the composition, if any, starts at lo
	// The composition, in the platform's allocator; "" when there is none.
	marked:           string,
	marked_selection: [2]int, // lo <= hi, within marked: its caret or selection
	// Inside interpretKeyEvents for a key press: what insertText adds is the
	// text that press types.
	interpreting:     bool,
	typed:            strings.Builder,
	// The press began or ended a composition, so the input method took it.
	taken:            bool,
	// The input context is discarding its marked text. What an input method
	// commits meanwhile belongs to a composition the record already ended.
	discarding:       bool,
}

composing :: proc "contextless" (input: ^Text_Input) -> bool {
	return input.marked != ""
}

// The serial of a text or composition event about to be sent.
next_serial :: proc "contextless" (input: ^Text_Input) -> u64 {
	input.sent += 1
	return input.sent
}

// Frees what the record owns. The typing builder keeps the allocator it first
// grew with, so builder_destroy frees it there.
text_input_destroy :: proc(b: ^AppKit, input: ^Text_Input) {
	delete(input.marked, b.allocator)
	strings.builder_destroy(&input.typed)
	input^ = {}
}

// Each OdgxView method that turns AppKit input into ui events, by selector.
add_input_methods :: proc(cls: ObjC.Class) {
	method :: proc(cls: ObjC.Class, selector: ObjC.SEL, imp: rawptr, types: cstring) {
		ObjC.class_addMethod(cls, selector, ObjC.IMP(imp), types)
	}
	for selector in ([?]ObjC.SEL {
			intrinsics.objc_find_selector("mouseDown:"),
			intrinsics.objc_find_selector("mouseUp:"),
			intrinsics.objc_find_selector("rightMouseDown:"),
			intrinsics.objc_find_selector("rightMouseUp:"),
			intrinsics.objc_find_selector("otherMouseDown:"),
			intrinsics.objc_find_selector("otherMouseUp:"),
		}) {method(cls, selector, rawptr(view_button), "v@:@")}
	for selector in ([?]ObjC.SEL {
			intrinsics.objc_find_selector("mouseMoved:"),
			intrinsics.objc_find_selector("mouseDragged:"),
			intrinsics.objc_find_selector("rightMouseDragged:"),
			intrinsics.objc_find_selector("otherMouseDragged:"),
		}) {method(cls, selector, rawptr(view_moved), "v@:@")}
	method(cls, intrinsics.objc_find_selector("mouseEntered:"), rawptr(view_entered), "v@:@")
	method(cls, intrinsics.objc_find_selector("mouseExited:"), rawptr(view_exited), "v@:@")
	method(cls, intrinsics.objc_find_selector("scrollWheel:"), rawptr(view_scrolled), "v@:@")
	method(cls, intrinsics.objc_find_selector("magnifyWithEvent:"), rawptr(view_magnified), "v@:@")
	method(cls, intrinsics.objc_find_selector("keyDown:"), rawptr(view_key_down), "v@:@")
	method(cls, intrinsics.objc_find_selector("keyUp:"), rawptr(view_key_up), "v@:@")
	method(cls, intrinsics.objc_find_selector("flagsChanged:"), rawptr(view_flags_changed), "v@:@")

	// NSTextInputClient, answered from the window's Text_Input record.
	ObjC.class_addProtocol(cls, ObjC.objc_getProtocol("NSTextInputClient"))
	RANGE :: "{_NSRange=QQ}"
	RECT :: "{CGRect={CGPoint=dd}{CGSize=dd}}"
	method(cls, intrinsics.objc_find_selector("insertText:replacementRange:"), rawptr(input_insert_text), "v@:@" + RANGE)
	method(cls, intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:"), rawptr(input_set_marked_text), "v@:@" + RANGE + RANGE)
	method(cls, intrinsics.objc_find_selector("unmarkText"), rawptr(input_unmark_text), "v@:")
	method(cls, intrinsics.objc_find_selector("hasMarkedText"), rawptr(input_has_marked_text), "B@:")
	method(cls, intrinsics.objc_find_selector("markedRange"), rawptr(input_marked_range), RANGE + "@:")
	method(cls, intrinsics.objc_find_selector("selectedRange"), rawptr(input_selected_range), RANGE + "@:")
	method(cls, intrinsics.objc_find_selector("validAttributesForMarkedText"), rawptr(input_valid_attributes), "@@:")
	method(cls, intrinsics.objc_find_selector("attributedSubstringForProposedRange:actualRange:"), rawptr(input_substring), "@@:" + RANGE + "^" + RANGE)
	method(cls, intrinsics.objc_find_selector("characterIndexForPoint:"), rawptr(input_character_index), "Q@:{CGPoint=dd}")
	method(cls, intrinsics.objc_find_selector("firstRectForCharacterRange:actualRange:"), rawptr(input_first_rect), RECT + "@:" + RANGE + "^" + RANGE)
	method(cls, intrinsics.objc_find_selector("doCommandBySelector:"), rawptr(input_do_command), "v@::")
}

// The view's window as the input handlers need it, and the context to run in.
input_target :: proc "contextless" (self: NS.id) -> (p: ^Platform, b: ^AppKit, w: Window, win: ^AppKit_Window, ok: bool) {
	p, w, ok = view_window(self)
	if !ok {return}
	b = (^AppKit)(p.backend)
	win = &b.windows[w - 1]
	return
}

mods_of :: proc(flags: NS.EventModifierFlags) -> ui.Mods {
	mods: ui.Mods
	if .Control in flags {mods += {.Ctrl}}
	if .Shift in flags {mods += {.Shift}}
	if .Option in flags {mods += {.Alt}}
	if .Command in flags {mods += {.Super}}
	return mods
}

// AppKit's button numbers: 0 left, 1 right, 2 middle, 3 back, 4 forward.
button_of :: proc(event: ^NS.Event) -> (button: ui.Mouse_Button, ok: bool) {
	number := event->buttonNumber()
	if number < 0 || number > 4 {return}
	return ui.Mouse_Button(number), true
}

view_button :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	p, b, w, win, ok := input_target(self)
	if !ok {return}
	context = b.ctx
	kind := event->type()
	down := kind == .LeftMouseDown || kind == .RightMouseDown || kind == .OtherMouseDown
	// As in other text fields on a Mac, a press ends the composition where it
	// stands, so the press moves a caret in text with no composition.
	if down && composing(&win.input) {
		commit_composition(b, w, &win.input)
		discard_marked_text(win)
	}
	button, known := button_of(event)
	if !known {return}
	pos := view_point(win, event->locationInWindow())
	win.pointer = pos
	// The application's caption drags the window, and a double click on it
	// zooms. AppKit tracks that drag, as Windows does for HTCAPTION.
	if down && button == .Left && win.chrome == .Custom && zone_at(&p.windows[w - 1].published, pos) == .Caption {
		if event->clickCount() == 2 {
			_window_act_impl(p, w, ui.Toggle_Maximize{})
		} else {
			win.window->performWindowDragWithEvent(event)
		}
		return
	}
	if down {
		win.held += {button}
	} else {
		if button not_in win.held {return}
		win.held -= {button}
	}
	emit_input(b, w, ui.Pointer_Event{kind = .Down if down else .Up, pos = pos, button = button, mods = mods_of(event->modifierFlags()), time_ns = _now_ns_impl()})
}

view_moved :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	p, b, w, win, ok := input_target(self)
	if !ok {return}
	context = b.ctx
	pos := view_point(win, event->locationInWindow())
	// A drag that a press captured goes on outside the view, and there the
	// cursor is not the window's.
	size := win.view->bounds().size
	over := pos.x >= 0 && pos.y >= 0 && f64(pos.x) < size.width && f64(pos.y) < size.height
	if over && !win.inside {pointer_entered(p, b, w, win)}
	win.inside = over
	if pos == win.pointer {return}
	win.pointer = pos
	emit_input(b, w, ui.Pointer_Event{kind = .Move, pos = pos, mods = mods_of(event->modifierFlags()), time_ns = _now_ns_impl()})
}

// The pointer came over the view, key window or not: the cursor the window
// published shows again, whatever another window or application set.
view_entered :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	p, b, w, win, ok := input_target(self)
	if !ok {return}
	context = b.ctx
	pointer_entered(p, b, w, win)
}

pointer_entered :: proc(p: ^Platform, b: ^AppKit, w: Window, win: ^AppKit_Window) {
	win.inside = true
	b.cursors[p.windows[w - 1].published.cursor]->set()
}

// A press that goes on outside the view still belongs to it, as a capture does.
view_exited :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	_, b, w, win, ok := input_target(self)
	if !ok {return}
	win.inside = false
	if win.held != {} {return}
	context = b.ctx
	emit_input(b, w, ui.Pointer_Event{kind = .Leave, pos = win.pointer, mods = mods_of(event->modifierFlags()), time_ns = _now_ns_impl()})
}

// AppKit's deltas are positive when content should move down or right, so
// both are negated. A touchpad reports points; a wheel reports lines.
view_scrolled :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	_, b, w, win, ok := input_target(self)
	if !ok {return}
	context = b.ctx
	precise := event->hasPreciseScrollingDeltas()
	step: f32 = 1 if precise else SCROLL_LINE
	delta := ui.Logical{-f32(event->scrollingDeltaX()), -f32(event->scrollingDeltaY())} * step
	if delta == {} {return}
	emit_input(b, w, ui.Scroll_Event{pos = view_point(win, event->locationInWindow()), delta = delta, precise = precise, mods = mods_of(event->modifierFlags())})
}

view_magnified :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	_, b, w, win, ok := input_target(self)
	if !ok {return}
	context = b.ctx
	factor := 1 + f32(event->magnification())
	if factor <= 0 {return}
	emit_input(b, w, ui.Pinch_Event{pos = view_point(win, event->locationInWindow()), delta_log2 = math.log2(factor)})
}

// A press while a text field has focus goes through the input method, which
// may take it into a composition. Otherwise the press types what AppKit says
// its characters are, unless Command or Control makes it a command.
view_key_down :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	_, b, w, win, ok := input_target(self)
	if !ok {return}
	context = b.ctx
	key := key_of(event)
	flags := event->modifierFlags()
	text: string
	serial: u64
	if win.input.focused {
		input := &win.input
		input.interpreting, input.taken = true, composing(input)
		strings.builder_reset(&input.typed)
		win.view->interpretKeyEvents(NS.Array.arrayWithObject(NS.id(event)))
		input.interpreting = false
		if input.taken || composing(input) {return}
		text = strings.clone(strings.to_string(input.typed), text_allocator(b))
		if text != "" {serial = next_serial(input)}
	} else if flags & {.Command, .Control} == {} {
		text = typed_text(event->characters(), text_allocator(b))
	}
	if key == .None && text == "" {return}
	emit_input(b, w, ui.Key_Event{key = key, mods = mods_of(flags), down = true, repeat = event->isARepeat(), text = text, time_ns = _now_ns_impl(), serial = serial})
}

view_key_up :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	_, b, w, win, ok := input_target(self)
	if !ok || composing(&win.input) {return}
	context = b.ctx
	if key := key_of(event); key != .None {
		emit_input(b, w, ui.Key_Event{key = key, mods = mods_of(event->modifierFlags()), time_ns = _now_ns_impl()})
	}
}

// ui.Key names no modifier, but the UI keeps the modifiers of the last event it
// saw, so a modifier's release arrives as a release of key None.
view_flags_changed :: proc "c" (self: NS.id, cmd: ObjC.SEL, event: ^NS.Event) {
	_, b, w, _, ok := input_target(self)
	if !ok {return}
	context = b.ctx
	MODIFIERS :: NS.EventModifierFlags{.Shift, .Control, .Option, .Command}
	flags := event->modifierFlags() & MODIFIERS
	released := b.modifiers & ~flags != {}
	b.modifiers = flags
	if released {emit_input(b, w, ui.Key_Event{mods = mods_of(flags), time_ns = _now_ns_impl()})}
}

// What a press types, without control characters and the private-use
// characters AppKit gives function and arrow keys.
typed_text :: proc(characters: ^NS.String, allocator := context.allocator) -> string {
	if characters == nil {return ""}
	builder := strings.builder_make(allocator)
	for r in characters->odinString() {
		if r < 0x20 || r == 0x7F || (r >= 0xF700 && r <= 0xF8FF) {continue}
		strings.write_rune(&builder, r)
	}
	if strings.builder_len(builder) == 0 {
		strings.builder_destroy(&builder)
		return ""
	}
	return strings.to_string(builder)
}

// The key by the rule written on ui.Key: what the layout types unshifted, when
// ui.Key has a name for it, else the US legend at the key's position. Keys
// that type nothing are named by their position everywhere.
key_of :: proc(event: ^NS.Event) -> ui.Key {
	code := int(event->keyCode())
	if code >= len(KEY_CODES) {return .None}
	positional := KEY_CODES[code]
	if positional in NAMED_EVERYWHERE {return positional}
	if characters := event->charactersByApplyingModifiers({}); characters != nil {
		for r in characters->odinString() {
			if key := key_of_character(r); key != .None {return key}
			break
		}
	}
	return positional
}

key_of_character :: proc(r: rune) -> ui.Key {
	switch r {
	case 'a' ..= 'z':
		return ui.Key(int(ui.Key.A) + int(r - 'a'))
	case 'A' ..= 'Z':
		return ui.Key(int(ui.Key.A) + int(r - 'A'))
	case '0' ..= '9':
		return ui.Key(int(ui.Key.Num_0) + int(r - '0'))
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
	case ' ':
		return .Space
	}
	return .None
}

// Keys that type no character, or the same one on every layout.
NAMED_EVERYWHERE :: bit_set[ui.Key] {
	.F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12,
	.Enter, .Escape, .Backspace, .Tab, .Space, .Delete, .Insert,
	.Left, .Right, .Up, .Down, .Home, .End, .Page_Up, .Page_Down, .Menu,
}

// The US legend at each virtual key code of an Apple keyboard (kVK_* of
// HIToolbox's Events.h). The keypad's digits and Enter count as theirs.
@(rodata)
KEY_CODES := [128]ui.Key {
	0x00 = .A, 0x01 = .S, 0x02 = .D, 0x03 = .F, 0x04 = .H, 0x05 = .G, 0x06 = .Z, 0x07 = .X,
	0x08 = .C, 0x09 = .V, 0x0B = .B, 0x0C = .Q, 0x0D = .W, 0x0E = .E, 0x0F = .R,
	0x10 = .Y, 0x11 = .T, 0x12 = .Num_1, 0x13 = .Num_2, 0x14 = .Num_3, 0x15 = .Num_4, 0x16 = .Num_6, 0x17 = .Num_5,
	0x18 = .Equal, 0x19 = .Num_9, 0x1A = .Num_7, 0x1B = .Minus, 0x1C = .Num_8, 0x1D = .Num_0, 0x1E = .Right_Bracket, 0x1F = .O,
	0x20 = .U, 0x21 = .Left_Bracket, 0x22 = .I, 0x23 = .P, 0x24 = .Enter, 0x25 = .L, 0x26 = .J, 0x27 = .Apostrophe,
	0x28 = .K, 0x29 = .Semicolon, 0x2A = .Backslash, 0x2B = .Comma, 0x2C = .Slash, 0x2D = .N, 0x2E = .M, 0x2F = .Period,
	0x30 = .Tab, 0x31 = .Space, 0x32 = .Grave, 0x33 = .Backspace, 0x35 = .Escape, 0x4C = .Enter,
	0x52 = .Num_0, 0x53 = .Num_1, 0x54 = .Num_2, 0x55 = .Num_3, 0x56 = .Num_4, 0x57 = .Num_5,
	0x58 = .Num_6, 0x59 = .Num_7, 0x5B = .Num_8, 0x5C = .Num_9,
	0x60 = .F5, 0x61 = .F6, 0x62 = .F7, 0x63 = .F3, 0x64 = .F8, 0x65 = .F9, 0x67 = .F11, 0x6D = .F10,
	0x6E = .Menu, 0x6F = .F12, 0x72 = .Insert, 0x73 = .Home, 0x74 = .Page_Up, 0x75 = .Delete, 0x76 = .F4, 0x77 = .End,
	0x78 = .F2, 0x79 = .Page_Down, 0x7A = .F1, 0x7B = .Left, 0x7C = .Right, 0x7D = .Down, 0x7E = .Up,
}

// The text input client. A press goes through interpretKeyEvents only while a
// text field has focus, so these run only then, except insertText, which an
// emoji picker or dictation also calls.
//
// insertText and setMarkedText read no replacement range. ui has no event that
// replaces a range of a field's text, so text always goes in at the selection,
// which holds the composition while there is one. Typing sends NSNotFound or
// that range. The accent menu of a held key would send another one, and the
// platform turns it off (see _init_impl).

// The NSString of an NSString or an NSAttributedString.
plain_string :: proc(value: NS.id) -> string {
	if value == nil {return ""}
	object := (^NS.ObjectProtocol)(value)
	if object->isKindOfClass(intrinsics.objc_find_class("NSAttributedString")) {
		return (^NS.AttributedString)(value)->string()->odinString()
	}
	return (^NS.String)(value)->odinString()
}

input_insert_text :: proc "c" (self: NS.id, cmd: ObjC.SEL, value: NS.id, replacement: NS.Range) {
	_, b, w, win, ok := input_target(self)
	if !ok || win.input.discarding {return}
	context = b.ctx
	text := plain_string(value)
	input := &win.input
	switch {
	case composing(input):
		emit_input(b, w, ui.Ime_Event{kind = .Commit, text = strings.clone(text, text_allocator(b)), serial = next_serial(input)})
		commit_text(b, input, text)
		input.taken = true
	case input.interpreting:
		strings.write_string(&input.typed, text)
		commit_text(b, input, text)
	case:
		if typed := typed_text(NS.String.alloc()->initWithOdinString(text)->autorelease(), text_allocator(b)); typed != "" {
			emit_input(b, w, ui.Text_Event{text = typed, serial = next_serial(input)})
			commit_text(b, input, typed)
		}
	}
}

// The composition changed. `selected` is the caret, or the selection, inside
// it, in UTF-16 code units.
input_set_marked_text :: proc "c" (self: NS.id, cmd: ObjC.SEL, value: NS.id, selected: NS.Range, replacement: NS.Range) {
	_, b, w, win, ok := input_target(self)
	if !ok || win.input.discarding {return}
	context = b.ctx
	text := plain_string(value)
	input := &win.input
	input.taken = true
	if text == "" {
		// The field keeps its text and its selection, as before the composition.
		if composing(input) {emit_input(b, w, ui.Ime_Event{kind = .Cancel, serial = next_serial(input)})}
		end_composition(b, input)
		return
	}
	serial := next_serial(input)
	if !composing(input) {input.began = serial}
	delete(input.marked, b.allocator)
	input.marked = strings.clone(text, b.allocator)
	length := utf16_length(text)
	lo := clamp(int(selected.location), 0, length)
	input.marked_selection = {lo, clamp(lo + int(selected.length), lo, length)}
	emit_input(b, w, ui.Ime_Event{kind = .Compose, text = strings.clone(text, text_allocator(b)), caret = utf16_offset_to_byte(text, lo), serial = serial})
}

// The composition is accepted as it stands.
input_unmark_text :: proc "c" (self: NS.id, cmd: ObjC.SEL) {
	_, b, w, win, ok := input_target(self)
	if !ok || !composing(&win.input) {return}
	context = b.ctx
	commit_composition(b, w, &win.input)
}

commit_composition :: proc(b: ^AppKit, w: Window, input: ^Text_Input) {
	emit_input(b, w, ui.Ime_Event{kind = .Commit, text = strings.clone(input.marked, text_allocator(b)), serial = next_serial(input)})
	commit_text(b, input, input.marked)
}

// Called after the record ended its composition, so an input method that
// commits on discard finds nothing to commit, and its text is dropped.
discard_marked_text :: proc(win: ^AppKit_Window) {
	input_context := win.view->inputContext()
	if input_context == nil {return}
	win.input.discarding = true
	input_context->discardMarkedText()
	win.input.discarding = false
}

// `text` replaces the selection, or the composition shown in its place, and
// the caret follows it. With no focused field there is no selection to move.
commit_text :: proc(b: ^AppKit, input: ^Text_Input, text: string) {
	if input.focused {
		end := input.selection[0] + utf16_length(text)
		input.selection = {end, end}
	}
	end_composition(b, input)
}

end_composition :: proc(b: ^AppKit, input: ^Text_Input) {
	delete(input.marked, b.allocator)
	input.marked = ""
	input.marked_selection = {}
}

input_has_marked_text :: proc "c" (self: NS.id, cmd: ObjC.SEL) -> bool {
	_, _, _, win, ok := input_target(self)
	return ok && composing(&win.input)
}

NOT_FOUND :: NS.Range{location = NS.NotFound}

input_marked_range :: proc "c" (self: NS.id, cmd: ObjC.SEL) -> NS.Range {
	_, _, _, win, ok := input_target(self)
	if !ok || !composing(&win.input) {return NOT_FOUND}
	return {NS.UInteger(win.input.selection[0]), NS.UInteger(utf16_length(win.input.marked))}
}

input_selected_range :: proc "c" (self: NS.id, cmd: ObjC.SEL) -> NS.Range {
	_, _, _, win, ok := input_target(self)
	if !ok {return NOT_FOUND}
	return selected_range(&win.input)
}

selected_range :: proc "contextless" (input: ^Text_Input) -> NS.Range {
	if !input.focused {return NOT_FOUND}
	lo, hi := input.selection[0], input.selection[1]
	if composing(input) {
		lo, hi = input.selection[0] + input.marked_selection[0], input.selection[0] + input.marked_selection[1]
	}
	return {NS.UInteger(lo), NS.UInteger(hi - lo)}
}

input_valid_attributes :: proc "c" (self: NS.id, cmd: ObjC.SEL) -> ^NS.Array {
	return NS.Array.array()
}

// The UI publishes no text, so the input method gets none to reconvert.
input_substring :: proc "c" (self: NS.id, cmd: ObjC.SEL, range: NS.Range, actual: ^NS.Range) -> NS.id {
	return nil
}

input_character_index :: proc "c" (self: NS.id, cmd: ObjC.SEL, point: NS.Point) -> NS.UInteger {
	return NS.NotFound
}

// Where the candidate window goes: the caret of the last frame, on the screen.
// The record has no other rectangle, so whatever range is asked, the answer is
// the caret's, and the actual range says so: the empty range at the end of the
// selection, or none when no field has focus.
input_first_rect :: proc "c" (self: NS.id, cmd: ObjC.SEL, range: NS.Range, actual: ^NS.Range) -> NS.Rect {
	_, b, _, win, ok := input_target(self)
	if !ok {return {}}
	context = b.ctx
	if actual != nil {
		selected := selected_range(&win.input)
		actual^ = NOT_FOUND if selected == NOT_FOUND else {selected.location + selected.length, 0}
	}
	caret := win.input.caret
	height := win.view->bounds().size.height
	in_window := NS.Rect{{f64(caret.min.x), height - f64(caret.max.y)}, {f64(caret.max.x - caret.min.x), f64(caret.max.y - caret.min.y)}}
	return win.window->convertRectToScreen(in_window)
}

// A press the input method turned into a command (insertNewline:, moveLeft:)
// types nothing. Its Key_Event, with no text, carries it to the UI.
input_do_command :: proc "c" (self: NS.id, cmd: ObjC.SEL, selector: ObjC.SEL) {}

// A frame ended: what the UI published feeds the record, by the three cases of
// a published frame written on Text_Input.
publish_text_input :: proc(p: ^Platform, index: int, out: ui.Window_Out) {
	b := (^AppKit)(p.backend)
	w := &b.windows[index]
	input := &w.input
	frame := out.ime
	selection := [2]int{min(frame.selection_utf16[0], frame.selection_utf16[1]), max(frame.selection_utf16[0], frame.selection_utf16[1])}
	input.caret = frame.caret
	if frame.active != input.focused || frame.field != input.field {
		if composing(input) && !(frame.active && input.began > frame.handled_serial) {
			end_composition(b, input)
			discard_marked_text(w)
		}
		input.focused, input.field = frame.active, frame.field
		input.selection = selection if frame.active else {}
		return
	}
	if !frame.active || frame.handled_serial < input.sent {return}
	if composing(input) || frame.marked_utf16[1] > frame.marked_utf16[0] {return}
	input.selection = selection
}

utf16_length :: proc "contextless" (text: string) -> int {
	units := 0
	for r in text {units += 1 if r < 0x10000 else 2}
	return units
}

// The byte offset in `text` of a position counted in UTF-16 code units.
utf16_offset_to_byte :: proc(text: string, units: int) -> int {
	counted := 0
	for r, i in text {
		if counted >= units {return i}
		counted += 1 if r < 0x10000 else 2
	}
	return len(text)
}
