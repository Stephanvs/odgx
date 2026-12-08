// The text input client's answers, and what a window's text input keeps after
// it closes. Like the platform probe in appkit_darwin.odin, each test runs this
// test program again with ODGX_TEXT_INPUT_PROBE set to the name of a probe, and
// an @(init) procedure runs that probe on the main thread and prints one line
// per check that failed.
package platform_test

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:testing"
import NS "vendor:darwin/AppKit"
import "odgx:platform"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

TEXT_INPUT_PROBE_VARIABLE :: "ODGX_TEXT_INPUT_PROBE"

@(test)
every_text_input_answer_follows_each_step_of_the_table :: proc(t: ^testing.T) {
	run_text_input_probe(t, "table")
}

@(test)
a_click_during_a_composition_in_real_text_fields :: proc(t: ^testing.T) {
	run_text_input_probe(t, "form")
}

@(test)
press_and_hold_is_off_for_this_process_and_written_nowhere :: proc(t: ^testing.T) {
	run_text_input_probe(t, "press_and_hold")
}

@(test)
a_closed_window_leaves_no_text_input_storage :: proc(t: ^testing.T) {
	run_text_input_probe(t, "leak")
}

@(private = "file")
run_text_input_probe :: proc(t: ^testing.T, name: string) {
	environment, env_err := os.environ(context.temp_allocator)
	testing.expect_value(t, env_err, nil)
	env := make([dynamic]string, context.temp_allocator)
	append(&env, ..environment)
	append(&env, fmt.tprintf("%s=%s", TEXT_INPUT_PROBE_VARIABLE, name))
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
text_input_probe_on_the_main_thread :: proc "contextless" () {
	context = runtime.default_context()
	name, found := os.lookup_env(TEXT_INPUT_PROBE_VARIABLE, context.temp_allocator)
	if !found || name == "" {return}
	switch name {
	case "table":
		probe_table()
	case "form":
		probe_form()
	case "press_and_hold":
		probe_press_and_hold()
	case "leak":
		probe_leak()
	case:
		expect(false, "no probe is named %q", name)
	}
	fmt.println("probe done")
	os.exit(0)
}

@(private = "file")
expect :: proc(ok: bool, format: string, args: ..any) {
	if ok {return}
	fmt.print("FAIL ")
	fmt.printfln(format, ..args)
}

@(private = "file")
NOT_FOUND :: NS.Range{location = NS.NotFound}

// The inputs of the record that the text input client answers from (Text_Input
// in platform/appkit_input_darwin.odin): the three AppKit calls that change
// text, a key press the window receives, and a frame the UI publishes.
@(private = "file")
Mark :: struct {
	text:        string,
	selected:    NS.Range,
	replacement: Maybe(NS.Range), // nil: NSNotFound, which is what typing sends
}

@(private = "file")
Insert :: struct {
	text:        string,
	replacement: Maybe(NS.Range),
}

@(private = "file")
Unmark :: struct {}

// A key press, sent to the window as AppKit delivers one, so it goes through
// interpretKeyEvents.
@(private = "file")
Press :: struct {
	characters: string,
	key_code:   u16,
}

// A press and a release of the left button, sent to the view as AppKit delivers
// them. `events` is what the platform must send for it, in order: "commit x",
// "text x", "down", and "up", joined by ", ".
@(private = "file")
Click :: struct {
	events: string,
}

@(private = "file")
Frame :: struct {
	field:     ui.Id, // 0: no field has the focus
	selection: [2]int,
	marked:    [2]int,
	caret:     ui.Rect,
	// How many of the last text and composition events the platform sent this
	// frame has not handled: 0 for a frame that is current.
	unhandled: int,
}

@(private = "file")
Step :: union {
	Mark,
	Insert,
	Unmark,
	Press,
	Click,
	Frame,
}

// What the seven queries answer after a step. hasMarkedText is true when
// `marked` is found. firstRectForCharacterRange gives `caret` for every range
// asked, with `caret_range` as its actual range. validAttributesForMarkedText,
// attributedSubstringForProposedRange, and characterIndexForPoint have one
// answer each, which every step checks too.
@(private = "file")
Want :: struct {
	marked:      NS.Range,
	selected:    NS.Range,
	caret:       ui.Rect, // in the view, y down
	caret_range: NS.Range,
}

@(private = "file")
Row :: struct {
	step: Step,
	want: Want,
}

@(private = "file")
Sequence :: struct {
	name: string,
	rows: []Row,
}

@(private = "file")
FIELD_A :: ui.Id(0xA1)
@(private = "file")
FIELD_B :: ui.Id(0xB2)
@(private = "file")
CARET_A :: ui.Rect{{10, 10}, {11, 30}}
@(private = "file")
CARET_B :: ui.Rect{{80, 40}, {81, 60}}
// Field A's caret after a frame drew a composition.
@(private = "file")
CARET_C :: ui.Rect{{30, 10}, {31, 30}}

// Field A holds a𝄞bc in the first three sequences: five UTF-16 units, because
// 𝄞 lies outside the Basic Multilingual Plane. Every range counts UTF-16 units.
@(private = "file")
SEQUENCES := [?]Sequence {
	{"a composition at the start of a field", {
		{Frame{field = FIELD_A, selection = {0, 0}, caret = CARET_A}, {NOT_FOUND, {0, 0}, CARET_A, {0, 0}}},
		{Mark{text = "か𝄞", selected = {3, 0}}, {{0, 3}, {3, 0}, CARET_A, {3, 0}}},
		{Mark{text = "かな", selected = {1, 0}}, {{0, 2}, {1, 0}, CARET_A, {1, 0}}},
		{Unmark{}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
		{Mark{text = "𝄞", selected = {0, 2}}, {{2, 2}, {2, 2}, CARET_A, {4, 0}}},
		{Insert{text = "仮名"}, {NOT_FOUND, {4, 0}, CARET_A, {4, 0}}},
		{Mark{text = "x", selected = {1, 0}}, {{4, 1}, {5, 0}, CARET_A, {5, 0}}},
		{Mark{text = "", selected = {0, 0}}, {NOT_FOUND, {4, 0}, CARET_A, {4, 0}}},
		{Insert{text = "😀"}, {NOT_FOUND, {6, 0}, CARET_A, {6, 0}}},
	}},
	{"a composition in the middle of a field, after 𝄞", {
		{Frame{field = FIELD_A, selection = {3, 3}, caret = CARET_A}, {NOT_FOUND, {3, 0}, CARET_A, {3, 0}}},
		{Mark{text = "か𝄞", selected = {3, 0}}, {{3, 3}, {6, 0}, CARET_A, {6, 0}}},
		{Mark{text = "かな", selected = {1, 0}}, {{3, 2}, {4, 0}, CARET_A, {4, 0}}},
		{Unmark{}, {NOT_FOUND, {5, 0}, CARET_A, {5, 0}}},
		{Mark{text = "𝄞", selected = {0, 2}}, {{5, 2}, {5, 2}, CARET_A, {7, 0}}},
		{Insert{text = "仮名"}, {NOT_FOUND, {7, 0}, CARET_A, {7, 0}}},
		{Mark{text = "x", selected = {1, 0}}, {{7, 1}, {8, 0}, CARET_A, {8, 0}}},
		{Mark{text = "", selected = {0, 0}}, {NOT_FOUND, {7, 0}, CARET_A, {7, 0}}},
		{Insert{text = "😀"}, {NOT_FOUND, {9, 0}, CARET_A, {9, 0}}},
	}},
	{"a composition at the end of a field", {
		{Frame{field = FIELD_A, selection = {5, 5}, caret = CARET_A}, {NOT_FOUND, {5, 0}, CARET_A, {5, 0}}},
		{Mark{text = "か𝄞", selected = {3, 0}}, {{5, 3}, {8, 0}, CARET_A, {8, 0}}},
		{Mark{text = "かな", selected = {1, 0}}, {{5, 2}, {6, 0}, CARET_A, {6, 0}}},
		{Unmark{}, {NOT_FOUND, {7, 0}, CARET_A, {7, 0}}},
		{Mark{text = "𝄞", selected = {0, 2}}, {{7, 2}, {7, 2}, CARET_A, {9, 0}}},
		{Insert{text = "仮名"}, {NOT_FOUND, {9, 0}, CARET_A, {9, 0}}},
		{Mark{text = "x", selected = {1, 0}}, {{9, 1}, {10, 0}, CARET_A, {10, 0}}},
		{Mark{text = "", selected = {0, 0}}, {NOT_FOUND, {9, 0}, CARET_A, {9, 0}}},
		{Insert{text = "😀"}, {NOT_FOUND, {11, 0}, CARET_A, {11, 0}}},
	}},
	{"a composition over a selection of 𝄞", {
		{Frame{field = FIELD_A, selection = {3, 1}, caret = CARET_A}, {NOT_FOUND, {1, 2}, CARET_A, {3, 0}}},
		{Mark{text = "か", selected = {1, 0}}, {{1, 1}, {2, 0}, CARET_A, {2, 0}}},
		{Insert{text = "か"}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
		{Frame{field = FIELD_A, selection = {2, 2}, caret = CARET_A}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
		{Frame{}, {NOT_FOUND, NOT_FOUND, {}, NOT_FOUND}},
	}},
	// Calls an input method makes, with frames that a UI would publish.
	{"replacement ranges, then a switch to another field, then a stale frame", {
		{Frame{field = FIELD_A, selection = {3, 5}, caret = CARET_A}, {NOT_FOUND, {3, 2}, CARET_A, {5, 0}}},
		{Mark{text = "ab", selected = {1, 1}}, {{3, 2}, {4, 1}, CARET_A, {5, 0}}},
		{Mark{text = "a😀bc", selected = {1, 2}}, {{3, 5}, {4, 2}, CARET_A, {6, 0}}},
		{Mark{text = "z", selected = {0, 1}}, {{3, 1}, {3, 1}, CARET_A, {4, 0}}},
		{Mark{text = "", selected = {0, 0}}, {NOT_FOUND, {3, 2}, CARET_A, {5, 0}}},
		{Unmark{}, {NOT_FOUND, {3, 2}, CARET_A, {5, 0}}},
		{Mark{text = "ab", selected = {2, 0}}, {{3, 2}, {5, 0}, CARET_A, {5, 0}}},
		// A range that is neither the composition nor the selection is applied
		// at the selection, which the composition holds.
		{Insert{text = "X", replacement = NS.Range{0, 1}}, {NOT_FOUND, {4, 0}, CARET_A, {4, 0}}},
		{Frame{field = FIELD_A, selection = {4, 4}, caret = CARET_A}, {NOT_FOUND, {4, 0}, CARET_A, {4, 0}}},
		{Mark{text = "x", selected = {1, 0}, replacement = NS.Range{0, 1}}, {{4, 1}, {5, 0}, CARET_A, {5, 0}}},
		{Frame{field = FIELD_B, selection = {0, 0}, caret = CARET_B}, {NOT_FOUND, {0, 0}, CARET_B, {0, 0}}},
		{Frame{}, {NOT_FOUND, NOT_FOUND, {}, NOT_FOUND}},
		{Frame{field = FIELD_B, selection = {3, 3}, caret = CARET_B}, {NOT_FOUND, {3, 0}, CARET_B, {3, 0}}},
		{Insert{text = "😀"}, {NOT_FOUND, {5, 0}, CARET_B, {5, 0}}},
		{Frame{field = FIELD_B, selection = {3, 3}, caret = CARET_B, unhandled = 1}, {NOT_FOUND, {5, 0}, CARET_B, {5, 0}}},
		{Mark{text = "xy", selected = {1, 0}}, {{5, 2}, {6, 0}, CARET_B, {6, 0}}},
		{Frame{field = FIELD_B, selection = {5, 5}, caret = CARET_B, unhandled = 1}, {{5, 2}, {6, 0}, CARET_B, {6, 0}}},
	}},
	{"a key typed and a stale frame before a composition", {
		{Frame{field = FIELD_B, selection = {5, 5}, caret = CARET_B}, {NOT_FOUND, {5, 0}, CARET_B, {5, 0}}},
		{Press{"a", 0x00}, {NOT_FOUND, {6, 0}, CARET_B, {6, 0}}},
		{Frame{field = FIELD_B, selection = {5, 5}, caret = CARET_B, unhandled = 1}, {NOT_FOUND, {6, 0}, CARET_B, {6, 0}}},
		{Mark{text = "z", selected = {1, 0}}, {{6, 1}, {7, 0}, CARET_B, {7, 0}}},
		{Frame{field = FIELD_B, selection = {6, 6}, caret = CARET_B, unhandled = 1}, {{6, 1}, {7, 0}, CARET_B, {7, 0}}},
	}},
	{"the rectangle of any range is the caret's", {
		{Frame{field = FIELD_A, selection = {2, 4}, caret = CARET_A}, {NOT_FOUND, {2, 2}, CARET_A, {4, 0}}},
		{Mark{text = "かな", selected = {1, 0}}, {{2, 2}, {3, 0}, CARET_A, {3, 0}}},
	}},
	{"a composition, then no focused field, then the first field again", {
		{Frame{field = FIELD_A, selection = {2, 2}, caret = CARET_A}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
		{Mark{text = "かな", selected = {2, 0}}, {{2, 2}, {4, 0}, CARET_A, {4, 0}}},
		{Frame{}, {NOT_FOUND, NOT_FOUND, {}, NOT_FOUND}},
		{Frame{field = FIELD_A, selection = {2, 2}, caret = CARET_A}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
	}},
	{"a composition in each of two fields in turn", {
		{Frame{field = FIELD_A, selection = {1, 1}, caret = CARET_A}, {NOT_FOUND, {1, 0}, CARET_A, {1, 0}}},
		{Mark{text = "か", selected = {1, 0}}, {{1, 1}, {2, 0}, CARET_A, {2, 0}}},
		{Frame{field = FIELD_B, selection = {4, 4}, caret = CARET_B}, {NOT_FOUND, {4, 0}, CARET_B, {4, 0}}},
		{Mark{text = "な", selected = {1, 0}}, {{4, 1}, {5, 0}, CARET_B, {5, 0}}},
		{Frame{field = FIELD_A, selection = {1, 1}, caret = CARET_A}, {NOT_FOUND, {1, 0}, CARET_A, {1, 0}}},
		{Mark{text = "に", selected = {1, 0}}, {{1, 1}, {2, 0}, CARET_A, {2, 0}}},
		{Insert{text = "に"}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
	}},
	{"a frame between setMarkedText and insertText", {
		{Frame{field = FIELD_A, selection = {3, 3}, caret = CARET_A}, {NOT_FOUND, {3, 0}, CARET_A, {3, 0}}},
		{Mark{text = "かな", selected = {2, 0}}, {{3, 2}, {5, 0}, CARET_A, {5, 0}}},
		{Frame{field = FIELD_A, selection = {5, 5}, marked = {3, 5}, caret = CARET_C}, {{3, 2}, {5, 0}, CARET_C, {5, 0}}},
		{Insert{text = "仮名"}, {NOT_FOUND, {5, 0}, CARET_C, {5, 0}}},
		{Frame{field = FIELD_A, selection = {5, 5}, caret = CARET_C}, {NOT_FOUND, {5, 0}, CARET_C, {5, 0}}},
	}},
	{"keys typed and published in order", {
		{Frame{field = FIELD_A, selection = {0, 0}, caret = CARET_A}, {NOT_FOUND, {0, 0}, CARET_A, {0, 0}}},
		{Press{"a", 0x00}, {NOT_FOUND, {1, 0}, CARET_A, {1, 0}}},
		{Frame{field = FIELD_A, selection = {1, 1}, caret = CARET_A}, {NOT_FOUND, {1, 0}, CARET_A, {1, 0}}},
		{Press{"b", 0x0B}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
		{Frame{field = FIELD_A, selection = {2, 2}, caret = CARET_A}, {NOT_FOUND, {2, 0}, CARET_A, {2, 0}}},
	}},
	{"a key typed, a stale frame, then current ones", {
		{Frame{field = FIELD_A, selection = {3, 3}, caret = CARET_A}, {NOT_FOUND, {3, 0}, CARET_A, {3, 0}}},
		{Press{"a", 0x00}, {NOT_FOUND, {4, 0}, CARET_A, {4, 0}}},
		{Frame{field = FIELD_A, selection = {3, 3}, caret = CARET_A, unhandled = 1}, {NOT_FOUND, {4, 0}, CARET_A, {4, 0}}},
		{Frame{field = FIELD_A, selection = {4, 4}, caret = CARET_A}, {NOT_FOUND, {4, 0}, CARET_A, {4, 0}}},
		// A click moved the caret.
		{Frame{field = FIELD_A, selection = {0, 0}, caret = CARET_A}, {NOT_FOUND, {0, 0}, CARET_A, {0, 0}}},
	}},
	// The frame of the click names field B but has not handled the composition
	// that began after it, which the UI gives to B.
	{"a click on another field, then a composition before the next frame", {
		{Frame{field = FIELD_A, selection = {6, 6}, caret = CARET_A}, {NOT_FOUND, {6, 0}, CARET_A, {6, 0}}},
		{Click{"down, up"}, {NOT_FOUND, {6, 0}, CARET_A, {6, 0}}},
		{Mark{text = "y", selected = {1, 0}}, {{6, 1}, {7, 0}, CARET_A, {7, 0}}},
		{Frame{field = FIELD_B, selection = {0, 0}, caret = CARET_B, unhandled = 1}, {{0, 1}, {1, 0}, CARET_B, {1, 0}}},
		{Frame{field = FIELD_B, selection = {1, 1}, marked = {0, 1}, caret = CARET_B}, {{0, 1}, {1, 0}, CARET_B, {1, 0}}},
		{Unmark{}, {NOT_FOUND, {1, 0}, CARET_B, {1, 0}}},
		{Frame{field = FIELD_B, selection = {1, 1}, caret = CARET_B}, {NOT_FOUND, {1, 0}, CARET_B, {1, 0}}},
	}},
	// The click commits the composition where it stands, so the caret it puts at
	// the start of the field lands in text with no composition.
	{"a click elsewhere in the same field during a composition", {
		{Frame{field = FIELD_A, selection = {5, 5}, caret = CARET_A}, {NOT_FOUND, {5, 0}, CARET_A, {5, 0}}},
		{Mark{text = "x", selected = {1, 0}}, {{5, 1}, {6, 0}, CARET_A, {6, 0}}},
		{Frame{field = FIELD_A, selection = {6, 6}, marked = {5, 6}, caret = CARET_C}, {{5, 1}, {6, 0}, CARET_C, {6, 0}}},
		{Click{"commit x, down, up"}, {NOT_FOUND, {6, 0}, CARET_C, {6, 0}}},
		{Frame{field = FIELD_A, selection = {0, 0}, caret = CARET_A}, {NOT_FOUND, {0, 0}, CARET_A, {0, 0}}},
	}},
	{"a click on another field during a composition", {
		{Frame{field = FIELD_A, selection = {5, 5}, caret = CARET_A}, {NOT_FOUND, {5, 0}, CARET_A, {5, 0}}},
		{Mark{text = "x", selected = {1, 0}}, {{5, 1}, {6, 0}, CARET_A, {6, 0}}},
		{Click{"commit x, down, up"}, {NOT_FOUND, {6, 0}, CARET_A, {6, 0}}},
		{Frame{field = FIELD_B, selection = {0, 0}, caret = CARET_B}, {NOT_FOUND, {0, 0}, CARET_B, {0, 0}}},
		{Mark{text = "y", selected = {1, 0}}, {{0, 1}, {1, 0}, CARET_B, {1, 0}}},
	}},
}

// Each sequence in a window of its own, so it starts from an empty record.
// After every step the probe pumps, keeps the serials of the text and
// composition events it got, and asks every query.
@(private = "file")
probe_table :: proc() {
	p: platform.Platform
	if err := platform.init(&p, {app_name = "text_input_probe", hidden = true}); err != .None {
		expect(false, "platform.init: %v", err)
		return
	}
	defer platform.destroy(&p)
	commit_on_discard()
	for sequence in SEQUENCES {
		w, open_err := platform.window_open(&p, {title = "text_input_probe", size = {256, 80}})
		if open_err != .None {
			expect(false, "%s: platform.window_open: %v", sequence.name, open_err)
			return
		}
		window := (^NS.Window)(p.windows[w - 1].native)
		out: [dynamic]platform.Event_Out
		serials: [dynamic]u64
		for row, i in sequence.rows {
			place := fmt.tprintf("%s, step %d %v", sequence.name, i + 1, row.step)
			discarded := discards
			take_step(&p, w, window, row.step, serials[:])
			platform.pump(&p, 0, nil, &out, context.temp_allocator)
			for e in out {
				if serial := serial_of(e.event); serial != 0 {append(&serials, serial)}
			}
			if click, ok := row.step.(Click); ok {
				sent := text_and_button_events(out[:])
				expect(sent == click.events, "%s: the platform sent %q, want %q", place, sent, click.events)
				// The input context hears of the commit only when there was one.
				want_discards := discarded + (1 if strings.has_prefix(click.events, "commit") else 0)
				expect(discards == want_discards, "%s: the input context was told to discard %d times, want %d", place, discards - discarded, want_discards - discarded)
			}
			clear(&out)
			check_answers(place, window, row.want)
		}
		delete(out)
		delete(serials)
		platform.window_close(&p, w)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
take_step :: proc(p: ^platform.Platform, w: platform.Window, window: ^NS.Window, step: Step, serials: []u64) {
	view := window->contentView()
	switch s in step {
	case Mark:
		text := NS.String.alloc()->initWithOdinString(s.text)
		defer text->release()
		intrinsics.objc_send(nil, view, "setMarkedText:selectedRange:replacementRange:", text, s.selected, s.replacement.? or_else NOT_FOUND)
	case Insert:
		text := NS.String.alloc()->initWithOdinString(s.text)
		defer text->release()
		intrinsics.objc_send(nil, view, "insertText:replacementRange:", text, s.replacement.? or_else NOT_FOUND)
	case Unmark:
		intrinsics.objc_send(nil, view, "unmarkText")
	case Press:
		characters := NS.String.alloc()->initWithOdinString(s.characters)
		defer characters->release()
		window->sendEvent(NS.Event.keyEventWithType(.KeyDown, {}, {}, 0, window->windowNumber(), nil, characters, characters, false, s.key_code))
	case Click:
		click(window, {20, 20})
	case Frame:
		handled: u64
		if count := len(serials) - s.unhandled; count > 0 {handled = serials[count - 1]}
		out := ui.Window_Out {
			ime = {
				active = s.field != 0,
				caret = s.caret,
				selection_utf16 = s.selection,
				marked_utf16 = s.marked,
				field = s.field,
				handled_serial = handled,
			},
		}
		platform.window_publish(p, w, &out)
	}
}

@(private = "file")
serial_of :: proc(event: ui.Event) -> u64 {
	#partial switch e in event {
	case ui.Key_Event:
		return e.serial
	case ui.Text_Event:
		return e.serial
	case ui.Ime_Event:
		return e.serial
	}
	return 0
}

// A press and a release of the left button at `at`, in the view's logical
// pixels with y down, sent to the view itself.
@(private = "file")
click :: proc(window: ^NS.Window, at: ui.Logical) {
	view := window->contentView()
	point := NS.Point{f64(at.x), view->bounds().size.height - f64(at.y)}
	down := NS.Event.mouseEventWithType(.LeftMouseDown, point, {}, 0, window->windowNumber(), nil, 0, 1, 1)
	intrinsics.objc_send(nil, view, "mouseDown:", down)
	up := NS.Event.mouseEventWithType(.LeftMouseUp, point, {}, 0, window->windowNumber(), nil, 0, 1, 1)
	intrinsics.objc_send(nil, view, "mouseUp:", up)
}

// The commits, text, presses, and releases among `out`, in the words of
// Click.events.
@(private = "file")
text_and_button_events :: proc(out: []platform.Event_Out) -> string {
	words := make([dynamic]string, context.temp_allocator)
	for e in out {
		#partial switch event in e.event {
		case ui.Ime_Event:
			if event.kind == .Commit {append(&words, fmt.tprintf("commit %s", event.text))}
		case ui.Text_Event:
			append(&words, fmt.tprintf("text %s", event.text))
		case ui.Pointer_Event:
			#partial switch event.kind {
			case .Down:
				append(&words, "down")
			case .Up:
				append(&words, "up")
			}
		}
	}
	return strings.join(words[:], ", ", context.temp_allocator)
}

// How many times an input context was told to discard its marked text.
@(private = "file")
discards: int

// Stands in for NSTextInputContext's discardMarkedText with an input method
// that commits "!" while it discards, as some do. The platform must drop it.
@(private = "file")
commit_on_discard :: proc() {
	discard :: proc "c" (self: NS.id, cmd: ObjC.SEL) {
		context = runtime.default_context()
		discards += 1
		client := intrinsics.objc_send(^NS.Object, (^NS.Object)(self), "client")
		text := NS.String.alloc()->initWithOdinString("!")
		defer text->release()
		intrinsics.objc_send(nil, client, "insertText:replacementRange:", text, NOT_FOUND)
	}
	ObjC.class_replaceMethod(intrinsics.objc_find_class("NSTextInputContext"), intrinsics.objc_find_selector("discardMarkedText"), ObjC.IMP(rawptr(discard)), "v@:")
}

// What attributedSubstringForProposedRange leaves in its actual range when it
// does not write it.
@(private = "file")
UNTOUCHED :: NS.Range{61, 62}

@(private = "file")
check_answers :: proc(place: string, window: ^NS.Window, want: Want) {
	view := window->contentView()
	has_marked := intrinsics.objc_send(bool, view, "hasMarkedText")
	marked := intrinsics.objc_send(NS.Range, view, "markedRange")
	selected := intrinsics.objc_send(NS.Range, view, "selectedRange")
	expect(has_marked == (want.marked != NOT_FOUND), "%s: hasMarkedText is %v", place, has_marked)
	expect(marked == want.marked, "%s: markedRange is %s, want %s", place, range_text(marked), range_text(want.marked))
	expect(selected == want.selected, "%s: selectedRange is %s, want %s", place, range_text(selected), range_text(want.selected))

	attributes := intrinsics.objc_send(^NS.Array, view, "validAttributesForMarkedText")
	expect(attributes != nil && attributes->count() == 0, "%s: validAttributesForMarkedText is not an empty array", place)
	substring_range := UNTOUCHED
	substring := intrinsics.objc_send(NS.id, view, "attributedSubstringForProposedRange:actualRange:", selected, &substring_range)
	expect(substring == nil && substring_range == UNTOUCHED, "%s: attributedSubstringForProposedRange gave %v and %s", place, substring, range_text(substring_range))
	index := intrinsics.objc_send(NS.UInteger, view, "characterIndexForPoint:", NS.Point{20, 20})
	expect(index == NS.NotFound, "%s: characterIndexForPoint is %d", place, index)

	// The range an input method asks first, then one before the caret, one at
	// offset 5, and one past any text.
	for asked in ([4]NS.Range{marked if has_marked else selected, {0, 1}, {5, 0}, {500, 10}}) {
		actual := UNTOUCHED
		rect := intrinsics.objc_send(NS.Rect, view, "firstRectForCharacterRange:actualRange:", asked, &actual)
		caret := in_view(window, rect)
		expect(caret == want.caret, "%s: firstRectForCharacterRange of %s is %v, want %v", place, range_text(asked), caret, want.caret)
		expect(actual == want.caret_range, "%s: firstRectForCharacterRange of %s gives the actual range %s, want %s", place, range_text(asked), range_text(actual), range_text(want.caret_range))
	}
}

// A rectangle on the screen, in the view's logical pixels with y down.
@(private = "file")
in_view :: proc(window: ^NS.Window, on_screen: NS.Rect) -> ui.Rect {
	r := window->convertRectFromScreen(on_screen)
	height := window->contentView()->bounds().size.height
	return {{f32(r.origin.x), f32(height - r.origin.y - r.size.height)}, {f32(r.origin.x + r.size.width), f32(height - r.origin.y)}}
}

@(private = "file")
range_text :: proc(r: NS.Range) -> string {
	if r.location == NS.NotFound {return "{NotFound}"}
	return fmt.tprintf("{{%d, %d}}", r.location, r.length)
}

@(private = "file")
Form :: struct {
	a, b: ui.Text_Field,
}

@(private = "file")
build_form :: proc(cx: ^ui.Context, form: ^Form) {
	if ui.v_flex(cx, {gap = 8}) {
		ui.text_field(cx, &form.a, name = "A", style = {w = ui.px(150), h = ui.px(24), font = .Mono, text_size = 10})
		ui.text_field(cx, &form.b, name = "B", style = {w = ui.px(150), h = ui.px(24), font = .Mono, text_size = 10})
	}
}

// Moves what the platform sent into the harness's queue, then runs frames and
// publishes each one to the platform, as the host does, until the queue is
// empty. A frame may take only some of the queue, and the platform then sees
// each frame in turn.
@(private = "file")
settle :: proc(p: ^platform.Platform, w: platform.Window, h: ^uitest.Harness, form: ^Form) {
	out := make([dynamic]platform.Event_Out, context.temp_allocator)
	platform.pump(p, 0, nil, &out, context.temp_allocator)
	for e in out {
		if e.window != w {continue}
		#partial switch event in e.event {
		case ui.Key_Event:
			if event.down {uitest.send(h, event)}
		case ui.Pointer_Event, ui.Text_Event, ui.Ime_Event:
			uitest.send(h, e.event)
		}
	}
	for _ in 0 ..< 32 {
		input := ui.Frame_Input{time_ns = h.time_ns, events = h.queue[:], size = h.size, scale = h.scale, active = true}
		r := ui.frame(&h.cx, input, cast(ui.Build_Proc)build_form, form)
		h.last = r
		remove_range(&h.queue, 0, r.taken)
		h.time_ns += 16_000_000
		platform.window_publish(p, w, r.out)
		if len(h.queue) == 0 {return}
	}
	expect(false, "32 frames left %d events in the queue", len(h.queue))
}

// The two findings of the third review on real text fields: a click in the
// field being composed in, a click on another field followed at once by a
// composition, and a click on another field during a composition. The input
// context commits "!" while it discards, which must reach no field.
@(private = "file")
probe_form :: proc() {
	p: platform.Platform
	if err := platform.init(&p, {app_name = "text_input_probe", hidden = true}); err != .None {
		expect(false, "platform.init: %v", err)
		return
	}
	defer platform.destroy(&p)
	commit_on_discard()
	w, open_err := platform.window_open(&p, {title = "text_input_probe", size = {256, 80}})
	if open_err != .None {
		expect(false, "platform.window_open: %v", open_err)
		return
	}
	window := (^NS.Window)(p.windows[w - 1].native)
	view := window->contentView()
	h: uitest.Harness
	fixtures.init(&h, {size = {256, 80}})
	defer uitest.destroy(&h)
	form: Form
	settle(&p, w, &h, &form)
	uitest.key(&h, "tab")
	settle(&p, w, &h, &form)
	field_a := h.last.out.ime.field
	expect(field_a != 0, "Tab focused no field")
	take_step(&p, w, window, Insert{text = "abcde"}, nil)
	settle(&p, w, &h, &form)
	take_step(&p, w, window, Mark{text = "x", selected = {1, 0}}, nil)
	settle(&p, w, &h, &form)
	a, _ := uitest.find(&h, {name = "A", role = .Text_Field})
	b, _ := uitest.find(&h, {name = "B", role = .Text_Field})

	click(window, {a.rect.min.x + 1, a.rect.min.y + 8})
	settle(&p, w, &h, &form)
	place := "a click at the start of A while x is composed at its end"
	expect(ui.text_field_string(&form.a) == "abcdex", "%s: A holds %q, want \"abcdex\"", place, ui.text_field_string(&form.a))
	expect_state(place, view, &h, field_a, NOT_FOUND, {0, 0})

	click(window, (b.rect.min + b.rect.max) / 2)
	take_step(&p, w, window, Mark{text = "y", selected = {1, 0}}, nil)
	settle(&p, w, &h, &form)
	field_b := h.last.out.ime.field
	place = "a click on B and a composition of y before the next frame"
	expect(field_b != 0 && field_b != field_a, "%s: the frame names field %d, and A is %d", place, field_b, field_a)
	expect_state(place, view, &h, field_b, {0, 1}, {1, 0})
	take_step(&p, w, window, Unmark{}, nil)
	settle(&p, w, &h, &form)
	place = "y accepted in B"
	expect(ui.text_field_string(&form.b) == "y", "%s: B holds %q, want \"y\"", place, ui.text_field_string(&form.b))
	expect_state(place, view, &h, field_b, NOT_FOUND, {1, 0})

	click(window, {a.rect.max.x - 2, a.rect.min.y + 8})
	settle(&p, w, &h, &form)
	take_step(&p, w, window, Mark{text = "z", selected = {1, 0}}, nil)
	settle(&p, w, &h, &form)
	click(window, (b.rect.min + b.rect.max) / 2)
	settle(&p, w, &h, &form)
	place = "a click on B while z is composed at the end of A"
	expect(ui.text_field_string(&form.a) == "abcdexz", "%s: A holds %q, want \"abcdexz\"", place, ui.text_field_string(&form.a))
	expect(ui.text_field_string(&form.b) == "y", "%s: B holds %q, want \"y\"", place, ui.text_field_string(&form.b))
	expect_state(place, view, &h, field_b, NOT_FOUND, {1, 0})
	platform.window_close(&p, w)
}

// What the UI's last frame and the text input client say after a step.
@(private = "file")
expect_state :: proc(place: string, view: ^NS.View, h: ^uitest.Harness, field: ui.Id, marked, selected: NS.Range) {
	ime := h.last.out.ime
	expect(ime.field == field, "%s: the frame names field %d, want %d", place, ime.field, field)
	ui_marked := NOT_FOUND if ime.marked_utf16[1] == ime.marked_utf16[0] else NS.Range{NS.UInteger(ime.marked_utf16[0]), NS.UInteger(ime.marked_utf16[1] - ime.marked_utf16[0])}
	ui_selected := NS.Range{NS.UInteger(ime.selection_utf16[0]), NS.UInteger(ime.selection_utf16[1] - ime.selection_utf16[0])}
	expect(ui_marked == marked, "%s: the UI shows the composition at %s, want %s", place, range_text(ui_marked), range_text(marked))
	expect(ui_selected == selected, "%s: the UI's selection is %s, want %s", place, range_text(ui_selected), range_text(selected))
	client_marked := intrinsics.objc_send(NS.Range, view, "markedRange")
	client_selected := intrinsics.objc_send(NS.Range, view, "selectedRange")
	expect(intrinsics.objc_send(bool, view, "hasMarkedText") == (marked != NOT_FOUND), "%s: hasMarkedText disagrees with the UI", place)
	expect(client_marked == marked, "%s: markedRange is %s, want %s", place, range_text(client_marked), range_text(marked))
	expect(client_selected == selected, "%s: selectedRange is %s, want %s", place, range_text(client_selected), range_text(selected))
}

// The default is registered for this process. The global domain, which
// `defaults read -g` shows, holds what it held before.
@(private = "file")
probe_press_and_hold :: proc() {
	defaults := NS.UserDefaults.standardUserDefaults()
	key := NS.String.alloc()->initWithOdinString("ApplePressAndHoldEnabled")
	defer key->release()
	global_before := global_value(defaults, key)
	p: platform.Platform
	if err := platform.init(&p, {app_name = "text_input_probe", hidden = true}); err != .None {
		expect(false, "platform.init: %v", err)
		return
	}
	defer platform.destroy(&p)
	registered := defaults->volatileDomainForName(NS.RegistrationDomain)->objectForKey(NS.id(key))
	expect(registered != nil && !(^NS.Number)(registered)->boolValue(), "the registration domain holds %s for ApplePressAndHoldEnabled, want 0", description(registered))
	expect(!defaults->boolForKey(key), "the defaults of the process answer %s for ApplePressAndHoldEnabled", description(defaults->objectForKey(key)))
	global_after := global_value(defaults, key)
	expect(global_after == global_before, "the global domain holds %s for ApplePressAndHoldEnabled, and held %s before", global_after, global_before)
	fmt.printfln("global domain before %s, after %s; registration domain %s", global_before, global_after, description(registered))
}

@(private = "file")
global_value :: proc(defaults: ^NS.UserDefaults, key: ^NS.String) -> string {
	domain := defaults->persistentDomainForName(NS.GlobalDomain)
	if domain == nil {return "nothing"}
	return description(domain->objectForKey(NS.id(key)))
}

@(private = "file")
description :: proc(object: NS.id) -> string {
	if object == nil {return "nothing"}
	return strings.clone(intrinsics.objc_send(^NS.String, (^NS.Object)(object), "description")->odinString(), context.temp_allocator)
}

// Opens a window, types a key through the input method, starts a composition,
// closes the window, and destroys the platform, all with a tracking allocator.
// Event text goes to an allocator of its own, which the probe frees.
@(private = "file")
probe_leak :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	events_arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&events_arena)
	defer mem.dynamic_arena_destroy(&events_arena)
	{
		context.allocator = mem.tracking_allocator(&track)
		p: platform.Platform
		if err := platform.init(&p, {app_name = "text_input_probe", hidden = true}); err != .None {
			expect(false, "platform.init: %v", err)
			return
		}
		w, open_err := platform.window_open(&p, {title = "text_input_probe", size = {256, 64}})
		if open_err != .None {
			expect(false, "platform.window_open: %v", open_err)
			platform.destroy(&p)
			return
		}
		window := (^NS.Window)(p.windows[w - 1].native)
		out := make([dynamic]platform.Event_Out, mem.dynamic_arena_allocator(&events_arena))
		focused := ui.Window_Out{ime = {active = true, caret = CARET_A, field = FIELD_A}}
		platform.window_publish(&p, w, &focused)

		take_step(&p, w, window, Press{"a", 0x00}, nil)
		platform.pump(&p, 0, nil, &out, mem.dynamic_arena_allocator(&events_arena))
		typed := false
		for e in out {
			if key, ok := e.event.(ui.Key_Event); ok && key.text == "a" {typed = true}
		}
		expect(typed, "the press of A typed nothing: %v", out[:])

		take_step(&p, w, window, Mark{text = "かな", selected = {2, 0}}, nil)
		platform.pump(&p, 0, nil, &out, mem.dynamic_arena_allocator(&events_arena))
		expect(intrinsics.objc_send(bool, window->contentView(), "hasMarkedText"), "the composition かな did not start")

		platform.window_close(&p, w)
		platform.destroy(&p)
	}
	for _, entry in track.allocation_map {
		expect(false, "%d bytes allocated at %v were not freed", entry.size, entry.location)
	}
	for entry in track.bad_free_array {
		expect(false, "a bad free of %p at %v", entry.memory, entry.location)
	}
}
