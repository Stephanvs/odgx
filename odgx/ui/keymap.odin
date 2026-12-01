package ui

import "base:intrinsics"
import "core:hash/xxhash"
import "core:strings"

// Keyboard model, after GPUI:
//   - A key context is a name on a box (ui.key_context). The focus path is the
//     chain of such boxes from the focused box to the root.
//   - A binding maps a chord to an action, optionally only inside a context.
//     Matching walks the focus path innermost first, so a text field's "enter"
//     beats the palette's, and the palette's "down" applies when the text field
//     binds none. Later bindings win at equal depth.
//   - ui.action(cx, X) both declares "this scope handles X" (for the next frame's
//     routing) and answers "was X routed to this scope this frame".
//   - A routed action goes to the innermost box on the focus path that declared
//     a handler for it, else the root: bubbling, decided before the build.

// Any enum value is an action: the framework's Std and every enum the
// application defines. The type is part of the identity, so two enums that
// share numbers never collide.
Action :: struct {
	type:  typeid,
	value: u32,
}

action_of :: proc(a: $A) -> Action where intrinsics.type_is_enum(A) {
	return {typeid_of(A), u32(a)}
}

// The framework's actions. Built-in widgets handle most of them; applications
// handle Confirm, Cancel, and the Select_* family in their own pickers.
Std :: enum u16 {
	// Focus and activation. Focus_Next and Focus_Prev are handled by the router.
	Focus_Next,
	Focus_Prev,
	Activate, // a focused button or list item: space, or enter where no field takes it
	Confirm,
	Cancel,
	// Selection in lists, menus, pickers. A scroll view that is a tab stop
	// takes Page_Up and Page_Down as a page, and Select_First and Select_Last
	// as its start and its end.
	Select_Next,
	Select_Prev,
	Select_First,
	Select_Last,
	Page_Up,
	Page_Down,
	// Text editing, inside TextInput.
	Move_Left,
	Move_Right,
	Move_Word_Left,
	Move_Word_Right,
	Move_Line_Start,
	Move_Line_End,
	Select_Left,
	Select_Right,
	Select_Word_Left,
	Select_Word_Right,
	Select_Line_Start,
	Select_Line_End,
	Select_All,
	Delete_Back,
	Delete_Forward,
	Delete_Word_Back,
	Delete_Word_Forward,
	Copy,
	Cut,
	Paste,
	Undo,
	Redo,
	Close_Tab, // Delete on a tab with a close control
	// A scroll view that is a tab stop moves by SCROLL_LINE along the axis
	// of the action. It does nothing along an axis it does not scroll.
	Scroll_Up,
	Scroll_Down,
	Scroll_Left,
	Scroll_Right,
}

// Contexts declared by built-in widgets, and the one pickers use.
CTX_TEXT_INPUT :: "TextInput" // text_field
CTX_LIST :: "List" // uniform_list
CTX_MENU :: "Menu" // context_menu
CTX_PICKER :: "Picker" // declared by the application on a palette's container
CTX_SLIDER :: "Slider" // arrow and page keys adjust the focused slider
CTX_CHOICE :: "Choice" // radio groups and single-select listboxes
CTX_TAB_BAR :: "TabBar" // horizontal tab selection and close
CTX_VERTICAL_TAB_BAR :: "VerticalTabBar" // Up/Down navigation in a column of tabs
CTX_SCROLL :: "Scroll" // scroll_view, while it is a tab stop: the arrow and page keys, Home, and End scroll it

Keystroke :: struct {
	key:  Key,
	mods: Mods,
}

Binding :: struct {
	keys:        [MAX_CHORD]Keystroke, // "ctrl-k ctrl-o" is two keystrokes
	len:         u8,
	action:      Action,
	key_context: u64, // hashed name; 0 = global
}

Keymap :: struct {
	bindings:     [dynamic]Binding,
	os:           OS, // resolves "mod" and picks platform defaults
	max_bindings: int,
}

Keymap_Error :: enum u8 {
	None,
	Empty_Chord,
	Unknown_Key,
	Unknown_Modifier,
	Chord_Too_Long,
	Too_Many_Bindings,
}

