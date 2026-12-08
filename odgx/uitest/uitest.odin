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

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import "odgx:draw"
import "odgx:text"
import "odgx:ui"

Desc :: struct {
	size:   ui.Logical, // zero = 1280 x 800
	scale:  f32, // zero = 1
	os:     ui.OS, // chrome and key-label conventions; zero = Windows
	keymap: ^ui.Keymap, // nil = the framework defaults
	theme:  ^ui.Theme, // nil = zero-initialized presentation settings
	fonts:  ^text.Font_Set, // nil = the embedded fonts only: no system fallback, so results never depend on the machine
	icon_font: []u8, // the application's icon font, added to the harness's own font set; empty = none; ignored when `fonts` is given
	store:  ^draw.Retained_Store, // nil = an internal store
	frame_ms: f32, // time each frame advances the clock; zero = 1000/60
	settings: ui.OS_Settings, // what a platform would report of the OS: the double-click time, reduced motion; zero = the framework's defaults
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
	event_arena:    virtual.Arena, // the strings of queued events (see send)
	pointer:        ui.Logical,
	clipboard:      string,
	dialog:         Maybe(ui.Dialog_Open), // the request waiting for dialog_choose or dialog_cancel; its strings are the harness's
	presented_hash: u64,
	last:           ui.Frame_Result,
}

// Fonts that fail to load or a context that cannot allocate end the test with a
// message: a broken environment, not a result to assert on.
//
// The harness points into itself afterwards, so it must stay where it is until
// destroy.
init :: proc(h: ^Harness, desc := Desc{}) {
	h^ = {desc = desc}
	d := &h.desc
	if d.size == {} {d.size = {1280, 800}}
	if d.scale == 0 {d.scale = 1}
	if d.frame_ms == 0 {d.frame_ms = 1000.0 / 60}
	h.size, h.scale = d.size, d.scale

	fonts := d.fonts
	if fonts == nil {
		ensure(text.font_set_load_default(&h.fonts, system_fallbacks = false) == .None, "uitest: the embedded fonts do not load")
		if len(d.icon_font) > 0 {
			ensure(text.font_set_add_face(&h.fonts, .Icons, d.icon_font) == .None, "uitest: the icon font does not load")
		}
		fonts = &h.fonts
	}
	ensure(text.system_init(&h.text_system, fonts) == .None, "uitest: the text system cannot allocate")
	theme := d.theme
	if theme == nil {
		theme = &h.theme
	}
	store := d.store
	if store == nil {
		draw.retained_store_init(&h.store)
		store = &h.store
	}
	keymap := d.keymap
	if keymap == nil {
		ui.keymap_init(&h.keymap, d.os)
		ui.keymap_add_defaults(&h.keymap)
		keymap = &h.keymap
	}
	err := ui.context_init(&h.cx, {text_system = &h.text_system, theme = theme, keymap = keymap, store = store, os = d.os, settings = d.settings, checks = true})
	ensure(err == .None, "uitest: the context cannot allocate")
	h.queue = make([dynamic]ui.Event)
}

destroy :: proc(h: ^Harness) {
	ui.context_destroy(&h.cx)
	text.system_destroy(&h.text_system)
	if h.desc.fonts == nil {text.font_set_destroy(&h.fonts)}
	if h.desc.store == nil {draw.retained_store_destroy(&h.store)}
	if h.desc.keymap == nil {ui.keymap_destroy(&h.keymap)}
	delete(h.queue)
	virtual.arena_destroy(&h.event_arena)
	delete(h.clipboard)
	forget_dialog(h)
	h^ = {}
}

