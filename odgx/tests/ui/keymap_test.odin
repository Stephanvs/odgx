package ui_test

import "core:testing"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

Cmd :: enum {
	Save,
	Save_All,
	Run,
	Open,
	Kill,
	Toggle,
}

@(test)
chords_parse_to_their_keystrokes :: proc(t: ^testing.T) {
	Case :: struct {
		chord: string,
		os:    ui.OS,
		keys:  []ui.Keystroke,
	}
	cases := [?]Case {
		{"mod-shift-p", .Windows, {{.P, {.Ctrl, .Shift}}}},
		{"mod-shift-p", .Linux, {{.P, {.Ctrl, .Shift}}}},
		{"mod-shift-p", .Mac, {{.P, {.Super, .Shift}}}},
		{"ctrl-k ctrl-o", .Windows, {{.K, {.Ctrl}}, {.O, {.Ctrl}}}},
		{"Ctrl-Shift-Tab", .Windows, {{.Tab, {.Ctrl, .Shift}}}},
		{"control-option-[", .Mac, {{.Left_Bracket, {.Ctrl, .Alt}}}},
		{"cmd-alt-f12", .Windows, {{.F12, {.Super, .Alt}}}},
		{"win-1", .Linux, {{.Num_1, {.Super}}}},
		{"ctrl--", .Windows, {{.Minus, {.Ctrl}}}},
		{"-", .Windows, {{.Minus, {}}}},
		{"esc", .Windows, {{.Escape, {}}}},
		{"shift-pagedown", .Windows, {{.Page_Down, {.Shift}}}},
		{"  a   b  ", .Windows, {{.A, {}}, {.B, {}}}},
	}
	for c in cases {
		keys, n, err := ui.parse_chord(c.chord, c.os)
		testing.expectf(t, err == .None, "%q: %v", c.chord, err)
		testing.expectf(t, n == len(c.keys), "%q: %d keystrokes, want %d", c.chord, n, len(c.keys))
		for want, i in c.keys {
			testing.expectf(t, keys[i] == want, "%q keystroke %d: %v, want %v", c.chord, i, keys[i], want)
		}
	}
}

@(test)
a_bad_chord_is_an_error_and_binds_nothing :: proc(t: ^testing.T) {
	Case :: struct {
		chord: string,
		err:   ui.Keymap_Error,
	}
	cases := [?]Case {
		{"", .Empty_Chord},
		{"   ", .Empty_Chord},
		{"ctrl-", .Unknown_Key},
		{"ctrl-foo", .Unknown_Key},
		{"f13", .Unknown_Key},
		{"shift-!", .Unknown_Key},
		{"hyper-a", .Unknown_Modifier},
		{"ctrl--a", .Unknown_Modifier},
		{"a b c d e", .Chord_Too_Long},
	}
	km: ui.Keymap
	ui.keymap_init(&km, .Windows, max_bindings = 1)
	defer ui.keymap_destroy(&km)
	for c in cases {
		_, _, err := ui.parse_chord(c.chord, .Windows)
		testing.expectf(t, err == c.err, "%q: %v, want %v", c.chord, err, c.err)
		testing.expect_value(t, ui.keymap_bind(&km, c.chord, Cmd.Save), c.err)
	}
	testing.expect_value(t, len(km.bindings), 0)
	testing.expect_value(t, ui.keymap_bind(&km, "ctrl-s", Cmd.Save), ui.Keymap_Error.None)
	testing.expect_value(t, ui.keymap_bind(&km, "ctrl-shift-s", Cmd.Save_All), ui.Keymap_Error.Too_Many_Bindings)
	testing.expect_value(t, len(km.bindings), 1)
}

@(test)
a_later_binding_wins_and_a_prefix_waits_for_the_longer_chord :: proc(t: ^testing.T) {
	km: ui.Keymap
	ui.keymap_init(&km, .Windows)
	defer ui.keymap_destroy(&km)
	ui.keymap_bind(&km, "ctrl-s", Cmd.Save)
	ui.keymap_bind(&km, "ctrl-s", Cmd.Save_All)
	ui.keymap_bind(&km, "ctrl-k ctrl-o", Cmd.Open)

	ctrl_s := [1]ui.Keystroke{{.S, {.Ctrl}}}
	testing.expect_value(t, ui.keymap_match(&km, ctrl_s[:], nil), ui.Match(ui.Match_Full{ui.action_of(Cmd.Save_All)}))

	ctrl_k := [2]ui.Keystroke{{.K, {.Ctrl}}, {.O, {.Ctrl}}}
	testing.expect_value(t, ui.keymap_match(&km, ctrl_k[:1], nil), ui.Match(ui.Match_Partial{}))
	testing.expect_value(t, ui.keymap_match(&km, ctrl_k[:], nil), ui.Match(ui.Match_Full{ui.action_of(Cmd.Open)}))

	// With "ctrl-k" bound too, the wait carries what the prefix completes.
	ui.keymap_bind(&km, "ctrl-k", Cmd.Kill)
	testing.expect_value(t, ui.keymap_match(&km, ctrl_k[:1], nil), ui.Match(ui.Match_Partial{on_timeout = ui.action_of(Cmd.Kill)}))

	ctrl_x := [1]ui.Keystroke{{.X, {.Ctrl}}}
	testing.expect_value(t, ui.keymap_match(&km, ctrl_x[:], nil), nil)
}

