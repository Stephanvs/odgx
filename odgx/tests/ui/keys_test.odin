package ui_test

import "core:testing"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

// The framework defaults plus the test's own bindings, for Windows.
Keys :: struct {
	km: ui.Keymap,
	h:  uitest.Harness,
}

keys_init :: proc(k: ^Keys, size: ui.Logical, bindings: []struct {
		chord:       string,
		cmd:         Cmd,
		key_context: string,
	}) {
	ui.keymap_init(&k.km, .Windows)
	ui.keymap_add_defaults(&k.km)
	for b in bindings {
		err := ui.keymap_bind(&k.km, b.chord, b.cmd, b.key_context)
		assert(err == .None)
	}
	fixtures.init(&k.h, {size = size, keymap = &k.km, frame_ms = 10})
}

keys_destroy :: proc(k: ^Keys) {
	uitest.destroy(&k.h)
	ui.keymap_destroy(&k.km)
}

Chord_App :: struct {
	opened, killed: int,
}

chord_build :: proc(cx: ^ui.Context, s: ^Chord_App) {
	if ui.action(cx, Cmd.Open) {s.opened += 1}
	if ui.action(cx, Cmd.Kill) {s.killed += 1}
}

@(test)
a_chord_of_two_keystrokes_waits_for_the_second_and_then_fires :: proc(t: ^testing.T) {
	k: Keys
	keys_init(&k, {200, 100}, {{"ctrl-k ctrl-o", .Open, ""}, {"ctrl-k", .Kill, ""}})
	defer keys_destroy(&k)
	s: Chord_App
	uitest.run(&k.h, &s, chord_build)

	// The second frame runs at 10 ms; the wait ends 1 s later.
	uitest.key(&k.h, "ctrl-k")
	r := uitest.run(&k.h, &s, chord_build)
	testing.expect_value(t, s, Chord_App{})
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 1_010_000_000})

	uitest.key(&k.h, "ctrl-o")
	r = uitest.run(&k.h, &s, chord_build)
	testing.expect_value(t, s, Chord_App{opened = 1})
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

@(test)
a_chord_that_times_out_takes_the_shorter_binding :: proc(t: ^testing.T) {
	k: Keys
	keys_init(&k, {200, 100}, {{"ctrl-k ctrl-o", .Open, ""}, {"ctrl-k", .Kill, ""}})
	defer keys_destroy(&k)
	s: Chord_App
	uitest.run(&k.h, &s, chord_build)
	uitest.key(&k.h, "ctrl-k")
	uitest.run(&k.h, &s, chord_build)

	// The next frame runs at 920 ms, before the deadline at 1010 ms.
	uitest.advance(&k.h, 900)
	uitest.run(&k.h, &s, chord_build)
	testing.expect_value(t, s, Chord_App{})

	uitest.advance(&k.h, 80)
	r := uitest.run(&k.h, &s, chord_build)
	testing.expect_value(t, s, Chord_App{killed = 1})
	testing.expect_value(t, r.next, ui.Next_Frame{})

	// The wait is over, so "ctrl-o" alone matches nothing.
	uitest.key(&k.h, "ctrl-o")
	uitest.run(&k.h, &s, chord_build)
	testing.expect_value(t, s, Chord_App{killed = 1})
}

Find_App :: struct {
	field:  ui.Text_Field,
	open:   bool,
	killed: int,
}

// Open shows a field and focuses it.
find_build :: proc(cx: ^ui.Context, s: ^Find_App) {
	opening := ui.action(cx, Cmd.Open)
	if opening {s.open = true}
	if ui.action(cx, Cmd.Kill) {s.killed += 1}
	if s.open {example_style.field(cx, &s.field, placeholder = "Find", take_focus = opening)}
}

