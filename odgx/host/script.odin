package host

import "core:fmt"
import "core:strconv"
import "core:strings"
import "odgx:ui"

// The line format of ODGX_SCRIPT and ODGX_RECORD, one command per line:
//
//   wait <ms>                 let time pass
//   move <x> <y>              the pointer moves to (x, y)
//   click <x> <y>             a move there, then a left press and release
//   down <x> <y>              a move there, then a left press
//   up <x> <y>                a move there, then a left release
//   scroll <x> <y> <dx> <dy>  a wheel scroll at (x, y); +dy scrolls content up
//   type <text>               the rest of the line, one key press per character as a
//                             US keyboard types it; other characters as Text_Events
//   key <chord>               down and up for each keystroke of a chord in keymap
//                             syntax: "enter", "ctrl-s", "ctrl-k ctrl-o"
//   capture <file>            the window's presented frame as a PNG, once its queued
//                             events have run; relative to ODGX_CAPTURE when set
//   dialog <path>             once the window's queued events have run, answer its
//                             open dialog request with this one path, as if the person
//                             chose it; a relative path is made absolute against the
//                             working directory; a run with a script never shows a dialog
//   dialog-cancel             the same, answered as if the person cancelled
//   quit                      once the window's queued events have run, stop the
//                             loop, so `run` returns; the windows close in `destroy`
//
// Positions are logical pixels in window space. Blank lines and lines that
// start with # are ignored. A script drives the first open window.

Script_Op :: enum u8 {
	Wait,
	Move,
	Click,
	Down,
	Up,
	Scroll,
	Type,
	Key,
	Capture,
	Dialog,
	Dialog_Cancel,
	Quit,
}

@(private)
Script_Args :: enum u8 {
	None,
	Duration,
	Position,
	Position_Delta,
	Text,
}

@(private, rodata)
SCRIPT_OPS := [Script_Op]struct {
	name: string,
	args: Script_Args,
} {
	.Wait    = {"wait", .Duration},
	.Move    = {"move", .Position},
	.Click   = {"click", .Position},
	.Down    = {"down", .Position},
	.Up      = {"up", .Position},
	.Scroll  = {"scroll", .Position_Delta},
	.Type    = {"type", .Text},
	.Key     = {"key", .Text},
	.Capture = {"capture", .Text},
	.Dialog  = {"dialog", .Text},
	.Dialog_Cancel = {"dialog-cancel", .None},
	.Quit    = {"quit", .None},
}

Script_Command :: struct {
	op:    Script_Op,
	ms:    i64, // wait
	pos:   ui.Logical, // move, click, down, up, scroll
	delta: ui.Logical, // scroll
	text:  string, // type, key, capture, dialog
}

Script_Error :: enum u8 {
	None,
	Unreadable,
	Unknown_Command,
	Bad_Arguments,
}

// Parses a whole script. Text arguments point into `source`. On an error,
// `line` is the 1-based line that caused it.
script_parse :: proc(source: string, allocator := context.allocator) -> (commands: [dynamic]Script_Command, err: Script_Error, line: int) {
	commands = make([dynamic]Script_Command, allocator)
	rest := source
	for raw in strings.split_lines_iterator(&rest) {
		line += 1
		text := strings.trim_suffix(raw, "\r")
		if strings.trim_space(text) == "" || strings.has_prefix(text, "#") {continue}
		c, line_err := script_parse_line(text)
		if line_err != .None {return commands, line_err, line}
		append(&commands, c)
	}
	return commands, .None, 0
}

