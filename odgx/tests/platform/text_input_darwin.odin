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
import "core:testing"
import NS "vendor:darwin/AppKit"
import "odgx:platform"
import "odgx:ui"

TEXT_INPUT_PROBE_VARIABLE :: "ODGX_TEXT_INPUT_PROBE"

@(test)
every_text_input_answer_agrees_right_after_each_call :: proc(t: ^testing.T) {
	run_text_input_probe(t, "agree")
}

@(test)
a_closed_window_leaves_no_text_input_storage :: proc(t: ^testing.T) {
	run_text_input_probe(t, "leak")
}

@(private = "file")
run_text_input_probe :: proc(t: ^testing.T, name: string) {
	environment, env_err := os.environ(context.allocator)
	testing.expect_value(t, env_err, nil)
	env := make([dynamic]string)
	append(&env, ..environment)
	append(&env, fmt.tprintf("%s=%s", TEXT_INPUT_PROBE_VARIABLE, name))
	self, path_err := os.get_executable_path(context.allocator)
	if !testing.expect_value(t, path_err, nil) {return}
	state, stdout, stderr, err := os.process_exec({command = {self}, env = env[:]}, context.allocator)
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
	case "agree":
		probe_agreement()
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

@(private = "file")
CARET :: ui.Rect{{40, 10}, {41, 30}}

// Every question an input method asks, answered at one moment.
@(private = "file")
Answers :: struct {
	has_marked: bool,
	marked:     NS.Range,
	selected:   NS.Range,
	rect_size:  NS.Size,
	actual:     NS.Range,
}

@(private = "file")
ask :: proc(view: ^NS.View) -> Answers {
	answers := Answers {
		has_marked = intrinsics.objc_send(bool, view, "hasMarkedText"),
		marked     = intrinsics.objc_send(NS.Range, view, "markedRange"),
		selected   = intrinsics.objc_send(NS.Range, view, "selectedRange"),
	}
	// The rectangle of the range the input method asks about first: the marked
	// range while there is one, else the selection.
	asked := answers.marked if answers.has_marked else answers.selected
	answers.actual = NOT_FOUND
	rect := intrinsics.objc_send(NS.Rect, view, "firstRectForCharacterRange:actualRange:", asked, &answers.actual)
	answers.rect_size = rect.size
	return answers
}

@(private = "file")
expect_answers :: proc(view: ^NS.View, what: string, marked: NS.Range, selected: NS.Range) {
	got := ask(view)
	want := Answers {
		has_marked = marked != NOT_FOUND,
		marked     = marked,
		selected   = selected,
		rect_size  = {f64(CARET.max.x - CARET.min.x), f64(CARET.max.y - CARET.min.y)},
		actual     = marked if marked != NOT_FOUND else selected,
	}
	expect(got == want, "%s: %v, want %v", what, got, want)
}

@(private = "file")
set_marked :: proc(view: ^NS.View, text: string, selected: NS.Range) {
	value := NS.String.alloc()->initWithOdinString(text)
	defer value->release()
	intrinsics.objc_send(nil, view, "setMarkedText:selectedRange:replacementRange:", value, selected, NOT_FOUND)
}

@(private = "file")
insert :: proc(view: ^NS.View, text: string) {
	value := NS.String.alloc()->initWithOdinString(text)
	defer value->release()
	intrinsics.objc_send(nil, view, "insertText:replacementRange:", value, NOT_FOUND)
}

// A field that holds a𝄞bc, five UTF-16 units because 𝄞 lies outside the Basic
// Multilingual Plane, and a composition at its start, in its middle after 𝄞,
// and at its end. Each call is followed at once by every question, with no
// pump and no frame in between, as an input method can ask.
@(private = "file")
probe_agreement :: proc() {
	p: platform.Platform
	if err := platform.init(&p, {app_name = "text_input_probe", hidden = true}); err != .None {
		expect(false, "platform.init: %v", err)
		return
	}
	defer platform.destroy(&p)
	w, open_err := platform.window_open(&p, {title = "text_input_probe", size = {256, 64}})
	if open_err != .None {
		expect(false, "platform.window_open: %v", open_err)
		return
	}
	defer platform.window_close(&p, w)
	view := (^NS.Window)(p.windows[w - 1].native)->contentView()
	out: [dynamic]platform.Event_Out
	defer delete(out)

	for at in ([?]NS.UInteger{0, 3, 5}) {
		place := fmt.tprintf("at %d", at)
		focused := ui.Window_Out{ime = {active = true, caret = CARET, selection_utf16 = {int(at), int(at)}}}
		platform.window_publish(&p, w, &focused)
		expect_answers(view, fmt.tprintf("%s, a field with no composition", place), NOT_FOUND, {at, 0})

		// か𝄞 is three units; its caret at its end.
		set_marked(view, "か𝄞", {3, 0})
		expect_answers(view, fmt.tprintf("%s, after setMarkedText か𝄞", place), {at, 3}, {at + 3, 0})
		set_marked(view, "かな", {1, 0})
		expect_answers(view, fmt.tprintf("%s, after setMarkedText かな with the caret after か", place), {at, 2}, {at + 1, 0})
		input_method_unmarks(view)
		expect_answers(view, fmt.tprintf("%s, after unmarkText", place), NOT_FOUND, {at + 2, 0})

		// The field now holds かな at `at`, and its caret follows it.
		set_marked(view, "𝄞", {0, 2})
		expect_answers(view, fmt.tprintf("%s, after setMarkedText 𝄞 selecting all of it", place), {at + 2, 2}, {at + 2, 2})
		insert(view, "仮名")
		expect_answers(view, fmt.tprintf("%s, after insertText 仮名", place), NOT_FOUND, {at + 4, 0})

		// A cancelled composition leaves the field as it was.
		set_marked(view, "x", {1, 0})
		expect_answers(view, fmt.tprintf("%s, after setMarkedText x", place), {at + 4, 1}, {at + 5, 0})
		set_marked(view, "", {0, 0})
		expect_answers(view, fmt.tprintf("%s, after setMarkedText of nothing", place), NOT_FOUND, {at + 4, 0})

		// Text an emoji picker inserts with no composition replaces the selection.
		insert(view, "😀")
		expect_answers(view, fmt.tprintf("%s, after insertText 😀", place), NOT_FOUND, {at + 6, 0})

		platform.pump(&p, 0, nil, &out)
		clear(&out)
	}

	// A composition replaces the selection: here 𝄞, units 1 to 3.
	selected := ui.Window_Out{ime = {active = true, caret = CARET, selection_utf16 = {3, 1}}}
	platform.window_publish(&p, w, &selected)
	expect_answers(view, "a selection of 𝄞", NOT_FOUND, {1, 2})
	set_marked(view, "か", {1, 0})
	expect_answers(view, "after setMarkedText か over a selection of 𝄞", {1, 1}, {2, 0})
	insert(view, "か")
	expect_answers(view, "after insertText か over a selection of 𝄞", NOT_FOUND, {2, 0})

	// A frame that shows the committed text agrees with the answers, and one
	// with no focused field ends them.
	committed := ui.Window_Out{ime = {active = true, caret = CARET, selection_utf16 = {2, 2}}}
	platform.window_publish(&p, w, &committed)
	expect_answers(view, "after a frame that shows the commit", NOT_FOUND, {2, 0})
	unfocused := ui.Window_Out{}
	platform.window_publish(&p, w, &unfocused)
	expect(!intrinsics.objc_send(bool, view, "hasMarkedText") && intrinsics.objc_send(NS.Range, view, "selectedRange") == NOT_FOUND, "with no focused field, the answers are %v", ask(view))
	platform.pump(&p, 0, nil, &out)
}

@(private = "file")
input_method_unmarks :: proc(view: ^NS.View) {
	intrinsics.objc_send(nil, view, "unmarkText")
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
		view := window->contentView()
		out := make([dynamic]platform.Event_Out, mem.dynamic_arena_allocator(&events_arena))
		focused := ui.Window_Out{ime = {active = true, caret = CARET}}
		platform.window_publish(&p, w, &focused)

		keys := NS.String.alloc()->initWithOdinString("a")
		event := NS.Event.keyEventWithType(.KeyDown, {}, {}, 0, window->windowNumber(), nil, keys, keys, false, 0x00)
		window->sendEvent(event)
		keys->release()
		platform.pump(&p, 0, nil, &out, mem.dynamic_arena_allocator(&events_arena))
		typed := false
		for e in out {
			if key, ok := e.event.(ui.Key_Event); ok && key.text == "a" {typed = true}
		}
		expect(typed, "the press of A typed nothing: %v", out[:])

		set_marked(view, "かな", {2, 0})
		platform.pump(&p, 0, nil, &out, mem.dynamic_arena_allocator(&events_arena))
		expect(intrinsics.objc_send(bool, view, "hasMarkedText"), "the composition かな did not start")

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
