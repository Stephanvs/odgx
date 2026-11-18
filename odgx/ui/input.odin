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

// Which key a binding means. A key is named by the character it types on the
// active layout, unshifted, when this enum has a name for that character:
// `ctrl-z` is the key marked Z on QWERTY, QWERTZ, and AZERTY alike, wherever it
// sits. A key that types no such character (every letter key of a Cyrillic or
// Greek layout, ö on a German one) is named by the US legend at its position,
// so shortcuts keep working on those layouts without switching. Keys that type
// nothing (arrows, Enter, F1) are the same everywhere.
//
// The platform layer applies this rule when it fills Key_Event.key. What a
// press types is a separate fact: Key_Event.text.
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
	pos:     Logical, // window space
	button:  Mouse_Button,
	mods:    Mods,
	time_ns: i64,
}

Scroll_Event :: struct {
	pos:     Logical,
	delta:   Logical, // +y scrolls content up (wheel down)
	precise: bool, // touchpad, as opposed to wheel notches
	mods:    Mods,
}

// A two-finger pinch: magnify gestures on macOS, pinch gestures where SDL3
// reports them. On Windows a touchpad pinch arrives as a Scroll_Event with Ctrl
// held, which is also what Ctrl+wheel sends, so a canvas that zooms should
// accept both (Signal.pinch, and Signal.scroll with .Ctrl in Signal.mods).
Pinch_Event :: struct {
	pos:        Logical,
	delta_log2: f32, // +1 doubles the size of what is under the fingers
}

// One event per key press, carrying what the press types.
//
// `text` is what this press types, as the OS reports it for the active layout
// and the modifiers held. UTF-8. It is empty when the press types nothing: a
// key up, an arrow or a function key, a dead key waiting for its letter, or a
// press the OS treats as a command (Ctrl+C, Cmd+C, an Alt mnemonic on Windows).
// A control character is never text.
//
// It is the platform's fact and not the router's guess because of AltGr. On
// Windows AltGr arrives as Ctrl+Alt, so `mods` cannot tell AltGr+Q, which types
// "@" on a German layout, from a Ctrl+Alt+Q shortcut. The OS can: the first
// comes with a character and the second does not. The router reads `text` and
// never infers typing from the modifiers.
Key_Event :: struct {
	key:     Key,
	mods:    Mods,
	down:    bool,
	repeat:  bool,
	text:    string,
	time_ns: i64,
}

// Committed text that no key press carried: an emoji picker, dictation,
// handwriting, an Alt+numpad code. UTF-8. Text typed on the keyboard arrives in
// Key_Event.text, and an input method's commit arrives as an Ime_Event.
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
	pos:   Logical,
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
// What a finished frame leaves behind for routing: the Routing_Snapshot. The
// build declares handlers into it, `collect` adds the rest after layout, and
// `route` reads it at the start of the next frame. It is the geometry the user
// saw when they clicked.
//
// The snapshot is the only part of the previous frame that routing is given.
// A Frame also holds boxes, and a box holds pointers that are dead by the next
// frame: Box.run points into the shape cache, and Box.slot into a table that
// eviction has compacted since. Handing `route` the whole Frame would put
// those one field away. Handing it this struct leaves nothing stale to reach.
// Every record here is plain data, copied out while it was valid, and a
// Box_Index in it is only a key to compare: no box array comes with it.
// ---------------------------------------------------------------------------

// The sides of a scrolling box on which content is still out of view: a scroll
// toward one of them has somewhere to go. The widget that scrolls writes it at
// build time, next to Box.scroll, because only the widget knows (a virtualized
// list has more rows than boxes, so layout cannot tell). A box that senses
// Scroll without scrolling anything itself (a canvas) gets all four sides from
// `collect`: what it does with a scroll is its own business.
Scroll_Room :: distinct bit_set[Side; u8]

Hitbox :: struct {
	id:      Id,
	box:     Box_Index,
	rect:    Rect, // clipped by ancestors
	senses:  Senses,
	room:    Scroll_Room, // for a box with Scroll: where a scroll can still go
	layer:   u8,
	overlay: Id, // the overlay root this box belongs to; 0 = base layer
}

Focus_Stop :: struct {
	id:    Id,
	box:   Box_Index,
	scope: Id, // nearest Focus_Scope ancestor; 0 = the window
}

// One box on the action path (Box_Flag.Dispatch), as routing needs it: which
// box it is, the key context it names, and the Dispatch box above it. The
// focus path is this chain, followed from the focused box up to the root.
Dispatch_Node :: struct {
	id:          Id,
	box:         Box_Index,
	parent:      u32, // index into Routing_Snapshot.dispatch; the root is [0] and is its own parent
	key_context: u64, // hashed context name; 0 = none
}