keymap_init :: proc(km: ^Keymap, os := DEFAULT_OS, max_bindings := 1024, allocator := context.allocator) {
	km^ = {
		bindings     = make([dynamic]Binding, allocator),
		os           = os,
		max_bindings = max_bindings,
	}
}

keymap_destroy :: proc(km: ^Keymap) {
	delete(km.bindings)
	km^ = {}
}

// The framework's bindings for km.os. Global: tab and shift-tab (Focus_Next,
// Focus_Prev), escape (Cancel), space and enter (Activate). TextInput: arrows,
// word and line moves with their shift variants, backspace and delete, mod-a,
// mod-c, mod-x, mod-v, mod-z, mod-shift-z, enter (Confirm). List, Menu, Picker:
// up and down (Select_Prev, Select_Next), page up and down, home and end,
// enter (Confirm). Scroll: up, down, left, and right (Scroll_Up, Scroll_Down,
// Scroll_Left, Scroll_Right), page up and down (Page_Up, Page_Down), home and
// end (Select_First, Select_Last). Applications bind after this so their
// bindings win.
keymap_add_defaults :: proc(km: ^Keymap) {
	for d in DEFAULT_BINDINGS {
		chord := d.mac if km.os == .Mac && d.mac != "" else d.chord
		if chord == "" {continue}
		err := keymap_bind(km, chord, d.action, d.key_context)
		assert(err == .None, "ui: a default key binding does not parse or does not fit")
	}
	for key_context in ([3]string{CTX_LIST, CTX_MENU, CTX_PICKER}) {
		for d in SELECTION_BINDINGS {
			err := keymap_bind(km, d.chord, d.action, key_context)
			assert(err == .None, "ui: a default key binding does not parse or does not fit")
		}
	}
}

// One default binding. `mac` replaces `chord` on macOS; an empty `chord` binds
// on macOS only.
@(private = "file")
Default_Binding :: struct {
	chord:       string,
	mac:         string,
	action:      Std,
	key_context: string,
}

