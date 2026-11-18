package ui

// ---------------------------------------------------------------------------
// Input events: the port the platform layer writes to. Plain data, already
// parsed into domain terms (logical pixels, Key values, UTF-8 text). No OS
// message, key code, or handle crosses this line.
//
// Strings inside events live in the host's event arena and stay valid until
// the frame that consumes them ends.
// ---------------------------------------------------------------------------

Mod :: enum u8 {
	Ctrl,
	Shift,
	Alt,
	Super, // Cmd on macOS, the Windows key elsewhere
}
Mods :: distinct bit_set[Mod; u8]

Mouse_Button :: enum u8 {
	Left,
	Right,
	Middle,
	Back,
	Forward,
}

// Physical keys named by their US-layout legend. Characters typed come through
// Text_Event, so layouts other than US still type correctly; bindings use these.
Key :: enum u16 {
	None,
	A, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
	Num_0, Num_1, Num_2, Num_3, Num_4, Num_5, Num_6, Num_7, Num_8, Num_9,
	F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
	Enter, Escape, Backspace, Tab, Space, Delete, Insert,
	Left, Right, Up, Down, Home, End, Page_Up, Page_Down,
	Minus, Equal, Left_Bracket, Right_Bracket, Backslash, Semicolon, Apostrophe,
	Comma, Period, Slash, Grave,
	Menu,
}

Pointer_Kind :: enum u8 {
	Move,
	Down,
	Up,
	Leave,
}

Pointer_Event :: struct {
	kind:    Pointer_Kind,
	pos:     [2]f32, // window space, logical px
	button:  Mouse_Button,
	mods:    Mods,
	time_ns: i64,
}

Scroll_Event :: struct {
	pos:     [2]f32,
	delta:   [2]f32, // logical px; +y scrolls content up (wheel down)
	precise: bool, // touchpad, as opposed to wheel notches
	mods:    Mods,
}

// A two-finger pinch: magnify gestures on macOS, pinch gestures where SDL3
// reports them. On Windows a touchpad pinch arrives as a Scroll_Event with Ctrl
// held, which is also what Ctrl+wheel sends, so a canvas that zooms should
// accept both (Signal.pinch, and Signal.scroll with .Ctrl in Signal.mods).
Pinch_Event :: struct {
	pos:        [2]f32,
	delta_log2: f32, // +1 doubles the size of what is under the fingers
}

Key_Event :: struct {
	key:     Key,
	mods:    Mods,
	down:    bool,
	repeat:  bool,
	time_ns: i64,
}

// Committed text: WM_CHAR, insertText:, SDL_EVENT_TEXT_INPUT. UTF-8.
Text_Event :: struct {
	text: string,
}

Ime_Kind :: enum u8 {
	Compose, // the composition string changed; nothing is inserted yet
	Commit, // insert `text`
	Cancel,
}

Ime_Event :: struct {
	kind:  Ime_Kind,
	text:  string,
	caret: int, // byte offset of the caret inside `text`
}

// The answer to a Clipboard_Read action.
Clipboard_Event :: struct {
	target: Id,
	text:   string,
}

Window_Event_Kind :: enum u8 {
	Close_Requested,
	Focus_Gained,
	Focus_Lost,
	Resized,
	Scale_Changed,
	Exposed,
}

Window_Event :: struct {
	kind: Window_Event_Kind,
}

Drop_Event :: struct {
	pos:   [2]f32,
	paths: []string,
}

Event :: union {
	Pointer_Event,
	Scroll_Event,
	Pinch_Event,
	Key_Event,
	Text_Event,
	Ime_Event,
	Clipboard_Event,
	Window_Event,
	Drop_Event,
}

// ---------------------------------------------------------------------------
// What the previous frame recorded for routing. Built by `collect` after
// layout; read by `route` at the start of the next frame. This is the
// geometry the user saw when they clicked.
// ---------------------------------------------------------------------------

Hitbox :: struct {
	id:      Id,
	box:     Box_Index,
	rect:    Rect, // clipped by ancestors
	senses:  Senses,
	layer:   u8,
	overlay: Id, // the overlay root this box belongs to; 0 = base layer
}

Focus_Stop :: struct {
	id:    Id,
	box:   Box_Index,
	scope: Id, // nearest Focus_Scope ancestor; 0 = the window
}

// "This box handles this action", declared by ui.action during the build.
Handler :: struct {
	box:    Box_Index,
	action: Action,
}

// ---------------------------------------------------------------------------
// Interaction state that persists across frames.
// ---------------------------------------------------------------------------

Modality :: enum u8 {
	Pointer,
	Keyboard, // hover looks are suppressed until the pointer moves
}

Click_Chain :: struct {
	id:      Id,
	time_ns: i64,
	pos:     [2]f32,
	count:   int,
}

MAX_CHORD :: 4

Interaction :: struct {
	pointer:             [2]f32,
	pointer_inside:      bool,
	mods:                Mods,
	held:                [Mouse_Button]Id, // press target per button, until release
	press_pos:           [Mouse_Button][2]f32,
	dragging:            [Mouse_Button]bool,
	clicks:              Click_Chain,
	focused:             Id,
	focus_visible:       bool, // the last focus change came from the keyboard
	pending:             [MAX_CHORD]Keystroke, // a multi-key binding in progress
	pending_len:         int,
	pending_deadline_ns: i64,
	modality:            Modality,
}

