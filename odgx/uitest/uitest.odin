// Package uitest drives a ui.Context with synthetic input: no window, no GPU,
// no OS. It calls the same ui.frame the host calls, with the real fonts and the
// portable rasterizer (so layout is identical on every OS), a clock that moves
// only when the test moves it, and an in-memory clipboard.
//
// It reads results from the frame the user would have seen: the box tree with
// roles, names, text, rects, and focus (find, find_all, dump_tree), the draw
// list (dump_draw, last_draw), and the clipboard. For pixels, hand last_draw to
// gpu.capture_list, which renders on the software adapter, or to
// gpu.reference_render, which needs no GPU at all.
package uitest

import "trellis:draw"
import "trellis:text"
import "trellis:ui"

Desc :: struct {
	size:   ui.Logical, // zero = 1280 x 800
	scale:  f32, // zero = 1
	os:     ui.OS, // chrome and key-label conventions; zero = Windows
	keymap: ^ui.Keymap, // nil = the framework defaults
	theme:  ^ui.Theme, // nil = One Dark
	fonts:  ^text.Font_Set, // nil = the embedded fonts only: no system fallback, so results never depend on the machine
	icon_font: []u8, // the application's icon font, added to the harness's own font set; empty = none; ignored when `fonts` is given
	store:  ^draw.Retained_Store, // nil = an internal store
	frame_ms: f32, // time each frame advances the clock; zero = 1000/60
}

Harness :: struct {
	desc:           Desc,
	cx:             ui.Context,
	text_system:    text.System,
	fonts:          text.Font_Set,
	theme:          ui.Theme,
	keymap:         ui.Keymap,
	store:          draw.Retained_Store,
	time_ns:        i64,
	size:           ui.Logical, // the window's size now: desc.size until `resize` changes it
	scale:          f32,
	queue:          [dynamic]ui.Event,
	pointer:        ui.Logical,
	clipboard:      string,
	presented_hash: u64,
	last:           ui.Frame_Result,
}

// Fonts that fail to load or a context that cannot allocate end the test with a
// message: a broken environment, not a result to assert on.
init :: proc(h: ^Harness, desc := Desc{}) {
	unimplemented()
}

destroy :: proc(h: ^Harness) {
	unimplemented()
}

// Runs frames until the queue is empty, at least one, the way the host would:
// one frame per discrete event. Each frame advances the clock by frame_ms.
// Answers the frame's actions itself: Clipboard_Write sets the clipboard,
// Clipboard_Read queues a Clipboard_Event. Returns the last frame's result.
//
// Every test also checks the build procedure it drives. The harness sets
// Context_Desc.checks, and a frame that reports a ui.Finding ends the test with
// that finding and its call site. A build that is not repeatable makes every
// assertion after it unreliable, so the test stops there instead of going on.
run :: proc(h: ^Harness, user: ^$T, build: proc(cx: ^ui.Context, user: ^T)) -> ui.Frame_Result {
	// for {
	//     r := ui.frame(&h.cx, {h.time_ns, h.queue[:], h.size, h.scale, true, false, h.presented_hash},
	//                   transmute(ui.Build_Proc)build, rawptr(user))
	//     ensure(len(r.findings) == 0, the first finding, formatted with its loc)
	//     remove h.queue[:r.taken]; if r.present { h.presented_hash = r.hash }
	//     answer r.actions; h.time_ns += frame_ns
	//     if len(h.queue) == 0 { return r }
	// }
	unimplemented()
}

// Moves the clock without running a frame (tooltip delays, chord timeouts,
// caret blink). The next run sees the new time.
advance :: proc(h: ^Harness, ms: i64) {
	unimplemented()
}

pointer_move :: proc(h: ^Harness, pos: ui.Logical) {
	unimplemented()
}

// Queues a move to the center of `target`, then a press and a release.
click :: proc(h: ^Harness, target: Node, button := ui.Mouse_Button.Left) {
	unimplemented()
}

click_at :: proc(h: ^Harness, pos: ui.Logical, button := ui.Mouse_Button.Left) {
	unimplemented()
}

// Queues key down and key up for each keystroke of `chord`, in keymap syntax
// ("mod-shift-p", "enter", "ctrl-k ctrl-o"), with "mod" resolved for desc.os.
// A keystroke that types on a US layout (a character key with no Ctrl, Alt, or
// Super) carries that character as its text, exactly as type_text queues it.
key :: proc(h: ^Harness, chord: string) {
	unimplemented()
}

// Types `s` the way a US keyboard would: one key press per character, carrying
// the character as its text (Key_Event.text), with Shift where the US layout
// needs it. A character no US key types (é, 日) is queued as a Text_Event, the
// way an emoji picker delivers it. For an input method, `send` Ime_Events.
type_text :: proc(h: ^Harness, s: string) {
	unimplemented()
}

scroll :: proc(h: ^Harness, pos: ui.Logical, delta: ui.Logical) {
	unimplemented()
}

// Resizes the window, as dragging its edge or moving it to another monitor
// would. The frames that follow get `size` (and `scale`, when it is not zero)
// in their Frame_Input, and a Resized window event is queued (and a
// Scale_Changed one when the scale changed).
resize :: proc(h: ^Harness, size: ui.Logical, scale: f32 = 0) {
	unimplemented()
}

// Queues any event exactly as the platform would deliver it. For what the
// helpers above do not cover: an input method's composition, an AltGr press, a
// file drop, a pinch.
//
//     uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "にほ", caret = 6})
//     uitest.send(&h, ui.Key_Event{key = .Q, mods = {.Ctrl, .Alt}, down = true, text = "@"})
//
// Strings in the event are copied, so a temporary is a fine argument.
send :: proc(h: ^Harness, event: ui.Event) {
	unimplemented()
}

// Empty fields match anything. `within` requires an ancestor with that role.
Query :: struct {
	role:     ui.Role,
	name:     string, // the accessible name, exact
	contains: string, // a substring of `text`
	within:   ui.Role,
}

// A box of the last frame, in the terms a test cares about.
Node :: struct {
	id:       ui.Id,
	role:     ui.Role,
	name:     string,
	text:     string, // every label in the subtree, joined with spaces
	rect:     ui.Rect,
	focused:  bool,
	hovered:  bool,
	selected: bool,
	disabled: bool,
}

// The first match in paint order.
find :: proc(h: ^Harness, q: Query) -> (Node, bool) {
	unimplemented()
}

find_all :: proc(h: ^Harness, q: Query, allocator := context.temp_allocator) -> []Node {
	unimplemented()
}

clipboard :: proc(h: ^Harness) -> string {
	unimplemented()
}

set_clipboard :: proc(h: ^Harness, s: string) {
	unimplemented()
}

// The last frame as an indented outline, one box per line:
//   Title_Bar [0 0 1280 34]
//     Button "Commands" [612 6 88 22] hovered
// Readable by people and agents without a GPU.
dump_tree :: proc(h: ^Harness, allocator := context.allocator) -> string {
	unimplemented()
}

// The last draw list, one instance per line: kind, rect, colors, clip.
dump_draw :: proc(h: ^Harness, allocator := context.allocator) -> string {
	unimplemented()
}

// The last draw list made self-contained: every atlas page is added to its
// uploads, so gpu.capture_list can render it on a fresh device.
last_draw :: proc(h: ^Harness) -> ^draw.List {
	unimplemented()
}