@(private = "file", rodata)
DEFAULT_BINDINGS := [?]Default_Binding {
	{"tab", "", .Focus_Next, ""},
	{"shift-tab", "", .Focus_Prev, ""},
	{"escape", "", .Cancel, ""},
	{"space", "", .Activate, ""},
	{"enter", "", .Activate, ""},
	{"left", "", .Select_Prev, CTX_TAB_BAR},
	{"right", "", .Select_Next, CTX_TAB_BAR},
	{"home", "", .Select_First, CTX_TAB_BAR},
	{"end", "", .Select_Last, CTX_TAB_BAR},
	{"delete", "", .Close_Tab, CTX_TAB_BAR},
	{"up", "", .Select_Prev, CTX_VERTICAL_TAB_BAR},
	{"down", "", .Select_Next, CTX_VERTICAL_TAB_BAR},
	{"home", "", .Select_First, CTX_VERTICAL_TAB_BAR},
	{"end", "", .Select_Last, CTX_VERTICAL_TAB_BAR},
	{"delete", "", .Close_Tab, CTX_VERTICAL_TAB_BAR},
	{"left", "", .Select_Prev, CTX_CHOICE},
	{"up", "", .Select_Prev, CTX_CHOICE},
	{"right", "", .Select_Next, CTX_CHOICE},
	{"down", "", .Select_Next, CTX_CHOICE},
	{"home", "", .Select_First, CTX_CHOICE},
	{"end", "", .Select_Last, CTX_CHOICE},
	{"enter", "", .Activate, CTX_CHOICE},
	{"left", "", .Select_Prev, CTX_SLIDER},
	{"down", "", .Select_Prev, CTX_SLIDER},
	{"right", "", .Select_Next, CTX_SLIDER},
	{"up", "", .Select_Next, CTX_SLIDER},
	{"home", "", .Select_First, CTX_SLIDER},
	{"end", "", .Select_Last, CTX_SLIDER},
	{"pageup", "", .Page_Up, CTX_SLIDER},
	{"pagedown", "", .Page_Down, CTX_SLIDER},
	{"up", "", .Scroll_Up, CTX_SCROLL},
	{"down", "", .Scroll_Down, CTX_SCROLL},
	{"left", "", .Scroll_Left, CTX_SCROLL},
	{"right", "", .Scroll_Right, CTX_SCROLL},
	{"pageup", "", .Page_Up, CTX_SCROLL},
	{"pagedown", "", .Page_Down, CTX_SCROLL},
	{"home", "", .Select_First, CTX_SCROLL},
	{"end", "", .Select_Last, CTX_SCROLL},
	{"left", "", .Move_Left, CTX_TEXT_INPUT},
	{"right", "", .Move_Right, CTX_TEXT_INPUT},
	{"shift-left", "", .Select_Left, CTX_TEXT_INPUT},
	{"shift-right", "", .Select_Right, CTX_TEXT_INPUT},
	{"ctrl-left", "alt-left", .Move_Word_Left, CTX_TEXT_INPUT},
	{"ctrl-right", "alt-right", .Move_Word_Right, CTX_TEXT_INPUT},
	{"ctrl-shift-left", "alt-shift-left", .Select_Word_Left, CTX_TEXT_INPUT},
	{"ctrl-shift-right", "alt-shift-right", .Select_Word_Right, CTX_TEXT_INPUT},
	{"home", "", .Move_Line_Start, CTX_TEXT_INPUT},
	{"end", "", .Move_Line_End, CTX_TEXT_INPUT},
	{"shift-home", "", .Select_Line_Start, CTX_TEXT_INPUT},
	{"shift-end", "", .Select_Line_End, CTX_TEXT_INPUT},
	{"", "cmd-left", .Move_Line_Start, CTX_TEXT_INPUT},
	{"", "cmd-right", .Move_Line_End, CTX_TEXT_INPUT},
	{"", "cmd-shift-left", .Select_Line_Start, CTX_TEXT_INPUT},
	{"", "cmd-shift-right", .Select_Line_End, CTX_TEXT_INPUT},
	{"backspace", "", .Delete_Back, CTX_TEXT_INPUT},
	{"delete", "", .Delete_Forward, CTX_TEXT_INPUT},
	{"ctrl-backspace", "alt-backspace", .Delete_Word_Back, CTX_TEXT_INPUT},
	{"ctrl-delete", "alt-delete", .Delete_Word_Forward, CTX_TEXT_INPUT},
	{"mod-a", "", .Select_All, CTX_TEXT_INPUT},
	{"mod-c", "", .Copy, CTX_TEXT_INPUT},
	{"mod-x", "", .Cut, CTX_TEXT_INPUT},
	{"mod-v", "", .Paste, CTX_TEXT_INPUT},
	{"mod-z", "", .Undo, CTX_TEXT_INPUT},
	{"mod-shift-z", "", .Redo, CTX_TEXT_INPUT},
	{"enter", "", .Confirm, CTX_TEXT_INPUT},
}

// Bound in each of List, Menu, and Picker.
@(private = "file", rodata)
SELECTION_BINDINGS := [?]Default_Binding {
	{"up", "", .Select_Prev, ""},
	{"down", "", .Select_Next, ""},
	{"pageup", "", .Page_Up, ""},
	{"pagedown", "", .Page_Down, ""},
	{"home", "", .Select_First, ""},
	{"end", "", .Select_Last, ""},
	{"enter", "", .Confirm, ""},
}

// Parses `chord` ("mod-shift-p", "ctrl-k ctrl-o") and appends a binding.
// Chords come from code or from a user's keymap file, so a bad chord is an
// error value, not an assertion. "mod" is Ctrl, or Cmd on macOS.
keymap_bind :: proc(km: ^Keymap, chord: string, a: $A, key_context := "") -> Keymap_Error where intrinsics.type_is_enum(A) {
	keys, n, err := parse_chord(chord, km.os)
	if err != .None {return err}
	if len(km.bindings) >= km.max_bindings {return .Too_Many_Bindings}
	binding := Binding {
		keys        = keys,
		len         = u8(n),
		action      = action_of(a),
		key_context = context_hash(key_context),
	}
	if _, alloc_err := append(&km.bindings, binding); alloc_err != nil {return .Too_Many_Bindings}
	return .None
}