// Runs frames until the queue is empty, at least one, the way the host would:
// one frame per discrete event. Each frame advances the clock by frame_ms.
// Answers the frame's actions itself: Clipboard_Write sets the clipboard,
// Clipboard_Read queues a Clipboard_Event with a copy of what the clipboard
// holds then, so a write before the answer arrives does not change it.
// Dialog_Open waits for the test to answer it with dialog_choose or
// dialog_cancel, as the person would; a second request while one waits is
// answered Busy, as the host does.
// Returns the last frame's result.
//
// Every test also checks the build procedure it drives. The harness sets
// Context_Desc.checks, and a frame that reports a ui.Finding ends the test with
// that finding and its call site. A build that is not repeatable makes every
// assertion after it unreliable, so the test stops there instead of going on.
run :: proc(h: ^Harness, user: ^$T, build: proc(cx: ^ui.Context, user: ^T)) -> ui.Frame_Result {
	frame_ns := i64(f64(h.desc.frame_ms) * 1e6)
	// A frame takes no event when a chord's timeout action is its whole batch,
	// and the next one takes them. Two such frames in a row would never end.
	idle := 0
	for {
		input := ui.Frame_Input {
			time_ns        = h.time_ns,
			events         = h.queue[:],
			size           = h.size,
			scale          = h.scale,
			active         = true,
			presented_hash = h.presented_hash,
		}
		r := ui.frame(&h.cx, input, transmute(ui.Build_Proc)build, rawptr(user))
		h.last = r
		if len(r.findings) > 0 {fmt.panicf("uitest: %s", finding_text(r.findings[0]))}
		idle = idle + 1 if r.taken == 0 && len(h.queue) > 0 else 0
		ensure(idle < 2, "uitest: two frames in a row consumed none of the queued events")
		remove_range(&h.queue, 0, r.taken)
		if r.present {h.presented_hash = r.hash}
		for action in r.actions {
			#partial switch a in action {
			case ui.Clipboard_Write:
				set_clipboard(h, a.text)
			case ui.Clipboard_Read:
				send(h, ui.Clipboard_Event{target = a.target, text = h.clipboard})
			case ui.Dialog_Open:
				if h.dialog != nil {
					send(h, ui.Dialog_Event{id = a.id, outcome = .Busy})
				} else {
					h.dialog = ui.Dialog_Open{id = a.id, pick = a.pick, title = strings.clone(a.title), start = strings.clone(a.start)}
				}
			}
		}
		h.time_ns += frame_ns
		if len(h.queue) == 0 {
			free_all(virtual.arena_allocator(&h.event_arena))
			return r
		}
	}
}

// The dialog request that waits for an answer, as the application asked for it.
dialog_request :: proc(h: ^Harness) -> (request: ui.Dialog_Open, open: bool) {
	return h.dialog.?
}

// Answers the waiting dialog request as a person who chose `paths`. Each path
// arrives absolute, as ui.Dialog_Event requires: a path that is absolute on
// this system is kept, any other is joined to the working directory, and both
// are cleaned of `.` and `..` by this system's rules. The file system is not
// asked, so the path need not exist, and a path in another system's form is
// relative here: `C:\code` on macOS is a name in the working directory. Of
// more than ui.MAX_DIALOG_PATHS paths the answer carries the first ones, as a
// platform's does. The next `run` delivers the answer. No request waiting ends
// the test: the test is wrong.
dialog_choose :: proc(h: ^Harness, paths: ..string) {
	request, open := h.dialog.?
	ensure(open, "uitest.dialog_choose: no dialog request is waiting")
	ensure(len(paths) > 0, "uitest.dialog_choose: a choice holds one path or more")
	kept := paths[:min(len(paths), ui.MAX_DIALOG_PATHS)]
	working, working_err := os.get_working_directory(context.temp_allocator)
	ensure(working_err == nil, "uitest.dialog_choose: the working directory cannot be read")
	absolute := make([]string, len(kept), context.temp_allocator)
	for path, i in kept {
		err: runtime.Allocator_Error
		if os.is_absolute_path(path) {
			absolute[i], err = os.clean_path(path, context.temp_allocator)
		} else {
			absolute[i], err = os.join_path({working, path}, context.temp_allocator)
		}
		ensure(err == nil, "uitest.dialog_choose: the temporary allocator is full")
	}
	send(h, ui.Dialog_Event{id = request.id, outcome = .Chosen, paths = absolute})
	forget_dialog(h)
}

// Answers the waiting dialog request as a person who cancelled it.
dialog_cancel :: proc(h: ^Harness) {
	request, open := h.dialog.?
	ensure(open, "uitest.dialog_cancel: no dialog request is waiting")
	send(h, ui.Dialog_Event{id = request.id, outcome = .Cancelled})
	forget_dialog(h)
}

@(private = "file")
forget_dialog :: proc(h: ^Harness) {
	if request, open := h.dialog.?; open {
		delete(request.title)
		delete(request.start)
	}
	h.dialog = nil
}