@(private)
script_parse_line :: proc(line: string) -> (c: Script_Command, err: Script_Error) {
	name, _, args := strings.partition(line, " ")
	found := false
	for spec, op in SCRIPT_OPS {
		if spec.name == name {
			c.op = op
			found = true
			break
		}
	}
	if !found {return {}, .Unknown_Command}
	switch SCRIPT_OPS[c.op].args {
	case .None:
		if strings.trim_space(args) != "" {return {}, .Bad_Arguments}
	case .Duration:
		ms, ok := strconv.parse_i64(strings.trim_space(args))
		if !ok || ms < 0 {return {}, .Bad_Arguments}
		c.ms = ms
	case .Position, .Position_Delta:
		numbers: [4]f32
		want := 2 if SCRIPT_OPS[c.op].args == .Position else 4
		fields := strings.fields(args, context.temp_allocator)
		if len(fields) != want {return {}, .Bad_Arguments}
		for field, i in fields {
			ok: bool
			if numbers[i], ok = strconv.parse_f32(field); !ok {return {}, .Bad_Arguments}
		}
		c.pos, c.delta = {numbers[0], numbers[1]}, {numbers[2], numbers[3]}
	case .Text:
		// `type` keeps its spaces: they are characters to type.
		c.text = args if c.op == .Type else strings.trim_space(args)
		if c.text == "" {return {}, .Bad_Arguments}
	}
	return c, .None
}

// One command as a line of the format, without the line end.
script_format :: proc(c: Script_Command, allocator := context.temp_allocator) -> string {
	name := SCRIPT_OPS[c.op].name
	switch SCRIPT_OPS[c.op].args {
	case .None:
		return strings.clone(name, allocator)
	case .Duration:
		return fmt.aprintf("%s %d", name, c.ms, allocator = allocator)
	case .Position:
		return fmt.aprintf("%s %v %v", name, c.pos.x, c.pos.y, allocator = allocator)
	case .Position_Delta:
		return fmt.aprintf("%s %v %v %v %v", name, c.pos.x, c.pos.y, c.delta.x, c.delta.y, allocator = allocator)
	case .Text:
		return fmt.aprintf("%s %s", name, c.text, allocator = allocator)
	}
	return ""
}

// What a US keyboard calls each key in keymap syntax, and the characters it
// types without and with Shift (0 = none). `type` and `key` read it to queue
// presses, and ODGX_RECORD to name them.
Us_Key :: struct {
	name:    string,
	plain:   rune,
	shifted: rune,
}