// Pure.
//
// The keystrokes of a chord are separated by spaces, and the parts of a
// keystroke by dashes: modifiers first, the key last. Names ignore case.
//   modifiers  ctrl (control), shift, alt (option), cmd (super, win), and mod,
//              which is cmd on macOS and ctrl elsewhere
//   keys       a to z, 0 to 9, f1 to f12, enter, escape (esc), backspace, tab,
//              space, delete, insert, left, right, up, down, home, end, pageup,
//              pagedown, menu, and - = [ ] \ ; ' , . / `
// The minus key is written as itself: "ctrl--".
parse_chord :: proc(chord: string, os: OS) -> (keys: [MAX_CHORD]Keystroke, n: int, err: Keymap_Error) {
	rest := chord
	for stroke in strings.fields_iterator(&rest) {
		if n == MAX_CHORD {return {}, 0, .Chord_Too_Long}
		keys[n], err = parse_keystroke(stroke, os)
		if err != .None {return {}, 0, err}
		n += 1
	}
	if n == 0 {return {}, 0, .Empty_Chord}
	return
}

@(private = "file")
parse_keystroke :: proc(stroke: string, os: OS) -> (k: Keystroke, err: Keymap_Error) {
	// The last part names the key. A stroke that ends in a dash names the minus
	// key, unless that dash only ends a modifier ("ctrl-").
	key_name, modifiers: string
	has_modifiers: bool
	if stroke[len(stroke) - 1] == '-' {
		if len(stroke) > 1 && stroke[len(stroke) - 2] != '-' {return {}, .Unknown_Key}
		key_name, modifiers, has_modifiers = "-", stroke[:max(len(stroke) - 2, 0)], len(stroke) > 1
	} else {
		dash := strings.last_index_byte(stroke, '-')
		key_name, modifiers, has_modifiers = stroke[dash + 1:], stroke[:max(dash, 0)], dash >= 0
	}
	ok: bool
	if k.key, ok = key_by_name(key_name); !ok {return {}, .Unknown_Key}
	for rest := modifiers; has_modifiers; {
		dash := strings.index_byte(rest, '-')
		mod, known := mod_by_name(rest if dash < 0 else rest[:dash], os)
		if !known {return {}, .Unknown_Modifier}
		k.mods += {mod}
		if dash < 0 {break}
		rest = rest[dash + 1:]
	}
	return
}

@(private = "file")
mod_by_name :: proc(name: string, os: OS) -> (Mod, bool) {
	switch {
	case strings.equal_fold(name, "mod"):
		return .Super if os == .Mac else .Ctrl, true
	case strings.equal_fold(name, "ctrl"), strings.equal_fold(name, "control"):
		return .Ctrl, true
	case strings.equal_fold(name, "shift"):
		return .Shift, true
	case strings.equal_fold(name, "alt"), strings.equal_fold(name, "option"):
		return .Alt, true
	case strings.equal_fold(name, "cmd"), strings.equal_fold(name, "super"), strings.equal_fold(name, "win"):
		return .Super, true
	}
	return {}, false
}

// How a key is written in a chord, and how a label shows it: on Windows and
// Linux, and on macOS. Letters, digits, and function keys are computed.
@(private = "file")
Key_Name :: struct {
	key:     Key,
	chord:   string,
	label:   string,
	mac:     string,
}

@(private = "file", rodata)
KEY_NAMES := [?]Key_Name {
	{.Enter, "enter", "Enter", "↩"},
	{.Escape, "escape", "Esc", "⎋"},
	{.Backspace, "backspace", "Backspace", "⌫"},
	{.Tab, "tab", "Tab", "⇥"},
	{.Space, "space", "Space", "Space"},
	{.Delete, "delete", "Delete", "⌦"},
	{.Insert, "insert", "Insert", "Insert"},
	{.Left, "left", "Left", "←"},
	{.Right, "right", "Right", "→"},
	{.Up, "up", "Up", "↑"},
	{.Down, "down", "Down", "↓"},
	{.Home, "home", "Home", "↖"},
	{.End, "end", "End", "↘"},
	{.Page_Up, "pageup", "PgUp", "⇞"},
	{.Page_Down, "pagedown", "PgDn", "⇟"},
	{.Minus, "-", "-", "-"},
	{.Equal, "=", "=", "="},
	{.Left_Bracket, "[", "[", "["},
	{.Right_Bracket, "]", "]", "]"},
	{.Backslash, "\\", "\\", "\\"},
	{.Semicolon, ";", ";", ";"},
	{.Apostrophe, "'", "'", "'"},
	{.Comma, ",", ",", ","},
	{.Period, ".", ".", "."},
	{.Slash, "/", "/", "/"},
	{.Grave, "`", "`", "`"},
	{.Menu, "menu", "Menu", "Menu"},
}