@(test)
the_innermost_key_context_wins_over_outer_ones_and_the_global_level :: proc(t: ^testing.T) {
	km: ui.Keymap
	ui.keymap_init(&km, .Windows)
	defer ui.keymap_destroy(&km)
	ui.keymap_bind(&km, "enter", Cmd.Run, "Editor")
	ui.keymap_bind(&km, "enter", Cmd.Open, "Panel")
	ui.keymap_bind(&km, "enter", Cmd.Save)
	ui.keymap_bind(&km, "ctrl-k ctrl-o", Cmd.Kill)
	editor, panel := km.bindings[0].key_context, km.bindings[1].key_context

	enter := [1]ui.Keystroke{{.Enter, {}}}
	testing.expect_value(t, ui.keymap_match(&km, enter[:], {editor, panel}), ui.Match(ui.Match_Full{ui.action_of(Cmd.Run)}))
	testing.expect_value(t, ui.keymap_match(&km, enter[:], {panel, editor}), ui.Match(ui.Match_Full{ui.action_of(Cmd.Open)}))
	testing.expect_value(t, ui.keymap_match(&km, enter[:], {0, panel}), ui.Match(ui.Match_Full{ui.action_of(Cmd.Open)}))
	testing.expect_value(t, ui.keymap_match(&km, enter[:], nil), ui.Match(ui.Match_Full{ui.action_of(Cmd.Save)}))

	// A longer global binding does not hold up a full match in a context.
	ui.keymap_bind(&km, "ctrl-k", Cmd.Toggle, "Panel")
	ctrl_k := [1]ui.Keystroke{{.K, {.Ctrl}}}
	testing.expect_value(t, ui.keymap_match(&km, ctrl_k[:], {panel}), ui.Match(ui.Match_Full{ui.action_of(Cmd.Toggle)}))
	testing.expect_value(t, ui.keymap_match(&km, ctrl_k[:], nil), ui.Match(ui.Match_Partial{}))
}

Label_App :: struct {
	labels: [3]string,
}

label_build :: proc(cx: ^ui.Context, s: ^Label_App) {
	s.labels = {ui.binding_label(cx, Cmd.Toggle), ui.binding_label(cx, Cmd.Open), ui.binding_label(cx, Cmd.Kill)}
	example_style.keycaps(cx, Cmd.Toggle)
}

@(test)
a_binding_label_and_its_key_caps_follow_the_os :: proc(t: ^testing.T) {
	Case :: struct {
		os:     ui.OS,
		labels: [3]string,
		caps:   string,
	}
	cases := [?]Case {
		{.Windows, {"Ctrl+Shift+P", "Ctrl+K Ctrl+O", ""}, "Ctrl Shift P"},
		{.Linux, {"Ctrl+Shift+P", "Ctrl+K Ctrl+O", ""}, "Ctrl Shift P"},
		{.Mac, {"⇧⌘P", "⌘K ⌘O", ""}, "⇧ ⌘ P"},
	}
	for c in cases {
		km: ui.Keymap
		ui.keymap_init(&km, c.os)
		defer ui.keymap_destroy(&km)
		ui.keymap_bind(&km, "ctrl-p", Cmd.Toggle)
		ui.keymap_bind(&km, "mod-shift-p", Cmd.Toggle)
		ui.keymap_bind(&km, "mod-k mod-o", Cmd.Open)
		h: uitest.Harness
		fixtures.init(&h, {size = {300, 100}, os = c.os, keymap = &km})
		defer uitest.destroy(&h)
		s: Label_App
		uitest.run(&h, &s, label_build)
		testing.expect_value(t, s.labels, c.labels)
		caps, _ := uitest.find(&h, {role = .Group, contains = "P"})
		testing.expect_value(t, caps.text, c.caps)
	}
}