@(private, rodata)
US_KEYS := [ui.Key]Us_Key {
	.None          = {},
	.A             = {"a", 'a', 'A'},
	.B             = {"b", 'b', 'B'},
	.C             = {"c", 'c', 'C'},
	.D             = {"d", 'd', 'D'},
	.E             = {"e", 'e', 'E'},
	.F             = {"f", 'f', 'F'},
	.G             = {"g", 'g', 'G'},
	.H             = {"h", 'h', 'H'},
	.I             = {"i", 'i', 'I'},
	.J             = {"j", 'j', 'J'},
	.K             = {"k", 'k', 'K'},
	.L             = {"l", 'l', 'L'},
	.M             = {"m", 'm', 'M'},
	.N             = {"n", 'n', 'N'},
	.O             = {"o", 'o', 'O'},
	.P             = {"p", 'p', 'P'},
	.Q             = {"q", 'q', 'Q'},
	.R             = {"r", 'r', 'R'},
	.S             = {"s", 's', 'S'},
	.T             = {"t", 't', 'T'},
	.U             = {"u", 'u', 'U'},
	.V             = {"v", 'v', 'V'},
	.W             = {"w", 'w', 'W'},
	.X             = {"x", 'x', 'X'},
	.Y             = {"y", 'y', 'Y'},
	.Z             = {"z", 'z', 'Z'},
	.Num_0         = {"0", '0', ')'},
	.Num_1         = {"1", '1', '!'},
	.Num_2         = {"2", '2', '@'},
	.Num_3         = {"3", '3', '#'},
	.Num_4         = {"4", '4', '$'},
	.Num_5         = {"5", '5', '%'},
	.Num_6         = {"6", '6', '^'},
	.Num_7         = {"7", '7', '&'},
	.Num_8         = {"8", '8', '*'},
	.Num_9         = {"9", '9', '('},
	.F1            = {"f1", 0, 0},
	.F2            = {"f2", 0, 0},
	.F3            = {"f3", 0, 0},
	.F4            = {"f4", 0, 0},
	.F5            = {"f5", 0, 0},
	.F6            = {"f6", 0, 0},
	.F7            = {"f7", 0, 0},
	.F8            = {"f8", 0, 0},
	.F9            = {"f9", 0, 0},
	.F10           = {"f10", 0, 0},
	.F11           = {"f11", 0, 0},
	.F12           = {"f12", 0, 0},
	.Enter         = {"enter", 0, 0},
	.Escape        = {"escape", 0, 0},
	.Backspace     = {"backspace", 0, 0},
	.Tab           = {"tab", 0, 0},
	.Space         = {"space", ' ', ' '},
	.Delete        = {"delete", 0, 0},
	.Insert        = {"insert", 0, 0},
	.Left          = {"left", 0, 0},
	.Right         = {"right", 0, 0},
	.Up            = {"up", 0, 0},
	.Down          = {"down", 0, 0},
	.Home          = {"home", 0, 0},
	.End           = {"end", 0, 0},
	.Page_Up       = {"pageup", 0, 0},
	.Page_Down     = {"pagedown", 0, 0},
	.Minus         = {"-", '-', '_'},
	.Equal         = {"=", '=', '+'},
	.Left_Bracket  = {"[", '[', '{'},
	.Right_Bracket = {"]", ']', '}'},
	.Backslash     = {"\\", '\\', '|'},
	.Semicolon     = {";", ';', ':'},
	.Apostrophe    = {"'", '\'', '"'},
	.Comma         = {",", ',', '<'},
	.Period        = {".", '.', '>'},
	.Slash         = {"/", '/', '?'},
	.Grave         = {"`", '`', '~'},
	.Menu          = {"menu", 0, 0},
}

// The key a US keyboard types `r` with, and whether it needs Shift. Not
// found for a character no US key types.
us_key_of :: proc(r: rune) -> (key: ui.Key, shift: bool, found: bool) {
	for us, candidate in US_KEYS {
		if us.plain != 0 && us.plain == r {return candidate, false, true}
		if us.shifted != 0 && us.shifted == r {return candidate, true, true}
	}
	return .None, false, false
}

@(private, rodata)
MOD_NAMES := [ui.Mod]string {
	.Ctrl  = "ctrl",
	.Shift = "shift",
	.Alt   = "alt",
	.Super = "super",
}

// A real input event as a command of the format, for ODGX_RECORD. Not
// found for an event the format has no command for: a key release, a pointer
// leave or cancel, a button other than the left, an input method, a pinch, a
// drop, and window events.
record_command :: proc(event: ui.Event, allocator := context.temp_allocator) -> (c: Script_Command, found: bool) {
	#partial switch e in event {
	case ui.Pointer_Event:
		switch e.kind {
		case .Move:
			return {op = .Move, pos = e.pos}, true
		case .Down, .Up:
			if e.button != .Left {return {}, false}
			return {op = .Down if e.kind == .Down else .Up, pos = e.pos}, true
		case .Leave, .Cancel:
		}
	case ui.Scroll_Event:
		return {op = .Scroll, pos = e.pos, delta = e.delta}, true
	case ui.Text_Event:
		return {op = .Type, text = e.text}, true
	case ui.Key_Event:
		if !e.down || e.key == .None {return {}, false}
		// The router reads the text, not the modifiers: AltGr arrives as Ctrl+Alt.
		if e.text != "" {return {op = .Type, text = e.text}, true}
		b := strings.builder_make(allocator)
		for name, mod in MOD_NAMES {
			if mod in e.mods {fmt.sbprintf(&b, "%s-", name)}
		}
		strings.write_string(&b, US_KEYS[e.key].name)
		return {op = .Key, text = strings.to_string(b)}, true
	}
	return {}, false
}