// "This box handles this action", declared by ui.action during the build.
Handler :: struct {
	box:    Box_Index,
	action: Action,
}

Routing_Snapshot :: struct {
	hitboxes:    [dynamic]Hitbox, // paint order
	focus_order: [dynamic]Focus_Stop, // paint order
	dispatch:    [dynamic]Dispatch_Node, // pre-order: a parent comes before its children
	handlers:    [dynamic]Handler, // in the order ui.action declared them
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
	pos:     Logical,
	count:   int,
}

MAX_CHORD :: 4

// How long a run of scrolls stays with the box it began on, and how far the
// pointer may travel meanwhile. The values are Chromium's wheel latching, which
// Rune uses too.
SCROLL_LATCH_MS :: 500
SCROLL_LATCH_SLOP :: 10 // logical px

// A run of scrolls in progress. Without it the target would be picked afresh
// for every event: a list would hand a touchpad swipe to its parent the moment
// it reached its end, and content moving under a still pointer would take the
// swipe over halfway.
Scroll_Latch :: struct {
	target:      Id,
	origin:      Logical, // where the pointer was when the run began
	deadline_ns: i64, // the run is over unless another scroll arrives before this
}

Interaction :: struct {
	pointer:             Logical,
	pointer_inside:      bool,
	mods:                Mods,
	held:                [Mouse_Button]Id, // press target per button, until release
	press_pos:           [Mouse_Button]Logical,
	dragging:            [Mouse_Button]bool,
	scroll_latch:        Maybe(Scroll_Latch), // nil = no run of scrolls in progress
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
	drag_delta:    Logical,
	scroll_target: Id,
	scroll:        Logical,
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
// event, against the previous frame's snapshot. Pure: no clock, no OS, no
// build state, and no box of the previous frame.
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
//   Scroll  A run of scrolls keeps one target. The first scroll of a run picks
//           it: the first box in the stack with Scroll that has room on the
//           side the delta's larger axis moves toward (Hitbox.room), else the
//           first with Scroll. So a nested list hands the wheel outward only
//           when a run starts at its end. Later scrolls go to that same box
//           (ix.scroll_latch), whatever is under the pointer by then and
//           whichever end the content has reached, for as long as each arrives
//           within SCROLL_LATCH_MS of the last and the pointer stays within
//           SCROLL_LATCH_SLOP of where the run began. A press ends the run,
//           and so does a target that is no longer in the snapshot.
//   Pinch   same target as a scroll; deltas sum into pinch_log2.
//
// Keys: the focus path is the chain of prev.dispatch nodes from the one for
// ix.focused up to the root (parent indices). Each keystroke joins ix.pending.
//   Text preference: if the focused box accepts text and the press carries
//   text (Key_Event.text), it is typing, not a binding. The modifiers are not
//   consulted: the platform filled `text` only for a press that types, AltGr
//   combinations included.
//   keymap_match(km, pending, path contexts) -> Match_Partial: wait (deadline
//   armed; if it runs out, take the match's on_timeout action), nil: drop, or
//   Match_Full: its action.
//   Std.Focus_Next and Std.Focus_Prev are handled here: the next stop in
//   prev.focus_order within the focused stop's scope, wrapping.
//   Any other action: target = the innermost box on the focus path that
//   declared a handler for it in the previous frame (prev.handlers), else the
//   root. That is
//   GPUI's bubbling, settled before the build: the child wins over its parent,
//   and build order cannot change the answer.
//
// The batch ends after the first press, release, or action, so state changes
// from one event are built before the next event is routed.
@(private)
route :: proc(prev: ^Routing_Snapshot, ix: ^Interaction, km: ^Keymap, input: Frame_Input, settings: OS_Settings) -> (r: Routed, taken: int) {
	unimplemented()
}

// The hover stack for the pointer against the snapshot of a frame just laid
// out. Used after each build pass so hover looks always match what is about to
// be presented.
@(private)
route_hover :: proc(snapshot: ^Routing_Snapshot, ix: ^Interaction) -> Routed {
	unimplemented()
}

// Keeps hover and held state from `r`, drops everything event-derived (presses,
// releases, clicks, drag and scroll deltas, pinch, actions, text, IME, clipboard,
// dismissals, window events, drops): the second build pass sees no events,
// because each event is delivered once.
//
// Held buttons and drags live in Interaction, not in Routed, so they carry over
// by themselves; of a Routed only the hover stack is state.
@(private)
routed_quiet :: proc(r: Routed, hover: Routed) -> Routed {
	return {hover = hover.hover, hover_len = hover.hover_len, hot = hover.hot}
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