@(private = "file")
finding_text :: proc(finding: ui.Finding) -> string {
	switch f in finding {
	case ui.Unsettled:
		return fmt.tprintf("the build is not repeatable (%v): box %x built at %v describes the window differently when built again", f.reason, f.id, f.loc)
	case ui.Unnamed_Control:
		return fmt.tprintf("a %v that the keyboard can reach has no name: built at %v", f.role, f.loc)
	case ui.Unanchored_Float:
		switch f.reason {
		case .Not_Built:
			return fmt.tprintf("box %x built at %v is placed by anchor %x, which no box of the frame has", f.id, f.loc, f.anchor)
		case .Laid_Out_Later:
			return fmt.tprintf("box %x built at %v is placed by anchor %x, which is laid out after it", f.id, f.loc, f.anchor)
		}
	}
	return "an unknown finding"
}

// Moves the clock without running a frame (tooltip delays, chord timeouts,
// caret blink). The next run sees the new time.
advance :: proc(h: ^Harness, ms: i64) {
	h.time_ns += ms * 1_000_000
}

// Every pointer event carries the harness clock as its time, so two clicks
// queued before one `run` are a double click, and `advance` between them
// pulls them apart.
pointer_move :: proc(h: ^Harness, pos: ui.Logical) {
	append(&h.queue, ui.Pointer_Event{kind = .Move, pos = pos, time_ns = h.time_ns})
	h.pointer = pos
}

// Queues a move to the center of `target`, then a press and a release.
click :: proc(h: ^Harness, target: Node, button := ui.Mouse_Button.Left) {
	click_at(h, (target.rect.min + target.rect.max) / 2, button)
}

// Queues a move to `pos`, then a press and a release there.
click_at :: proc(h: ^Harness, pos: ui.Logical, button := ui.Mouse_Button.Left) {
	pointer_move(h, pos)
	append(&h.queue, ui.Pointer_Event{kind = .Down, pos = pos, button = button, time_ns = h.time_ns})
	append(&h.queue, ui.Pointer_Event{kind = .Up, pos = pos, button = button, time_ns = h.time_ns})
}

// Queues key down and key up for each keystroke of `chord`, in keymap syntax
// ("mod-shift-p", "enter", "ctrl-k ctrl-o"), with "mod" resolved for desc.os.
// A keystroke that types on a US layout (a character key with no Ctrl, Alt, or
// Super) carries that character as its text, exactly as type_text queues it.
//
// A chord that does not parse ends the test: the test itself is wrong.
key :: proc(h: ^Harness, chord: string) {
	keys, n, err := ui.parse_chord(chord, h.desc.os)
	if err != .None {fmt.panicf("uitest.key: %q does not parse: %v", chord, err)}
	for k in keys[:n] {
		text := ""
		if k.mods & {.Ctrl, .Alt, .Super} == {} {
			for row in US_KEYS {
				if row.key == k.key {text = row.shifted if .Shift in k.mods else row.plain}
			}
		}
		press(h, k.key, k.mods, text)
	}
}

// Types `s` the way a US keyboard would: one key press per character, carrying
// the character as its text (Key_Event.text), with Shift where the US layout
// needs it. A character no US key types (é, 日) is queued as a Text_Event, the
// way an emoji picker delivers it. For an input method, `send` Ime_Events.
//
// A newline presses Enter and a tab presses Tab, with no text: a control
// character is never text.
type_text :: proc(h: ^Harness, s: string) {
	chars: for c, i in s {
		_, width := utf8.decode_rune_in_string(s[i:])
		char := s[i:][:width]
		switch c {
		case '\n':
			press(h, .Enter, {}, "")
			continue chars
		case '\t':
			press(h, .Tab, {}, "")
			continue chars
		}
		for row in US_KEYS {
			if row.plain == char {
				press(h, row.key, {}, char)
				continue chars
			}
			if row.shifted == char {
				press(h, row.key, {.Shift}, char)
				continue chars
			}
		}
		send(h, ui.Text_Event{text = char})
	}
}

@(private = "file")
press :: proc(h: ^Harness, key: ui.Key, mods: ui.Mods, text: string) {
	send(h, ui.Key_Event{key = key, mods = mods, down = true, text = text, time_ns = h.time_ns})
	send(h, ui.Key_Event{key = key, mods = mods, time_ns = h.time_ns})
}

// What each key of a US layout types, without and with Shift.
@(private = "file")
Us_Key :: struct {
	key:     ui.Key,
	plain:   string,
	shifted: string,
}