// ---------------------------------------------------------------------------
// The routing result for one frame: what every signal and ui.action reports.
// ---------------------------------------------------------------------------

MAX_HOVER_DEPTH :: 32
MAX_ROUTED_ACTIONS :: 8

Routed_Action :: struct {
	action: Action,
	target: Id, // the innermost box on the focus path that declared a handler
}

Routed :: struct {
	hover:         [MAX_HOVER_DEPTH]Id, // under the pointer, topmost first, through the first Block
	hover_len:     int,
	hot:           Id, // the first entry with Hover or Click: gets the pointer cursor and hover look
	pressed:       [Mouse_Button]Id,
	released:      [Mouse_Button]Id,
	clicked:       [Mouse_Button]Id,
	click_count:   int, // 2 on a double click
	drag_delta:    [2]f32,
	scroll_target: Id,
	scroll:        [2]f32,
	pinch_log2:    f32, // summed Pinch_Event deltas, delivered to scroll_target
	actions:       [MAX_ROUTED_ACTIONS]Routed_Action,
	action_count:  int,
	text_target:   Id, // the focused box, if it accepts text
	text:          string, // coalesced committed text for text_target
	ime:           Maybe(Ime_Event),
	clipboard:     Maybe(Clipboard_Event),
	dismissed:     Id, // the overlay an outside press closed this frame; the press is consumed
	window:        bit_set[Window_Event_Kind],
	drop:          Maybe(Drop_Event),
}

// Routes the longest prefix of `input.events` that holds at most one discrete
// event, against the previous frame. Pure: no clock, no OS, no build state.
//
// Pointer: the hover stack is every hit box containing the pointer, walked
// from the end of prev.hitboxes (topmost) and stopping after the first box with
// Block. Paint order decides who is on top, not build order, so an overlay
// needs no special case: a popup paints above the list, so it is first in the
// stack, and its Block keeps the list from seeing the press.
//   Down    target = first in the stack with Click (or Drag). Remember it per
//           button (ix.held). Count clicks within double_click_ms and a few px.
//           If an overlay with Dismiss_Outside is open and the stack holds none
//           of its boxes, set `dismissed`, consume the press, and stop here.
//   Up      released = held; clicked = held if held is still in the stack and
//           the press never became a drag.
//   Move    while held: drag_delta accumulates; past drag_threshold, dragging.
//           While anything is held, the stack is just the held box (capture).
//   Scroll  target = first in the stack with Scroll that can still scroll
//           that way (content extent from the slot), else the first with
//           Scroll, so nested lists hand the wheel outward at their ends.
//   Pinch   same target as a scroll; deltas sum into pinch_log2.
//
// Keys: the focus path is the chain of Dispatch boxes from ix.focused up to the
// root in the previous frame (parent links). Each keystroke joins ix.pending.
//   Text preference: if the focused box accepts text and the keystroke types a
//   character without Ctrl, Alt, or Super, it is text, not a binding.
//   keymap_match(km, pending, path contexts) -> Partial: wait (deadline armed),
//   None: drop, or Full(action).
//   Std.Focus_Next and Std.Focus_Prev are handled here: the next stop in
//   prev.focus_order within the focused stop's scope, wrapping.
//   Any other action: target = the innermost box on the focus path that
//   declared a handler for it in the previous frame, else the root. That is
//   GPUI's bubbling, settled before the build: the child wins over its parent,
//   and build order cannot change the answer.
//
// The batch ends after the first press, release, or action, so state changes
// from one event are built before the next event is routed.
@(private)
route :: proc(prev: ^Frame, ix: ^Interaction, km: ^Keymap, input: Frame_Input, settings: OS_Settings) -> (r: Routed, taken: int) {
	unimplemented()
}

// The hover stack for the pointer against a frame just laid out. Used after
// each build pass so hover looks always match what is about to be presented.
@(private)
route_hover :: proc(f: ^Frame, ix: ^Interaction) -> Routed {
	unimplemented()
}

// Keeps hover and held state from `r`, drops everything event-derived (presses,
// releases, clicks, drag and scroll deltas, pinch, actions, text, IME, clipboard,
// dismissals, window events, drops): the second build pass sees no events,
// because each event is delivered once.
@(private)
routed_quiet :: proc(r: Routed, hover: Routed) -> Routed {
	unimplemented()
}

// ---------------------------------------------------------------------------
// Focus. Requests are collected during the build and resolved once per frame,
// after the last pass, highest priority first, so call order never decides who
// gets focus. Requests made in the first pass stay through the settle pass: a
// click that focuses a field is only seen by the first pass.
// ---------------------------------------------------------------------------

Focus_Priority :: enum u8 {
	Restore, // an overlay closed: give focus back to its opener
	Autofocus, // a modal opened: its first focusable box
	Explicit, // take_focus = true, or a click on a focusable box
}

@(private)
request_focus :: proc(cx: ^Context, id: Id, priority: Focus_Priority) {
	unimplemented()
}

// Autofocus targets resolve against this frame's focus order, which only
// exists after layout and collect; that is why resolution happens here and not
// inside the widget call.
@(private)
resolve_focus :: proc(cx: ^Context) {
	unimplemented()
}