@(private = "file")
key_by_name :: proc(name: string) -> (Key, bool) {
	if len(name) == 1 {
		switch c := name[0] | 0x20; c {
		case 'a' ..= 'z':
			return Key(int(Key.A) + int(c - 'a')), true
		}
		switch c := name[0]; c {
		case '0' ..= '9':
			return Key(int(Key.Num_0) + int(c - '0')), true
		}
	}
	if len(name) >= 2 && len(name) <= 3 && name[0] | 0x20 == 'f' {
		number := 0
		for c in transmute([]u8)name[1:] {
			if c < '0' || c > '9' {
				number = 0
				break
			}
			number = number * 10 + int(c - '0')
		}
		if number >= 1 && number <= 12 {return Key(int(Key.F1) + number - 1), true}
	}
	if strings.equal_fold(name, "esc") {return .Escape, true}
	for n in KEY_NAMES {
		if strings.equal_fold(name, n.chord) {return n.key, true}
	}
	return .None, false
}

// A hashed key context name; 0 for none.
@(private)
context_hash :: proc(name: string) -> u64 {
	if name == "" {return 0}
	h := xxhash.XXH3_64_default(transmute([]u8)name)
	return h if h != 0 else 1
}

// What the keys typed so far amount to. A tagged union, so an action exists
// only where one was matched. nil (the zero value) = no binding matches and
// none can: the router drops the keystrokes.
Match :: union {
	Match_Partial,
	Match_Full,
}

// A longer binding could still match: wait for the next key or the timeout.
Match_Partial :: struct {
	on_timeout: Maybe(Action), // what the keys already complete, taken if the wait runs out; nil = nothing: drop them
}

// A binding matches, and no longer binding could.
Match_Full :: struct {
	action: Action,
}

// Pure. `contexts` is the focus path's context hashes, innermost first; the
// global level (0) is tried last. At each level, bindings are scanned last to
// first. A full match at the innermost level that has one wins, unless a
// longer binding at that level or deeper has `pending` as a proper prefix:
// then the result is Match_Partial carrying that full match in `on_timeout`,
// and the router takes it if the wait runs out.
keymap_match :: proc(km: ^Keymap, pending: []Keystroke, contexts: []u64) -> Match {
	if km == nil || len(pending) == 0 {return nil}
	longer := false
	for level in 0 ..= len(contexts) {
		key_context: u64 = contexts[level] if level < len(contexts) else 0
		if level < len(contexts) && key_context == 0 {continue}
		full: Maybe(Action)
		#reverse for &b in km.bindings {
			if b.key_context != key_context || int(b.len) < len(pending) || !has_prefix(b.keys[:b.len], pending) {continue}
			if int(b.len) > len(pending) {
				longer = true
			} else if full == nil {
				full = b.action
			}
		}
		if a, found := full.?; found {
			if longer {return Match_Partial{on_timeout = a}}
			return Match_Full{action = a}
		}
	}
	if longer {return Match_Partial{}}
	return nil
}

@(private = "file")
has_prefix :: proc(keys, prefix: []Keystroke) -> bool {
	for k, i in prefix {
		if keys[i] != k {return false}
	}
	return true
}

// Declares that the current scope handles `a` and reports whether `a` was
// routed here this frame. The scope is the nearest open Dispatch box (one with
// a key context, a focus stop, or a focus scope), else the root.
//
// Global commands are therefore read at the root, before any context box opens;
// a list's Confirm is read inside the list. Each routed action is reported
// once, in the first build pass.
action :: proc(cx: ^Context, a: $A) -> bool where intrinsics.type_is_enum(A) {
	return declare_action(cx, action_of(a))
}