// The action a timed-out chord takes is built before the keys typed after it
// are routed, so they reach the field that action opened.
@(test)
a_key_typed_after_a_chord_times_out_goes_where_the_timeout_action_put_focus :: proc(t: ^testing.T) {
	k: Keys
	keys_init(&k, {300, 100}, {{"ctrl-k", .Open, ""}, {"ctrl-k ctrl-o", .Kill, ""}})
	defer keys_destroy(&k)
	s: Find_App
	uitest.run(&k.h, &s, find_build)
	uitest.key(&k.h, "ctrl-k")
	uitest.run(&k.h, &s, find_build)
	testing.expect(t, !s.open, "the chord waits for its second keystroke")

	uitest.advance(&k.h, 1500)
	uitest.type_text(&k.h, "x")
	uitest.run(&k.h, &s, find_build)
	testing.expect(t, s.open)
	testing.expect_value(t, ui.text_field_string(&s.field), "x")
	testing.expect_value(t, s.killed, 0)
}

Bubble_App :: struct {
	root, outer, inner: int,
}

// Three scopes ask for Save; a button sits in each.
bubble_build :: proc(cx: ^ui.Context, s: ^Bubble_App) {
	if ui.action(cx, Cmd.Save) {s.root += 1}
	if ui.v_flex(cx) {
		ui.key_context(cx, "Outer")
		if ui.action(cx, Cmd.Save) {s.outer += 1}
		if ui.v_flex(cx) {
			ui.key_context(cx, "Inner")
			if ui.action(cx, Cmd.Save) {s.inner += 1}
			test_button(cx, "Deep")
		}
		test_button(cx, "Shallow")
	}
	test_button(cx, "Top")
}

@(test)
an_action_reaches_the_innermost_scope_on_the_focus_path_that_asks_for_it_once :: proc(t: ^testing.T) {
	k: Keys
	keys_init(&k, {200, 200}, {{"ctrl-s", .Save, ""}})
	defer keys_destroy(&k)
	s: Bubble_App
	uitest.run(&k.h, &s, bubble_build)

	uitest.key(&k.h, "tab")
	uitest.key(&k.h, "ctrl-s")
	uitest.run(&k.h, &s, bubble_build)
	testing.expect_value(t, s, Bubble_App{inner = 1})

	uitest.key(&k.h, "tab")
	uitest.key(&k.h, "ctrl-s")
	uitest.run(&k.h, &s, bubble_build)
	testing.expect_value(t, s, Bubble_App{outer = 1, inner = 1})

	uitest.key(&k.h, "tab")
	uitest.key(&k.h, "ctrl-s")
	uitest.run(&k.h, &s, bubble_build)
	testing.expect_value(t, s, Bubble_App{root = 1, outer = 1, inner = 1})
}

@(test)
the_binding_of_the_innermost_key_context_on_the_focus_path_fires :: proc(t: ^testing.T) {
	k: Keys
	keys_init(&k, {200, 200}, {{"ctrl-s", .Save, ""}, {"ctrl-s", .Save_All, "Inner"}})
	defer keys_destroy(&k)
	s: Inner_App
	uitest.run(&k.h, &s, inner_build)

	uitest.key(&k.h, "tab") // Deep, inside Inner
	uitest.key(&k.h, "ctrl-s")
	uitest.run(&k.h, &s, inner_build)
	testing.expect_value(t, s, Inner_App{save_all = 1})

	uitest.key(&k.h, "tab") // Shallow, outside it
	uitest.key(&k.h, "ctrl-s")
	uitest.run(&k.h, &s, inner_build)
	testing.expect_value(t, s, Inner_App{save = 1, save_all = 1})
}

Inner_App :: struct {
	save, save_all: int,
}

inner_build :: proc(cx: ^ui.Context, s: ^Inner_App) {
	if ui.action(cx, Cmd.Save) {s.save += 1}
	if ui.action(cx, Cmd.Save_All) {s.save_all += 1}
	if ui.v_flex(cx) {
		ui.key_context(cx, "Inner")
		test_button(cx, "Deep")
	}
	test_button(cx, "Shallow")
}
