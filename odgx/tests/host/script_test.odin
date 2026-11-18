// The line format of TRELLIS_SCRIPT and TRELLIS_RECORD: parsing, writing, and
// turning real input into commands.
package host_test

import "core:testing"
import "trellis:host"
import "trellis:ui"

@(test)
a_script_parses_into_commands_in_order :: proc(t: ^testing.T) {
	source := "# hello, clicked once\r\nwait 500\r\n\r\nmove 210 146.5\nclick 210 146\nscroll 10 20 0 -120\ntype Hi there\nkey ctrl-k ctrl-o\ncapture 1-idle.png\nquit\n"
	commands, err, line := host.script_parse(source, context.temp_allocator)
	testing.expect_value(t, err, host.Script_Error.None)
	testing.expect_value(t, line, 0)
	want := []host.Script_Command {
		{op = .Wait, ms = 500},
		{op = .Move, pos = {210, 146.5}},
		{op = .Click, pos = {210, 146}},
		{op = .Scroll, pos = {10, 20}, delta = {0, -120}},
		{op = .Type, text = "Hi there"},
		{op = .Key, text = "ctrl-k ctrl-o"},
		{op = .Capture, text = "1-idle.png"},
		{op = .Quit},
	}
	if !testing.expect_value(t, len(commands), len(want)) {return}
	for c, i in commands {testing.expect_value(t, c, want[i])}
}

@(test)
a_bad_line_is_reported_with_its_number :: proc(t: ^testing.T) {
	cases := []struct {
		source: string,
		err:    host.Script_Error,
		line:   int,
	} {
		{"wait 10\nclik 1 2\n", .Unknown_Command, 2},
		{"move 1\n", .Bad_Arguments, 1},
		{"move 1 2 3\n", .Bad_Arguments, 1},
		{"\n\nwait -5\n", .Bad_Arguments, 3},
		{"wait soon\n", .Bad_Arguments, 1},
		{"capture\n", .Bad_Arguments, 1},
		{"quit now\n", .Bad_Arguments, 1},
		{"scroll 1 2 x 4\n", .Bad_Arguments, 1},
	}
	for c in cases {
		_, err, line := host.script_parse(c.source, context.temp_allocator)
		testing.expectf(t, err == c.err && line == c.line, "%q: got %v at line %d, want %v at line %d", c.source, err, line, c.err, c.line)
	}
}

@(test)
each_command_writes_the_line_it_parses_from :: proc(t: ^testing.T) {
	lines := []string{"wait 120", "move 210 146.5", "click 0 0", "down 3.25 4", "up 3.25 4", "scroll 10 20 0 -120", "type  two spaces", "key ctrl-shift-p", "capture out/a.png", "quit"}
	for line in lines {
		commands, err, _ := host.script_parse(line, context.temp_allocator)
		if !testing.expectf(t, err == .None && len(commands) == 1, "%q does not parse", line) {continue}
		testing.expect_value(t, host.script_format(commands[0]), line)
	}
}

@(test)
real_input_records_as_the_commands_that_replay_it :: proc(t: ^testing.T) {
	cases := []struct {
		event: ui.Event,
		line:  string,
	} {
		{ui.Pointer_Event{kind = .Move, pos = {12.5, 40}}, "move 12.5 40"},
		{ui.Pointer_Event{kind = .Down, pos = {12.5, 40}, button = .Left}, "down 12.5 40"},
		{ui.Pointer_Event{kind = .Up, pos = {13, 41}, button = .Left}, "up 13 41"},
		{ui.Scroll_Event{pos = {5, 6}, delta = {0, 30}}, "scroll 5 6 0 30"},
		{ui.Key_Event{key = .A, mods = {.Shift}, down = true, text = "A"}, "type A"},
		{ui.Key_Event{key = .S, mods = {.Ctrl}, down = true}, "key ctrl-s"},
		{ui.Key_Event{key = .P, mods = {.Ctrl, .Shift}, down = true}, "key ctrl-shift-p"},
		{ui.Key_Event{key = .Enter, down = true}, "key enter"},
		{ui.Key_Event{key = .Page_Down, mods = {.Alt}, down = true}, "key alt-pagedown"},
		{ui.Text_Event{text = "日本"}, "type 日本"},
		// AltGr arrives as Ctrl+Alt. The press types, so it is no shortcut.
		{ui.Key_Event{key = .Q, mods = {.Ctrl, .Alt}, down = true, text = "@"}, "type @"},
	}
	for c in cases {
		command, found := host.record_command(c.event)
		if !testing.expectf(t, found, "%v is not recorded", c.event) {continue}
		testing.expect_value(t, host.script_format(command), c.line)
	}

	ignored := []ui.Event {
		ui.Key_Event{key = .A, text = ""},
		ui.Pointer_Event{kind = .Leave, pos = {1, 1}},
		ui.Pointer_Event{kind = .Down, pos = {1, 1}, button = .Right},
		ui.Window_Event{kind = .Resized},
		ui.Ime_Event{kind = .Compose, text = "に"},
	}
	for event in ignored {
		_, found := host.record_command(event)
		testing.expectf(t, !found, "%v has no command, but one was recorded", event)
	}
}

@(test)
a_us_keyboard_types_each_printable_ascii_character_with_one_key :: proc(t: ^testing.T) {
	cases := []struct {
		r:     rune,
		key:   ui.Key,
		shift: bool,
	} {
		{'a', .A, false},
		{'Q', .Q, true},
		{'7', .Num_7, false},
		{'&', .Num_7, true},
		{' ', .Space, false},
		{'?', .Slash, true},
		{'"', .Apostrophe, true},
		{'~', .Grave, true},
	}
	for c in cases {
		key, shift, found := host.us_key_of(c.r)
		testing.expectf(t, found && key == c.key && shift == c.shift, "%q: got %v shift=%v found=%v", c.r, key, shift, found)
	}
	for r in ' ' ..= '~' {
		_, _, found := host.us_key_of(r)
		testing.expectf(t, found, "%q has no US key", r)
	}
	_, _, found := host.us_key_of('é')
	testing.expect(t, !found, "é has no key on a US keyboard")
}
