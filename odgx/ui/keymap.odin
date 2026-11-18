package ui

import "base:intrinsics"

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
	unimplemented()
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
	// Selection in lists, menus, pickers.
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
}

// Contexts declared by built-in widgets, and the one pickers use.
CTX_TEXT_INPUT :: "TextInput" // text_field
CTX_LIST :: "List" // uniform_list
CTX_MENU :: "Menu" // context_menu
CTX_PICKER :: "Picker" // declared by the application on a palette's container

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
	unimplemented()
}

keymap_destroy :: proc(km: ^Keymap) {
	unimplemented()
}

// The framework's bindings for km.os. Global: tab and shift-tab (Focus_Next,
// Focus_Prev), escape (Cancel), space and enter (Activate). TextInput: arrows,
// word and line moves with their shift variants, backspace and delete, mod-a,
// mod-c, mod-x, mod-v, mod-z, mod-shift-z, enter (Confirm). List, Menu, Picker:
// up and down (Select_Prev, Select_Next), page up and down, home and end,
// enter (Confirm). Applications bind after this so their bindings win.
keymap_add_defaults :: proc(km: ^Keymap) {
	unimplemented()
}

// Parses `chord` ("mod-shift-p", "ctrl-k ctrl-o") and appends a binding.
// Chords come from code or from a user's keymap file, so a bad chord is an
// error value, not an assertion. "mod" is Ctrl, or Cmd on macOS.
keymap_bind :: proc(km: ^Keymap, chord: string, a: $A, key_context := "") -> Keymap_Error where intrinsics.type_is_enum(A) {
	unimplemented()
}

// Pure.
parse_chord :: proc(chord: string, os: OS) -> (keys: [MAX_CHORD]Keystroke, n: int, err: Keymap_Error) {
	unimplemented()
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
	unimplemented()
}

// Declares that the current scope handles `a` and reports whether `a` was
// routed here this frame. The scope is the nearest open Dispatch box (one with
// a key context, a focus stop, or a focus scope), else the root.
//
// Global commands are therefore read at the root, before any context box opens;
// a list's Confirm is read inside the list. Each routed action is reported
// once, in the first build pass.
action :: proc(cx: ^Context, a: $A) -> bool where intrinsics.type_is_enum(A) {
	// box := nearest_dispatch_box(cx)
	// append(&cx.curr.routing.handlers, Handler{box.index, action_of(a)})   routing input for the next frame
	// for r in cx.routed.actions[:cx.routed.action_count] {
	//     if r.action == action_of(a) && r.target == box.id { cx.curr.consumed_input = true; return true }
	// }
	// return false
	unimplemented()
}

// Names the key context of the current box and makes it a Dispatch box.
key_context :: proc(cx: ^Context, name: string) {
	unimplemented()
}

// The chord bound to `a`, formatted for this OS: "Ctrl+Shift+P", or "⇧⌘P" on
// macOS. Empty when nothing is bound. The last binding wins, as in matching.
binding_label :: proc(cx: ^Context, a: $A, allocator := context.temp_allocator) -> string where intrinsics.type_is_enum(A) {
	unimplemented()
}