// The body of `action`, shared with the built-in widgets. An overlay's scope
// stops at its layer root, whose actions bubble to the window's root.
@(private)
declare_action :: proc(cx: ^Context, a: Action) -> bool {
	if current_box(cx).layer == TOOLTIP_LAYER {return false}
	f := cx.curr
	box := Box_Index(1)
	#reverse for i in cx.stack {
		b := &f.boxes[i]
		if .Dispatch in b.flags {
			box = i
			break
		}
		if b.parent == 0 {break}
	}
	append(&f.routing.handlers, Handler{box, a})
	r := &cx.routed
	for routed in r.actions[:r.action_count] {
		if routed.action == a && routed.target == f.boxes[box].id {
			f.consumed_input = true
			return true
		}
	}
	return false
}

// Names the key context of the current box and makes it a Dispatch box.
key_context :: proc(cx: ^Context, name: string) {
	b := current_box(cx)
	b.key_context = context_hash(name)
	b.flags += {.Dispatch}
}

// The chord bound to `a`, formatted for this OS: "Ctrl+Shift+P", or "⇧⌘P" on
// macOS. Empty when nothing is bound. The last binding wins, as in matching.
binding_label :: proc(cx: ^Context, a: $A, allocator := context.temp_allocator) -> string where intrinsics.type_is_enum(A) {
	keys, bound := bound_keys(cx, action_of(a))
	if !bound {return ""}
	sb := strings.builder_make(allocator)
	for k, i in keys {
		if i > 0 {strings.write_byte(&sb, ' ')}
		first := true
		for part in keystroke_parts(k, cx.desc.os) {
			if part == "" {continue}
			if !first && cx.desc.os != .Mac {strings.write_byte(&sb, '+')}
			strings.write_string(&sb, part)
			first = false
		}
	}
	return strings.to_string(sb)
}

// The keystrokes of the last binding of `a`. The keymap owns the returned slice.
bound_keys :: proc(cx: ^Context, a: Action) -> ([]Keystroke, bool) {
	km := cx.desc.keymap
	if km == nil {return nil, false}
	#reverse for &b in km.bindings {
		if b.action == a {return b.keys[:b.len], true}
	}
	return nil, false
}

// The names a label shows for one keystroke, modifiers first in the OS's
// order, the key last. A modifier that is not held is an empty string.
keystroke_parts :: proc(k: Keystroke, os: OS) -> (parts: [5]string) {
	names := &MOD_NAMES[os]
	for m, i in names {
		if m.mod in k.mods {parts[i] = m.name}
	}
	parts[4] = key_label(k.key, os)
	return
}

@(private = "file")
Mod_Name :: struct {
	mod:  Mod,
	name: string,
}

// Modifiers in the order each OS writes them.
@(private = "file", rodata)
MOD_NAMES := [OS][4]Mod_Name {
	.Windows = {{.Ctrl, "Ctrl"}, {.Shift, "Shift"}, {.Alt, "Alt"}, {.Super, "Win"}},
	.Mac     = {{.Ctrl, "⌃"}, {.Alt, "⌥"}, {.Shift, "⇧"}, {.Super, "⌘"}},
	.Linux   = {{.Ctrl, "Ctrl"}, {.Shift, "Shift"}, {.Alt, "Alt"}, {.Super, "Super"}},
}

@(private = "file", rodata)
LETTERS := [26]string{"A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z"}

@(private = "file", rodata)
DIGITS := [10]string{"0", "1", "2", "3", "4", "5", "6", "7", "8", "9"}

@(private = "file", rodata)
FUNCTIONS := [12]string{"F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12"}

@(private = "file")
key_label :: proc(key: Key, os: OS) -> string {
	switch key {
	case .A ..= .Z:
		return LETTERS[int(key) - int(Key.A)]
	case .Num_0 ..= .Num_9:
		return DIGITS[int(key) - int(Key.Num_0)]
	case .F1 ..= .F12:
		return FUNCTIONS[int(key) - int(Key.F1)]
	case .None:
		return ""
	case .Enter ..= .Menu:
		for n in KEY_NAMES {
			if n.key == key {return n.mac if os == .Mac else n.label}
		}
	}
	return ""
}