@(private = "file", rodata)
US_KEYS := [?]Us_Key {
	{.A, "a", "A"}, {.B, "b", "B"}, {.C, "c", "C"}, {.D, "d", "D"}, {.E, "e", "E"},
	{.F, "f", "F"}, {.G, "g", "G"}, {.H, "h", "H"}, {.I, "i", "I"}, {.J, "j", "J"},
	{.K, "k", "K"}, {.L, "l", "L"}, {.M, "m", "M"}, {.N, "n", "N"}, {.O, "o", "O"},
	{.P, "p", "P"}, {.Q, "q", "Q"}, {.R, "r", "R"}, {.S, "s", "S"}, {.T, "t", "T"},
	{.U, "u", "U"}, {.V, "v", "V"}, {.W, "w", "W"}, {.X, "x", "X"}, {.Y, "y", "Y"},
	{.Z, "z", "Z"},
	{.Num_1, "1", "!"}, {.Num_2, "2", "@"}, {.Num_3, "3", "#"}, {.Num_4, "4", "$"},
	{.Num_5, "5", "%"}, {.Num_6, "6", "^"}, {.Num_7, "7", "&"}, {.Num_8, "8", "*"},
	{.Num_9, "9", "("}, {.Num_0, "0", ")"},
	{.Space, " ", " "},
	{.Minus, "-", "_"}, {.Equal, "=", "+"}, {.Left_Bracket, "[", "{"},
	{.Right_Bracket, "]", "}"}, {.Backslash, "\\", "|"}, {.Semicolon, ";", ":"},
	{.Apostrophe, "'", "\""}, {.Comma, ",", "<"}, {.Period, ".", ">"},
	{.Slash, "/", "?"}, {.Grave, "`", "~"},
}

// Queues a scroll of `delta` at `pos`, where the pointer then is. +y scrolls
// content up, as a wheel turned toward the user does.
scroll :: proc(h: ^Harness, pos: ui.Logical, delta: ui.Logical) {
	append(&h.queue, ui.Scroll_Event{pos = pos, delta = delta})
	h.pointer = pos
}

// Resizes the window, as dragging its edge or moving it to another monitor
// would. The frames that follow get `size` (and `scale`, when it is not zero)
// in their Frame_Input, and a Resized window event is queued (and a
// Scale_Changed one when the scale changed).
resize :: proc(h: ^Harness, size: ui.Logical, scale: f32 = 0) {
	h.size = size
	send(h, ui.Window_Event{kind = .Resized})
	if scale != 0 && scale != h.scale {
		h.scale = scale
		send(h, ui.Window_Event{kind = .Scale_Changed})
	}
}

// Queues any event exactly as the platform would deliver it. For what the
// helpers above do not cover: an input method's composition, an AltGr press, a
// file drop, a pinch.
//
//     uitest.send(&h, ui.Ime_Event{kind = .Compose, text = "にほ", caret = 6})
//     uitest.send(&h, ui.Key_Event{key = .Q, mods = {.Ctrl, .Alt}, down = true, text = "@"})
//
// Strings in the event are copied, so a temporary is a fine argument. The
// copies live until the queue is empty again at the end of a `run`.
send :: proc(h: ^Harness, event: ui.Event) {
	a := virtual.arena_allocator(&h.event_arena)
	e := event
	switch &v in e {
	case ui.Key_Event:
		v.text = strings.clone(v.text, a)
	case ui.Text_Event:
		v.text = strings.clone(v.text, a)
	case ui.Ime_Event:
		v.text = strings.clone(v.text, a)
	case ui.Clipboard_Event:
		v.text = strings.clone(v.text, a)
	case ui.Dialog_Event:
		paths := make([]string, len(v.paths), a)
		for p, i in v.paths {paths[i] = strings.clone(p, a)}
		v.paths = paths
	case ui.Drop_Event:
		paths := make([]string, len(v.paths), a)
		for p, i in v.paths {paths[i] = strings.clone(p, a)}
		v.paths = paths
	case ui.Pointer_Event:
		if v.kind != .Leave {h.pointer = v.pos}
	case ui.Scroll_Event:
		h.pointer = v.pos
	case ui.Pinch_Event, ui.Window_Event:
	}
	append(&h.queue, e)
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
	checked:  bool,
	expanded, highlighted: bool,
	indeterminate: bool, // a progress bar has no current value
	range_value: ui.Slider_Value, // bounds for sliders and progress bars; value when determinate
	disabled: bool,
}

// The first match in paint order.
//
// The node's text is in the temp allocator.
find :: proc(h: ^Harness, q: Query) -> (Node, bool) {
	f := last_frame(h)
	for layer in 0 ..< ui.MAX_LAYERS {
		for &b, i in f.boxes[1:] {
			if int(b.layer) == layer && matches(h, f, ui.Box_Index(i + 1), q) {return node_of(h, f, ui.Box_Index(i + 1), context.temp_allocator), true}
		}
	}
	return {}, false
}

// Every match, in paint order. The nodes and their text are in `allocator`.
find_all :: proc(h: ^Harness, q: Query, allocator := context.temp_allocator) -> []Node {
	f := last_frame(h)
	nodes := make([dynamic]Node, allocator)
	for layer in 0 ..< ui.MAX_LAYERS {
		for &b, i in f.boxes[1:] {
			if int(b.layer) == layer && matches(h, f, ui.Box_Index(i + 1), q) {append(&nodes, node_of(h, f, ui.Box_Index(i + 1), allocator))}
		}
	}
	return nodes[:]
}

clipboard :: proc(h: ^Harness) -> string {
	return h.clipboard
}

set_clipboard :: proc(h: ^Harness, s: string) {
	delete(h.clipboard)
	h.clipboard = strings.clone(s)
}

// The frame the user would have seen: the one the last run returned.
@(private = "file")
last_frame :: proc(h: ^Harness) -> ^ui.Frame {
	ensure(h.last.draw != nil, "uitest: no frame has run yet")
	return h.cx.prev
}

@(private = "file")
matches :: proc(h: ^Harness, f: ^ui.Frame, i: ui.Box_Index, q: Query) -> bool {
	b := &f.boxes[i]
	if q.role != .None && b.role != q.role {return false}
	if q.name != "" && name_of(b) != q.name {return false}
	if q.within != .None {
		p := b.parent
		for p != 0 && f.boxes[p].role != q.within {p = f.boxes[p].parent}
		if p == 0 {return false}
	}
	if q.contains != "" && !strings.contains(subtree_text(f, i, context.temp_allocator), q.contains) {return false}
	return true
}

@(private = "file")
node_of :: proc(h: ^Harness, f: ^ui.Frame, i: ui.Box_Index, allocator := context.allocator) -> Node {
	b := &f.boxes[i]
	return {
		id = b.id,
		role = b.role,
		name = name_of(b),
		text = subtree_text(f, i, allocator),
		rect = b.rect,
		focused = b.id != 0 && h.cx.ix.focused == b.id,
		hovered = hovered(h, b.id),
		selected = .Selected in b.flags,
		checked = .Checked in b.flags,
		expanded = .Expanded in b.flags,
		highlighted = .Highlighted in b.flags,
		indeterminate = .Indeterminate in b.flags,
		range_value = b.range_value,
		disabled = .Disabled in b.flags,
	}
}

// An icon's label is its codepoint, which names nothing.
@(private = "file")
name_of :: proc(b: ^ui.Box) -> string {
	if b.name != "" || b.role == .Icon {return b.name}
	return b.label
}

@(private = "file")
hovered :: proc(h: ^Harness, id: ui.Id) -> bool {
	r := &h.cx.routed
	for hover in r.hover[:r.hover_len] {
		if id != 0 && hover == id {return true}
	}
	return false
}

// Every label of the subtree of `root`, itself included, in pre-order and
// joined with spaces.
@(private = "file")
subtree_text :: proc(f: ^ui.Frame, root: ui.Box_Index, allocator := context.allocator) -> string {
	sb := strings.builder_make(allocator)
	for i := root; i != 0; i = next_in_subtree(f, i, root) {
		b := &f.boxes[i]
		if b.role != .Label || b.label == "" {continue}
		if strings.builder_len(sb) > 0 {strings.write_byte(&sb, ' ')}
		strings.write_string(&sb, b.label)
	}
	return strings.to_string(sb)
}

@(private = "file")
next_in_subtree :: proc(f: ^ui.Frame, i, root: ui.Box_Index) -> ui.Box_Index {
	if f.boxes[i].first != 0 {return f.boxes[i].first}
	for x := i; x != root; x = f.boxes[x].parent {
		if f.boxes[x].next != 0 {return f.boxes[x].next}
	}
	return 0
}

// The last frame as an indented outline, one box per line:
//   Title_Bar [0 0 1280 34]
//     Button "Commands" [612 6 88 22] hovered
// Readable by people and agents without a GPU.
//
// A rect is x, y, width, and height in logical px, rounded to 1/100. A label
// shows its text in quotes, and an icon its codepoint.
dump_tree :: proc(h: ^Harness, allocator := context.allocator) -> string {
	f := last_frame(h)
	sb := strings.builder_make(allocator)
	for root in f.layer_roots {
		if root == 0 {continue}
		depth := 0
		for i := root; i != 0; {
			b := &f.boxes[i]
			for _ in 0 ..< depth {strings.write_string(&sb, "  ")}
			fmt.sbprint(&sb, b.role)
			switch {
			case b.role == .Icon:
				fmt.sbprintf(&sb, " U+%04X", utf8_first(b.label))
			case name_of(b) != "":
				fmt.sbprintf(&sb, " %q", name_of(b))
			}
			strings.write_string(&sb, " [")
			write_floats(&sb, b.rect.min.x, b.rect.min.y, b.rect.max.x - b.rect.min.x, b.rect.max.y - b.rect.min.y)
			strings.write_byte(&sb, ']')
			if hovered(h, b.id) {strings.write_string(&sb, " hovered")}
			if b.id != 0 && h.cx.ix.focused == b.id {strings.write_string(&sb, " focused")}
			if .Selected in b.flags {strings.write_string(&sb, " selected")}
			if .Checked in b.flags {strings.write_string(&sb, " checked")}
			if .Expanded in b.flags {strings.write_string(&sb, " expanded")}
			if .Highlighted in b.flags {strings.write_string(&sb, " highlighted")}
			if b.role == .Slider || b.role == .Progress_Bar {
				if .Indeterminate in b.flags {
					strings.write_string(&sb, " indeterminate")
				} else {
					fmt.sbprintf(&sb, " value %v", b.range_value.value)
				}
				fmt.sbprintf(&sb, " [%v, %v]", b.range_value.min, b.range_value.max)
			}
			if .Disabled in b.flags {strings.write_string(&sb, " disabled")}
			strings.write_byte(&sb, '\n')

			if b.first != 0 {
				i = b.first
				depth += 1
				continue
			}
			for i != root && f.boxes[i].next == 0 {
				i = f.boxes[i].parent
				depth -= 1
			}
			i = 0 if i == root else f.boxes[i].next
		}
	}
	return strings.to_string(sb)
}

@(private = "file")
utf8_first :: proc(s: string) -> rune {
	for r in s {return r}
	return 0
}

// The last draw list, one draw per line in paint order: an instance's kind,
// rect, colors, transform when it has one, and clip; a retained layer's
// handle, instance count, transform, clip, and opacity when it is below 1.
//
// The clip table comes first, one line per entry, then the transforms after
// the identity at index 0. Rects are x, y, width, and height in target px, a
// line's rect is its two end points, and colors are #rrggbbaa. A Rect or a
// Shadow whose four corners agree prints `radius r` (a Rect only when r is
// above zero), and one whose corners differ prints `radii tl tr br bl`.
//
//   Xform 1 scale 2 offset 10 20
//   Line [10 20 30 40] #ffffffff width 1 xform 1 clip 1
//   Rect [10 10 40 20] #ff0000ff radii 8 0 8 0 clip 0
//   Retained layer 10000 count 3 xform 1 clip 1
dump_draw :: proc(h: ^Harness, allocator := context.allocator) -> string {
	l := h.last.draw
	ensure(l != nil, "uitest: no frame has run yet")
	sb := strings.builder_make(allocator)
	fmt.sbprintf(&sb, "List %dx%d clear %s\n", l.size_px.x, l.size_px.y, hex(l.clear))
	for c, i in l.clips {
		fmt.sbprintf(&sb, "Clip %d [", i)
		write_floats(&sb, c.min.x, c.min.y, c.max.x - c.min.x, c.max.y - c.min.y)
		strings.write_string(&sb, "]\n")
	}
	for x, i in l.xforms[1:] {
		fmt.sbprintf(&sb, "Xform %d scale ", i + 1)
		write_floats(&sb, x.scale)
		strings.write_string(&sb, " offset ")
		write_floats(&sb, x.offset.x, x.offset.y)
		strings.write_byte(&sb, '\n')
	}
	for cmd in l.cmds {
		switch c in cmd {
		case draw.Cmd_Instances:
			for inst in l.instances[c.first:][:c.count] {write_instance(&sb, inst)}
		case draw.Cmd_Retained:
			fmt.sbprintf(&sb, "Retained layer %x count %d xform %d clip %d", u32(c.layer), c.count, c.xform, c.clip)
			if c.opacity < 1 {fmt.sbprintf(&sb, " opacity %v", c.opacity)}
			strings.write_byte(&sb, '\n')
		}
	}
	return strings.to_string(sb)
}

@(private = "file")
write_instance :: proc(sb: ^strings.Builder, inst: draw.Instance) {
	fmt.sbprint(sb, inst.kind, "[")
	if inst.kind == .Line {
		write_floats(sb, inst.rect[0], inst.rect[1], inst.rect[2], inst.rect[3])
	} else {
		write_floats(sb, inst.rect[0], inst.rect[1], inst.rect[2] - inst.rect[0], inst.rect[3] - inst.rect[1])
	}
	fmt.sbprintf(sb, "] %s", hex(inst.color))
	switch inst.kind {
	case .Rect:
		if inst.param[0] > 0 {fmt.sbprintf(sb, " border %s %v", hex(inst.color2), inst.param[0])}
		if inst.flags & {.Border_Top, .Border_Right, .Border_Bottom, .Border_Left} != {} {fmt.sbprint(sb, "", inst.flags)}
		if !corners_agree(inst.data) {
			write_radii(sb, inst.data)
		} else if inst.data[0] > 0 {
			fmt.sbprintf(sb, " radius %v", inst.data[0])
		}
	case .Shadow:
		fmt.sbprintf(sb, " sigma %v spread %v", inst.param[0], inst.param[1])
		if corners_agree(inst.data) {
			fmt.sbprintf(sb, " radius %v", inst.data[0])
		} else {
			write_radii(sb, inst.data)
		}
	case .Line:
		fmt.sbprintf(sb, " width %v", inst.param[0])
	case .Glyph_Sdf:
		fmt.sbprintf(sb, " page %d range %v", inst.page, inst.param[0])
	case .Glyph, .Image:
		fmt.sbprintf(sb, " page %d", inst.page)
	}
	if inst.xform != 0 {fmt.sbprintf(sb, " xform %d", inst.xform)}
	fmt.sbprintf(sb, " clip %d\n", inst.clip)
}

@(private = "file")
corners_agree :: proc(radii: [4]f32) -> bool {
	return radii[1] == radii[0] && radii[2] == radii[0] && radii[3] == radii[0]
}

@(private = "file")
write_radii :: proc(sb: ^strings.Builder, radii: [4]f32) {
	fmt.sbprintf(sb, " radii %v %v %v %v", radii[0], radii[1], radii[2], radii[3])
}

@(private = "file")
hex :: proc(c: draw.Color) -> string {
	return fmt.tprintf("#%02x%02x%02x%02x", c.r, c.g, c.b, c.a)
}

@(private = "file")
write_floats :: proc(sb: ^strings.Builder, values: ..f32) {
	for v, i in values {
		if i > 0 {strings.write_byte(sb, ' ')}
		rounded := math.round(v * 100) / 100
		if rounded == 0 {rounded = 0}
		if rounded == math.trunc(rounded) {
			fmt.sbprintf(sb, "%d", int(rounded))
		} else {
			digits := fmt.tprintf("%.2f", rounded)
			strings.write_string(sb, strings.trim_right(digits, "0"))
		}
	}
}

// The last draw list made self-contained: every atlas page is added to its
// uploads, so gpu.capture_list can render it on a fresh device.
//
// The frame's own uploads are replaced, because whole pages cover them.
// Calling it twice gives the same list.
last_draw :: proc(h: ^Harness) -> ^draw.List {
	l := h.last.draw
	ensure(l != nil, "uitest: no frame has run yet")
	clear(&l.uploads)
	for atlas in ([2]^text.Atlas{&h.text_system.mono, &h.text_system.color}) {
		texel := 4 if atlas.kind == .Color else 1
		for &page, i in atlas.pages {
			append(&l.uploads, draw.Texture_Upload{atlas = atlas.kind, page = draw.Page_Index(i), rect = {0, 0, atlas.page_size, atlas.page_size}, pixels = page.pixels, stride = int(atlas.page_size) * texel})
		}
	}
	return l
}
