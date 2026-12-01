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
	// A press of `button` ended without a release: the window lost the
	// pointer, as Windows reports when it cancels a mode or another window
	// takes the capture. The press lets go without a click, and a drag
	// between boxes is cancelled, not dropped. `pos` is not a new position.
	Cancel,
}

Pointer_Event :: struct {
	kind:    Pointer_Kind,
	pos:     Logical, // window space
	button:  Mouse_Button,
	mods:    Mods,
	time_ns: i64,
}

// A scroll of the wheel or the touchpad, as the device sent it. A platform
// does not turn a wheel sideways for Shift: routing does (see `route`), so
// every OS ends up the same. One that gets the wheel sideways from the OS
// already, as macOS does with Shift held, passes that on as it is.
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
	serial:  u64, // rises with each text or composition event a platform counts; 0 = not counted (Ime_State.handled_serial)
}

// Committed text that no key press carried: an emoji picker, dictation,
// handwriting, an Alt+numpad code. UTF-8. Text typed on the keyboard arrives in
// Key_Event.text, and an input method's commit arrives as an Ime_Event.
Text_Event :: struct {
	text:   string,
	serial: u64, // as Key_Event.serial
}

Ime_Kind :: enum u8 {
	Compose, // the composition string changed; nothing is inserted yet
	Commit, // insert `text`
	Cancel,
}

Ime_Event :: struct {
	kind:  Ime_Kind,
	text:  string,
	caret:  int, // byte offset of the caret inside `text`
	serial: u64, // as Key_Event.serial
}

// The answer to a Clipboard_Read action.
Clipboard_Event :: struct {
	target: Id,
	text:   string,
}

// How a dialog request ended.
Dialog_Outcome :: enum u8 {
	Chosen, // the person chose; `paths` holds one path or more
	Cancelled, // the person closed the dialog without choosing
	Busy, // another dialog was open, of this window or of another, so this one was not shown
	Failed, // the OS could not show a dialog
}

// The most paths one answer carries. A platform keeps the first ones.
MAX_DIALOG_PATHS :: 1024

// The answer to a Dialog_Open action. `paths` is empty unless the outcome is
// Chosen. Paths are absolute, in the OS's own form. An answer that a script or
// a test makes up follows the same rule: the host's `dialog` command and
// uitest.dialog_choose make a relative path absolute against the working
// directory when they make the answer.
Dialog_Event :: struct {
	id:      Id,
	outcome: Dialog_Outcome,
	paths:   []string,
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

// Files that the OS dropped on the window at `pos`. Routing turns it into a
// drag of Drag_Std.Files that is released there at once, and a drop target
// that takes files reads the paths (drop_target). They are absolute, in the
// OS's own form.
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
	Dialog_Event,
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
// toward one of them has somewhere to go. A widget that scrolls itself writes
// it at build time, next to Box.scroll, because only the widget knows (a
// virtualized list has more rows than boxes, so layout cannot tell). For a box
// that layout scrolls (Box.scrolls: a scroll view, a tab bar) layout writes
// it, from the offset it applied. A box that senses Scroll without scrolling
// anything itself (a canvas) gets all four sides from `collect`: what it does
// with a scroll is its own business.
Scroll_Room :: distinct bit_set[Side; u8]

Hitbox :: struct {
	id:      Id,
	box:     Box_Index,
	rect:    Rect, // clipped by ancestors
	senses:  Senses,
	room:    Scroll_Room, // for a box with Scroll: where a scroll can still go
	layer:   u8,
	overlay: Id, // the overlay root this box belongs to; 0 = base layer
	// The axes the box scrolls on: those layout scrolls it on (Box.scrolls),
	// and those of its Scroll flags, which a widget that scrolls itself sets
	// (a uniform_list) and a row of tabs sets for the vertical wheel it moves
	// sideways by. Empty for a box that takes a scroll as it comes, such as a
	// canvas. A run of scrolls whose target scrolls on both axes holds to one
	// of them (Scroll_Latch.axis). The field sits here, in what was padding,
	// so that a hit box is no larger for it.
	axes:    Axes,
	// A disabled control takes a press and clicks nothing: no box under it is
	// pressed. It has a hit box even when it senses nothing (a list item that
	// holds only a label). Hover and scrolls still reach it and the boxes under
	// it, so its tooltip shows and the list it is in scrolls.
	disabled: bool,
	// For a cell of a styled_label's link, the tag of its range; 0 for every
	// other hit box. A styled label has no hit box of its own: each run of a
	// line's clusters that one tag covers is one, with the label's Id. It
	// sits in what was padding, so that a hit box is no larger for it.
	text_tag: Text_Tag_Index,
}

// Into Routing_Snapshot.text_tags. 0 = no tag: the hit box is no link cell.
Text_Tag_Index :: distinct u32

Focus_Stop :: struct {
	id:    Id,
	box:   Box_Index,
	scope: Id, // the nearest Focus_Scope box, this one included (a menu is focusable and a scope); 0 = the window
	layer: u8,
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
	hitboxes:        [dynamic]Hitbox, // paint order
	focus_order:     [dynamic]Focus_Stop, // paint order
	dispatch:        [dynamic]Dispatch_Node, // pre-order: a parent comes before its children
	handlers:        [dynamic]Handler, // in the order ui.action declared them
	drag_boxes:      [dynamic]Drag_Box, // what drag_source and drop_target declared, one record per box, in the order the boxes first declared
	text_tags:       [dynamic]Text_Tag, // the tags of link cells, which Hitbox.text_tag indexes; [0] is no tag, and the list is empty in a frame with no link
	dismiss_outside: [MAX_LAYERS]Id, // per layer: the root of an open overlay that a press outside it closes; 0 = none
	modal:           Id, // the topmost open modal dialog, a focus scope; 0 = none
	modal_layer:     u8,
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

// How long a chord waits for its next keystroke, as in GPUI.
CHORD_TIMEOUT_MS :: 1000

// How long a run of scrolls stays with the box it began on, and how far the
// pointer may travel meanwhile. The values are Chromium's wheel latching, which
// Rune uses too.
SCROLL_LATCH_MS :: 500
SCROLL_LATCH_SLOP :: 10 // logical px

// When a run of scrolls that holds to one axis turns to the other: a scroll
// whose part along the other axis is at least this many times its part along
// the held one, and at least this long. The values are GPUI's (OngoingScroll).
SCROLL_AXIS_UNLOCK_RATIO :: 1.9
SCROLL_AXIS_UNLOCK_PX :: 6 // logical px

// A run of scrolls in progress. Without it the target would be picked afresh
// for every event: a list would hand a touchpad swipe to its parent the moment
// it reached its end, and content moving under a still pointer would take the
// swipe over halfway.
Scroll_Latch :: struct {
	target:      Id,
	origin:      Logical, // where the pointer was when the run began
	deadline_ns: i64, // the run is over unless another scroll arrives before this
	// The axis the run holds to, while its target scrolls on both axes
	// (Hitbox.axes): the larger axis of its first scroll, and the vertical one
	// when both parts are equal. Each scroll of the run keeps only that axis,
	// so a swipe that drifts does not drag the content the other way. A scroll
	// that leads the other way (SCROLL_AXIS_UNLOCK_RATIO, SCROLL_AXIS_UNLOCK_PX)
	// turns the run to the other axis. nil = the run keeps both axes: its
	// target scrolls on one, or takes scrolls as they come, or no scroll of
	// the run had a direction yet (a pinch began it).
	axis:        Maybe(Axis),
}

MAX_ROUTED_TEXT :: 256 // bytes of typed text one frame delivers; the rest waits for the next frame

Interaction :: struct {
	pointer:             Logical,
	pointer_inside:      bool,
	mods:                Mods,
	held:                [Mouse_Button]Id, // press target per button, until release
	held_senses:         [Mouse_Button]Senses, // what the press target sensed: only a target with Drag turns into a drag
	held_tag:            [Mouse_Button]Text_Tag, // the link a press on a styled_label landed on; 0 for any other press target. The release clicks only that link
	press_pos:           [Mouse_Button]Logical,
	dragging:            [Mouse_Button]bool,
	// The left press on a drag source, with the offer copied from the source
	// when the button went down. Once the pointer has moved past the drag
	// threshold (dragging[.Left]) it is the drag between boxes in progress,
	// until the button lets go or the drag is cancelled. nil = the left button
	// holds no drag source. It names the source by Id and needs no box of it,
	// so the drag goes on while the source is not built.
	drag:                Maybe(Drag_Press),
	// How a drag ended in this frame, for the next frame to report
	// (Routed.drag_ended). nil = none ended. A release records a cancel here,
	// and the drop target that takes the drop writes itself in.
	drag_end:            Maybe(Drag_End),
	// The Escape held down cancelled a drag, so its repeats reach no binding
	// either. A release or a new press of Escape clears it.
	escape_cancelled:    bool,
	scroll_latch:        Maybe(Scroll_Latch), // nil = no run of scrolls in progress
	clicks:              Click_Chain,
	focused:             Id,
	focus_visible:       bool, // the last focus change came from the keyboard
	pending:             [MAX_CHORD]Keystroke, // a multi-key binding in progress
	pending_len:         int,
	pending_deadline_ns: i64,
	modality:            Modality,
	text:                [MAX_ROUTED_TEXT]u8, // backs Routed.text: valid until the next route
	text_serial:         u64, // the largest serial of the text and composition events routed so far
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
	// The link under the pointer: the topmost link cell in the hover stack,
	// and the styled_label it belongs to. Zero = none. State, like the hover
	// stack, and found again after every pass. While a button is held, it is
	// the held link or nothing (see capture).
	hover_text:    Text_Hit,
	// The link that this frame's left click activated: the label is
	// clicked[.Left], and the tag is the one the press landed on. Zero for a
	// click on anything else.
	clicked_text:  Text_Hit,
	// The drop target that the drag in progress is over: the first box under
	// the pointer, topmost first, that senses Drop and takes the drag's kind;
	// 0 = none, or no drag is in progress. State, like the hover stack: the
	// later passes keep it, and it is found again after every pass against
	// that pass's snapshot.
	drop_over:     Id,
	pressed:       [Mouse_Button]Id,
	pressed_any:   bit_set[Mouse_Button], // buttons that went down this frame, on a target or not (a disabled control has none)
	released:      [Mouse_Button]Id,
	clicked:       [Mouse_Button]Id,
	click_count:   int, // 2 on a double click
	drag_delta:    Logical,
	scroll_target: Id,
	// The summed scroll deltas for scroll_target, after routing's two rules: a
	// wheel notch with Shift held and no sideways part moves sideways, and a
	// run that holds to one axis keeps only that axis (see `route`).
	scroll:        Logical,
	pinch_log2:    f32, // summed Pinch_Event deltas, delivered to scroll_target
	actions:       [MAX_ROUTED_ACTIONS]Routed_Action,
	action_count:  int,
	tab_target:    Id, // the sibling a tab bar's navigation action activates this pass
	text_target:   Id, // the focused box, if it accepts text
	text:          string, // coalesced committed text for text_target
	ime:           Maybe(Ime_Event),
	clipboard:     Maybe(Clipboard_Event),
	dialog:        Maybe(Dialog_Event),
	dismissed:    Id, // the overlay an outside press closed this frame; the press is consumed
	window:        bit_set[Window_Event_Kind],
	// A drag that was let go in this batch: a release of the button that held
	// a drag between boxes, or files the OS dropped. Its target reports the
	// drop when it still takes the kind (drop_target).
	drag_release:  Maybe(Drag_Release),
	// The drag that ended in the frame before this one, a drop and a cancel
	// alike (Interaction.drag_end as that frame left it): what drag_ended
	// reports.
	drag_ended:    Maybe(Drag_End),
	// Tab or Shift+Tab put focus on a tab stop in this batch. The frame then
	// scrolls that box into view (Context.focus_moved_frame).
	focus_moved:   bool,
}

// Routes the longest prefix of `input.events` that holds at most one discrete
// event, against the previous frame's snapshot. Pure: no clock, no OS, no
// build state, and no box of the previous frame. It runs every frame, also
// with no events, because the hover stack it returns is the first pass's.
//
// Pointer: the hover stack is every hit box containing the pointer, walked
// from the end of prev.hitboxes (topmost) and stopping after the first box with
// Block. Paint order decides who is on top, not build order, so an overlay
// needs no special case: a popup paints above the list, so it is first in the
// stack, and its Block keeps the list from seeing the press. A rect holds its
// top and left edges and not its bottom and right ones, so two boxes that
// share an edge never both hold the pointer. The hover stack keeps at most
// MAX_HOVER_DEPTH boxes. Presses, releases, and scrolls are not limited by it:
// they walk every box under the pointer the same way, so "the stack" below
// means that walk.
//   Down    target = first in the stack with Click (or Drag). Remember it per
//           button (ix.held), and when it is a link cell of a styled_label,
//           the cell's tag with it (ix.held_tag). A left press on the target
//           of the previous left press, within double_click_ms of it (by the
//           events' own times) and within drag_threshold px of where it
//           landed, adds one to the click count; any other press starts the
//           count again at 1.
//           If an overlay with Dismiss_Outside is open and the stack holds none
//           of its boxes, set `dismissed`, consume the press, and stop here.
//           Only the topmost such overlay is tested, so a press in a menu
//           closes the submenu above it and not the menu.
//   Up      released = held; clicked = held if held is still in the stack and
//           the press never became a drag. A held link counts as in the stack
//           only through a cell of its own tag, so a press on one link that
//           is released on another clicks neither (clicked_text).
//   Move    while held: drag_delta accumulates; past drag_threshold, dragging.
//           Only a target that senses Drag becomes a drag, so a button still
//           clicks when the pointer slips a few px during the press. The move
//           that crosses the threshold reports all movement since the press, so
//           the deltas of one drag add up to the pointer's path.
//           While anything is held, the stack is cut to the held box and what
//           lies under it, and it is empty while the pointer is off the held box
//           (capture): no other box lights up during a press or a drag. A held
//           link is the cells of its tag.
//   Scroll  A wheel notch (not `precise`) with Shift held and no sideways part
//           is turned sideways first: {0, y} becomes {y, 0}. That happens
//           before the target is picked, so the run goes to a box that can
//           move sideways, and for every target alike: a box that does not
//           scroll sideways (a uniform_list) ignores such a scroll, and a
//           canvas gets it sideways.
//           A run of scrolls keeps one target. The first scroll of a run picks
//           it: the first box in the stack with Scroll that has room on the
//           side the delta's larger axis moves toward (Hitbox.room), else the
//           first with Scroll. So a nested list hands the wheel outward only
//           when a run starts at its end. Later scrolls go to that same box
//           (ix.scroll_latch), whatever is under the pointer by then and
//           whichever end the content has reached, for as long as each arrives
//           within SCROLL_LATCH_MS of the last and the pointer stays within
//           SCROLL_LATCH_SLOP of where the run began. A press ends the run,
//           and so does a target that is no longer in the snapshot or that
//           a box with Block painted above it now covers at the pointer (a
//           modal's scrim), wherever the pointer is. A box with Block painted
//           below it (the menu that holds a list) does not end it. A
//           Scroll_Event carries no time, so the run is timed by the frame's.
//           A run whose target scrolls on both axes (Hitbox.axes) holds to
//           one: the larger axis of its first scroll. Every scroll of the run
//           keeps only its part along that axis, until one whose other part
//           is SCROLL_AXIS_UNLOCK_RATIO times that and SCROLL_AXIS_UNLOCK_PX
//           long or more turns the run to the other axis. So a swipe that
//           drifts moves a two-axis view one way. A target that scrolls on
//           one axis, or takes scrolls as they come, gets both parts.
//   Pinch   same target as a scroll; deltas sum into pinch_log2.
//
// Drags between boxes (drag.odin). A left press on a box that the snapshot
// records as a drag source (prev.drag_boxes) copies its offer into ix.drag,
// with where in the box the press landed. The move that makes that press a
// drag starts the drag between boxes, and from then on drop_over is the drop
// target under the pointer (drop_target_at). Capture cuts the hover stack to
// the source as for any held box, and does not hide the drop target.
//   Up      ends the drag. drag_release names the drop target under the
//           point of release, which takes the drop only if its drop_target
//           call in this frame still takes the kind. ix.drag_end records a
//           cancel, until that call writes the target into it.
//   Escape  while a drag is in progress: cancels it and lets go of the left
//           button's capture, before the key joins ix.pending. So no binding
//           sees the key, and the release that follows finds nothing held:
//           it clicks nothing and drops nothing. With no drag in progress,
//           Escape is a key like any other.
//   Focus_Lost  cancels the drag in progress, as it lets go of every button.
//   Drop    files from the OS: a drag of Drag_Std.Files that is released at
//           once, where the files landed. drag_release carries their paths.
//           Ignored while a drag between boxes is in progress.
// A left press while a drag is in progress cancels that drag: its release
// never arrived. Every end leaves ix.drag_end for the next frame's route,
// which moves it into drag_ended. So an end is reported one frame after it
// happened, when the target has had its turn.
//
// Keys: the focus path is the chain of prev.dispatch nodes from the one for
// ix.focused up to the root (parent indices). While a modal is open, focus
// that it does not allow (see modal_allows) counts as focus on the modal, so
// no key reaches what is under it. Each keystroke joins ix.pending.
//   Text preference: if the focused box accepts text and the press carries
//   text (Key_Event.text), it is typing, not a binding. The modifiers are not
//   consulted: the platform filled `text` only for a press that types, AltGr
//   combinations included.
//   keymap_match(km, pending, path contexts) -> Match_Partial: wait (deadline
//   armed; if it runs out, take the match's on_timeout action), nil: drop, or
//   Match_Full: its action. A keystroke that ends a wait without matching is
//   tried again on its own. The wait runs out in the first frame whose time
//   reaches the deadline. Its action is then that frame's whole batch, which
//   takes no event, so the events queued after it are routed against the
//   frame the action builds: a key typed after a timeout reaches the field
//   the action focused.
//   Std.Focus_Next and Std.Focus_Prev are handled here: the next stop in
//   prev.focus_order within the focused stop's scope, wrapping. With nothing
//   focused, the scope is that of the topmost stop. Focus moved this way shows
//   its focus look (Interaction.focus_visible), and Routed.focus_moved says
//   that it happened.
//   Any other action: target = the innermost box on the focus path that
//   declared a handler for it in the previous frame (prev.handlers), else the
//   root. That is
//   GPUI's bubbling, settled before the build: the child wins over its parent,
//   and build order cannot change the answer.
//
// What a batch holds. Moves coalesce to the last position. Scrolls and pinches
// sum while they go to one target; a scroll bound for another target starts
// the next batch. Typed text merges into Routed.text, up to MAX_ROUTED_TEXT
// bytes; text that would not fit starts the next batch. Text with no focused
// box that accepts it is dropped. Window events gather into Routed.window, and
// Focus_Lost lets go of every held button, because its release may never
// arrive.
//
// The batch ends after the first press, release, or action, and after a
// clipboard answer, an IME event, or a drop, of which a Routed holds only one.
// It also ends after the Escape or the lost focus that cancels a drag, so a
// frame ends at most one drag.
// So state changes from one event are built before the next event is routed.
@(private)
route :: proc(prev: ^Routing_Snapshot, ix: ^Interaction, km: ^Keymap, input: Frame_Input, settings: OS_Settings) -> (r: Routed, taken: int) {
	double_click_ns := (settings.double_click_ms if settings.double_click_ms > 0 else 500) * 1_000_000
	slop := settings.drag_threshold if settings.drag_threshold > 0 else 4
	focused := ix.focused if modal_allows(prev, ix.focused) else prev.modal
	text_target := focused if accepts_text(prev, focused) else 0
	path := focus_path(prev, focused)
	contexts := path.contexts[:path.context_count]
	events := input.events
	r.drag_ended, ix.drag_end = ix.drag_end, nil
	if ix.pending_len > 0 && input.time_ns >= ix.pending_deadline_ns {
		if wait, waiting := keymap_match(km, ix.pending[:ix.pending_len], contexts).(Match_Partial); waiting {
			if a, complete := wait.on_timeout.?; complete {
				deliver(prev, ix, &r, a, focused, &path)
				events = nil
			}
		}
		ix.pending_len = 0
	}
	taken = len(events)
	batch: for event, i in events {
		switch e in event {
		case Pointer_Event:
			ix.mods = e.mods
			if e.kind == .Leave {
				ix.pointer_inside = false
				continue
			}
			if e.kind == .Cancel {
				r.released[e.button] = ix.held[e.button]
				release_capture(ix, e.button)
				taken = i + 1
				break batch
			}
			move(ix, &r, e.pos, slop)
			#partial switch e.kind {
			case .Down:
				ix.modality = .Pointer
				press(prev, ix, &r, e, double_click_ns, slop)
				taken = i + 1
				break batch
			case .Up:
				ix.modality = .Pointer
				release(prev, ix, &r, e)
				taken = i + 1
				break batch
			}
		case Scroll_Event:
			ix.mods = e.mods
			delta := e.delta
			if !e.precise && .Shift in e.mods && delta.x == 0 {delta = {delta.y, 0}}
			target := scroll_target(prev, ix, e.pos, delta, input.time_ns)
			if r.scroll_target != 0 && target != r.scroll_target {
				taken = i
				break batch
			}
			ix.pointer, ix.pointer_inside, ix.modality = e.pos, true, .Pointer
			r.scroll_target = target
			r.scroll += scroll_axis_filter(ix, delta)
		case Pinch_Event:
			target := scroll_target(prev, ix, e.pos, {}, input.time_ns)
			if r.scroll_target != 0 && target != r.scroll_target {
				taken = i
				break batch
			}
			ix.pointer, ix.pointer_inside, ix.modality = e.pos, true, .Pointer
			r.scroll_target = target
			r.pinch_log2 += e.delta_log2
		case Key_Event:
			ix.mods = e.mods
			if e.key == .Escape && !e.repeat {ix.escape_cancelled = false}
			if !e.down {continue}
			ix.modality = .Keyboard
			if e.key == .Escape && e.repeat && ix.escape_cancelled {continue}
			if _, in_progress := drag_in_progress(ix); in_progress && e.key == .Escape {
				release_capture(ix, .Left)
				ix.escape_cancelled = true
				ix.pending_len = 0
				taken = i + 1
				break batch
			}
			if text_target != 0 && e.text != "" {
				if !merge_text(ix, &r, e.text) {
					taken = i
					break batch
				}
				ix.pending_len = 0
				continue
			}
			ix.pending[ix.pending_len] = {e.key, e.mods}
			ix.pending_len += 1
			m := keymap_match(km, ix.pending[:ix.pending_len], contexts)
			if m == nil && ix.pending_len > 1 {
				ix.pending[0], ix.pending_len = ix.pending[ix.pending_len - 1], 1
				m = keymap_match(km, ix.pending[:1], contexts)
			}
			switch v in m {
			case nil:
				ix.pending_len = 0
			case Match_Partial:
				ix.pending_deadline_ns = input.time_ns + CHORD_TIMEOUT_MS * 1_000_000
			case Match_Full:
				ix.pending_len = 0
				deliver(prev, ix, &r, v.action, focused, &path)
				taken = i + 1
				break batch
			}
		case Text_Event:
			if text_target != 0 && !merge_text(ix, &r, e.text) {
				taken = i
				break batch
			}
		case Ime_Event:
			r.ime = e
			taken = i + 1
			break batch
		case Clipboard_Event:
			r.clipboard = e
			taken = i + 1
			break batch
		case Dialog_Event:
			r.dialog = e
			taken = i + 1
			break batch
		case Window_Event:
			r.window += {e.kind}
			if e.kind == .Focus_Lost {
				_, in_progress := drag_in_progress(ix)
				drag_stop(ix)
				ix.held, ix.held_senses, ix.held_tag, ix.dragging = {}, {}, {}, {}
				ix.scroll_latch = nil
				if in_progress {
					taken = i + 1
					break batch
				}
			}
		case Drop_Event:
			if _, in_progress := drag_in_progress(ix); in_progress {continue}
			ix.pointer, ix.pointer_inside = e.pos, true
			files := Drag_Item{kind = {typeid_of(Drag_Std), u32(Drag_Std.Files)}}
			r.drag_release = Drag_Release{item = files, target = drop_target_at(prev, e.pos, files), paths = e.paths}
			ix.drag_end = Drag_End{item = files}
			taken = i + 1
			break batch
		}
	}
	if r.text != "" || r.ime != nil {r.text_target = text_target}
	// Every event taken counts, whether or not a field applies its text.
	for event in input.events[:taken] {
		#partial switch e in event {
		case Key_Event: ix.text_serial = max(ix.text_serial, e.serial)
		case Text_Event: ix.text_serial = max(ix.text_serial, e.serial)
		case Ime_Event: ix.text_serial = max(ix.text_serial, e.serial)
		}
	}
	hover := route_hover(prev, ix)
	r.hover, r.hover_len, r.hot, r.drop_over, r.hover_text = hover.hover, hover.hover_len, hover.hot, hover.drop_over, hover.hover_text
	return
}

// The chain of Dispatch nodes from the focused box to the root, and the key
// contexts on it, innermost first. A focused box missing from the snapshot
// leaves only the root. A chain longer than MAX_FOCUS_PATH loses its
// outermost nodes, and an action meant for them goes to the root.
@(private = "file")
MAX_FOCUS_PATH :: 64

@(private = "file")
Focus_Path :: struct {
	nodes:         [MAX_FOCUS_PATH]u32, // into Routing_Snapshot.dispatch
	len:           int,
	contexts:      [MAX_FOCUS_PATH]u64,
	context_count: int,
}

@(private = "file")
focus_path :: proc(s: ^Routing_Snapshot, focused: Id) -> (p: Focus_Path) {
	if len(s.dispatch) == 0 {return}
	node := u32(0)
	for d, i in s.dispatch {
		if focused != 0 && d.id == focused {
			node = u32(i)
			break
		}
	}
	for _ in 0 ..< len(s.dispatch) {
		d := &s.dispatch[node]
		if p.len < MAX_FOCUS_PATH {
			p.nodes[p.len] = node
			p.len += 1
		}
		if d.key_context != 0 && p.context_count < MAX_FOCUS_PATH {
			p.contexts[p.context_count] = d.key_context
			p.context_count += 1
		}
		if d.parent == node {break}
		node = d.parent
	}
	return
}

// Whether the topmost open modal lets `id` have focus: it is the modal or
// inside it, or it sits in a layer above it (a menu opened from the modal).
// Everything else is under the modal, a sibling modal below it included, and
// gets no key while it is open. True when no modal is open.
@(private)
modal_allows :: proc(s: ^Routing_Snapshot, id: Id) -> bool {
	if s.modal == 0 {return true}
	if id == 0 {return false}
	for &h in s.hitboxes {
		if h.id == id && h.layer > s.modal_layer {return true}
	}
	path := focus_path(s, id)
	for node in path.nodes[:path.len] {
		if s.dispatch[node].id == s.modal {return true}
	}
	return false
}

// Records a matched action: the router's own focus moves, or a Routed_Action
// for the innermost box on the focus path that declared a handler for it.
// `focused` is the box the path starts from.
@(private = "file")
deliver :: proc(s: ^Routing_Snapshot, ix: ^Interaction, r: ^Routed, a: Action, focused: Id, path: ^Focus_Path) {
	if a == action_of(Std.Focus_Next) || a == action_of(Std.Focus_Prev) {
		if move_focus(s, ix, focused, +1 if a == action_of(Std.Focus_Next) else -1) {r.focus_moved = true}
		return
	}
	if len(s.dispatch) == 0 || r.action_count == MAX_ROUTED_ACTIONS {return}
	target := s.dispatch[0].id
	find: for node in path.nodes[:path.len] {
		d := &s.dispatch[node]
		for h in s.handlers {
			if h.box == d.box && h.action == a {
				target = d.id
				break find
			}
		}
	}
	r.actions[r.action_count] = {a, target}
	r.action_count += 1
}

// The next focus stop after `focused` in `step`'s direction, wrapping, among
// the stops of the same focus scope. While a modal is open, `focused` is the
// modal itself unless the modal allows the focused box, so Tab goes into it.
// Returns whether a stop took focus. That is also true for a scope's only
// stop, which takes it again.
@(private = "file")
move_focus :: proc(s: ^Routing_Snapshot, ix: ^Interaction, focused: Id, step: int) -> bool {
	stops := s.focus_order[:]
	n := len(stops)
	if n == 0 {return false}
	at := -1
	for stop, i in stops {
		if stop.id == focused {
			at = i
			break
		}
	}
	scope := stops[at].scope if at >= 0 else stops[n - 1].scope
	if at < 0 && s.modal != 0 {scope = s.modal}
	start := at if at >= 0 else (-1 if step > 0 else n)
	for k in 1 ..= n {
		stop := stops[((start + step * k) % n + n) % n]
		if stop.scope != scope {continue}
		ix.focused, ix.focus_visible = stop.id, true
		return true
	}
	return false
}

// The part of a Routed that is state, for the pointer against the snapshot of
// a frame just laid out: the hover stack, and the drop target that the drag
// in progress is over. Used after each build pass, so hover looks and drop
// highlights always match what is about to be presented. A pointer outside
// the window hovers nothing and is over no drop target.
@(private)
route_hover :: proc(snapshot: ^Routing_Snapshot, ix: ^Interaction) -> (r: Routed) {
	if !ix.pointer_inside {return}
	st := capture(snapshot, stack_at(snapshot, ix.pointer), ix)
	for k in 0 ..< st.len {
		h := &snapshot.hitboxes[st.at[k]]
		r.hover[k] = h.id
		if r.hot == 0 && h.senses & {.Hover, .Click} != {} {r.hot = h.id}
		if r.hover_text == {} && h.text_tag != 0 {r.hover_text = {h.id, snapshot.text_tags[h.text_tag]}}
	}
	r.hover_len = st.len
	if drag, in_progress := drag_in_progress(ix); in_progress {r.drop_over = drop_target_at(snapshot, ix.pointer, drag.item)}
	return
}

// The drop target for `item` at `p`: the first hit box under `p`, topmost
// first, that senses Drop and whose record in the snapshot takes the item's
// kind; 0 = none. The walk does not know capture, so a drag finds its target
// while the hover stack is cut to the source. It ends where a press ends: at
// the first box that Blocks, which may itself be the target, and at a
// disabled control, which takes nothing. A target that does not take the
// kind is passed over, so the drag reaches the target behind it.
@(private)
drop_target_at :: proc(s: ^Routing_Snapshot, p: Logical, item: Drag_Item) -> Id {
	u := under(s, p)
	for h in under_next(&u) {
		if h.disabled {break}
		if .Drop not_in h.senses {continue}
		for &declared in s.drag_boxes {
			if declared.box != h.box {continue}
			for accept in declared.accepts {
				if accept.type == item.kind.type && int(item.kind.value) in accept.kinds {return h.id}
			}
			break
		}
	}
	return 0
}

// What a left press at `pos` on box `box`, with Id `id`, would drag: the
// offer that the box declared in the snapshot, and the press's offset from
// the box's top left corner. nil = the box is no drag source.
@(private = "file")
drag_press :: proc(s: ^Routing_Snapshot, id: Id, box: Box_Index, pos: Logical) -> Maybe(Drag_Press) {
	for &declared in s.drag_boxes {
		if declared.box != box {continue}
		if offer, offered := declared.offer.?; offered {return Drag_Press{source = id, item = offer, grab = pos - declared.origin}}
		break
	}
	return nil
}

// The drag between boxes in progress: the left press on a drag source, once
// the pointer has moved past the drag threshold.
@(private)
drag_in_progress :: proc(ix: ^Interaction) -> (drag: Drag_Press, ok: bool) {
	if !ix.dragging[.Left] {return}
	return ix.drag.?
}

// Ends what the left button holds of a drag. A drag in progress ends as
// cancelled: the end that the next frame reports names no target, unless a
// drop target that takes the release in this frame writes itself into it
// (drop_target). A press that has not become a drag leaves nothing behind.
@(private)
drag_stop :: proc(ix: ^Interaction) {
	if drag, in_progress := drag_in_progress(ix); in_progress {ix.drag_end = Drag_End{item = drag.item}}
	ix.drag = nil
}

// A walk over the hit boxes under a point, topmost first, through the first
// one that Blocks. Presses, releases, and scrolls find their target with it,
// so a box is in their reach however many boxes lie above it.
@(private = "file")
Under :: struct {
	s:       ^Routing_Snapshot,
	p:       Logical,
	next:    int, // one past the index of the next hit box to test, counting down
	blocked: bool,
}

@(private = "file")
under :: proc(s: ^Routing_Snapshot, p: Logical) -> Under {
	return {s = s, p = p, next = len(s.hitboxes)}
}

@(private = "file")
under_next :: proc(u: ^Under) -> (^Hitbox, int, bool) {
	for !u.blocked && u.next > 0 {
		u.next -= 1
		h := &u.s.hitboxes[u.next]
		if !holds(h.rect, u.p) {continue}
		u.blocked = .Block in h.senses
		return h, u.next, true
	}
	return nil, 0, false
}

// A rect holds its top and left edges and not its bottom and right ones.
@(private = "file")
holds :: proc(r: Rect, p: Logical) -> bool {
	return p.x >= r.min.x && p.y >= r.min.y && p.x < r.max.x && p.y < r.max.y
}

// Whether a hit box of `id` with tag `tag` is under `p`: for a box, any of
// its hit boxes, and for a styled_label, a cell of that link.
@(private = "file")
is_under :: proc(s: ^Routing_Snapshot, p: Logical, id: Id, tag: Text_Tag) -> bool {
	u := under(s, p)
	for h in under_next(&u) {
		if h.id == id && hit_tag(s, h) == tag {return true}
	}
	return false
}

// The tag of a link cell, and 0 for any other hit box.
@(private = "file")
hit_tag :: proc(s: ^Routing_Snapshot, h: ^Hitbox) -> Text_Tag {
	return s.text_tags[h.text_tag] if h.text_tag != 0 else 0
}

// The hover stack: the hit boxes under a point, topmost first, as indices into
// the snapshot's hit boxes. Boxes deeper than MAX_HOVER_DEPTH are left out of
// it: they are the outermost, which rarely look different on hover. Only
// hover reads this stack.
@(private = "file")
Stack :: struct {
	at:  [MAX_HOVER_DEPTH]u32,
	len: int,
}

@(private = "file")
stack_at :: proc(s: ^Routing_Snapshot, p: Logical) -> (st: Stack) {
	u := under(s, p)
	for _, i in under_next(&u) {
		if st.len == MAX_HOVER_DEPTH {break}
		st.at[st.len] = u32(i)
		st.len += 1
	}
	return
}

@(private = "file")
capture :: proc(s: ^Routing_Snapshot, stack: Stack, ix: ^Interaction) -> Stack {
	st := stack
	for held, button in ix.held {
		if held == 0 {continue}
		for k in 0 ..< st.len {
			h := &s.hitboxes[st.at[k]]
			if h.id != held || hit_tag(s, h) != ix.held_tag[button] {continue}
			cut := Stack {
				len = st.len - k,
			}
			copy(cut.at[:], st.at[k:st.len])
			return cut
		}
		return {}
	}
	return st
}

// Only a move to another position ends keyboard modality: platforms also send
// moves where the pointer already is.
@(private = "file")
move :: proc(ix: ^Interaction, r: ^Routed, pos: Logical, slop: f32) {
	if pos != ix.pointer || !ix.pointer_inside {ix.modality = .Pointer}
	for b in Mouse_Button {
		if ix.held[b] == 0 || .Drag not_in ix.held_senses[b] {continue}
		if ix.dragging[b] {
			if b == .Left {r.drag_delta += pos - ix.pointer}
		} else if far(pos, ix.press_pos[b], slop) {
			ix.dragging[b] = true
			if b == .Left {r.drag_delta += pos - ix.press_pos[b]}
		}
	}
	ix.pointer, ix.pointer_inside = pos, true
}

@(private = "file")
press :: proc(s: ^Routing_Snapshot, ix: ^Interaction, r: ^Routed, e: Pointer_Event, double_click_ns: i64, slop: f32) {
	ix.scroll_latch = nil
	r.pressed_any += {e.button}
	if e.button == .Left {drag_stop(ix)}
	for layer := MAX_LAYERS - 1; layer > 0; layer -= 1 {
		root := s.dismiss_outside[layer]
		if root == 0 {continue}
		inside := false
		u := under(s, e.pos)
		for h in under_next(&u) {
			if h.overlay == root {
				inside = true
				break
			}
		}
		if !inside {
			r.dismissed = root
			return
		}
		break
	}

	target: Id
	senses: Senses
	box: Box_Index
	tag: Text_Tag
	u := under(s, e.pos)
	for h in under_next(&u) {
		if h.disabled {break}
		if h.senses & {.Click, .Drag} != {} {
			target, senses, box, tag = h.id, h.senses, h.box, hit_tag(s, h)
			break
		}
	}
	b := e.button
	r.pressed[b] = target
	ix.held[b], ix.held_senses[b], ix.held_tag[b], ix.press_pos[b], ix.dragging[b] = target, senses, tag, e.pos, false
	if b == .Left && target != 0 {ix.drag = drag_press(s, target, box, e.pos)}
	chain := &ix.clicks
	if b != .Left {
		chain^ = {}
		return
	}
	again := target != 0 && chain.id == target && e.time_ns - chain.time_ns <= double_click_ns && !far(e.pos, chain.pos, slop)
	chain^ = {
		id      = target,
		time_ns = e.time_ns,
		pos     = e.pos,
		count   = chain.count + 1 if again else 1,
	}
}

@(private = "file")
release :: proc(s: ^Routing_Snapshot, ix: ^Interaction, r: ^Routed, e: Pointer_Event) {
	b := e.button
	held, tag := ix.held[b], ix.held_tag[b]
	r.released[b] = held
	if held != 0 && !ix.dragging[b] && is_under(s, e.pos, held, tag) {
		r.clicked[b] = held
		if b == .Left {r.click_count = ix.clicks.count if ix.clicks.id == held else 1}
		if b == .Left && tag != 0 {r.clicked_text = {held, tag}}
	}
	if drag, in_progress := drag_in_progress(ix); b == .Left && in_progress {
		r.drag_release = Drag_Release{item = drag.item, target = drop_target_at(s, e.pos, drag.item)}
	}
	release_capture(ix, b)
}

// Lets go of every button that holds box `id`, and forgets its last click,
// for a control disabled while it is pressed. Routing saw the previous frame,
// where the control was enabled. A drag between boxes that the control was
// the source of ends here, partway through a build pass: boxes built before
// this call saw it in progress, so the pass is built again.
@(private)
release_held_by :: proc(cx: ^Context, id: Id) {
	_, was_dragging := drag_in_progress(&cx.ix)
	for button in Mouse_Button {
		if cx.ix.held[button] == id {release_capture(&cx.ix, button)}
	}
	if cx.ix.clicks.id == id {cx.ix.clicks = {}}
	if _, dragging := drag_in_progress(&cx.ix); was_dragging && !dragging {cx.curr.consumed_input = true}
}

// Lets go of `button`: no box holds it any more. A drag between boxes that
// the left button held ends with it, as cancelled (drag_stop). `release` has
// by then named the target that may still take the drop. Escape and a control
// that is disabled while it is pressed come here too, and for them the drag
// stays cancelled.
@(private)
release_capture :: proc(ix: ^Interaction, button: Mouse_Button) {
	if button == .Left {drag_stop(ix)}
	ix.held[button], ix.held_senses[button], ix.held_tag[button], ix.dragging[button] = 0, {}, 0, false
}

// Picks the target of a scroll at `pos` and keeps the run going (see route).
// A zero delta, as a pinch has, wants no particular side, and picks no axis
// for the run to hold to.
@(private = "file")
scroll_target :: proc(s: ^Routing_Snapshot, ix: ^Interaction, pos, delta: Logical, now_ns: i64) -> Id {
	LATCH_NS :: SCROLL_LATCH_MS * 1_000_000
	if latch, running := ix.scroll_latch.?; running && now_ns <= latch.deadline_ns && !far(pos, latch.origin, SCROLL_LATCH_SLOP) {
		for &h, i in s.hitboxes {
			if h.id != latch.target {continue}
			if blocked_above(s, pos, i) {break}
			ix.scroll_latch = Scroll_Latch{latch.target, latch.origin, now_ns + LATCH_NS, run_axis(h.axes, latch.axis, delta)}
			return latch.target
		}
	}
	want: Scroll_Room
	switch {
	case abs(delta.x) > abs(delta.y):
		want = {.Right} if delta.x > 0 else {.Left}
	case delta.y > 0:
		want = {.Bottom}
	case delta.y < 0:
		want = {.Top}
	}
	first, roomy: ^Hitbox
	u := under(s, pos)
	for h in under_next(&u) {
		if .Scroll not_in h.senses {continue}
		if first == nil {first = h}
		if want != {} && want <= h.room {
			roomy = h
			break
		}
	}
	target := roomy if roomy != nil else first
	if target == nil {
		ix.scroll_latch = nil
		return 0
	}
	ix.scroll_latch = Scroll_Latch{target.id, pos, now_ns + LATCH_NS, run_axis(target.axes, nil, delta)}
	return target.id
}

// The axis a run of scrolls holds to once a scroll of `delta` has joined it.
// `axes` are the axes its target scrolls on, and `held` is the axis the run
// held to before this scroll. Only a run whose target scrolls on both axes
// holds to one: the one it has, or else the larger axis of `delta`, and the
// vertical one when both parts are equal. A zero delta picks none.
@(private = "file")
run_axis :: proc(axes: Axes, held: Maybe(Axis), delta: Logical) -> Maybe(Axis) {
	if axes != {.X, .Y} {return nil}
	if held != nil || delta == {} {return held}
	return Axis.X if abs(delta.x) > abs(delta.y) else Axis.Y
}

// The part of a scroll's `delta` that the run in progress keeps: all of it,
// unless the run holds to one axis (Scroll_Latch.axis). Then it keeps the
// part along that axis and drops the other. A scroll whose other part is
// SCROLL_AXIS_UNLOCK_RATIO times the held one and SCROLL_AXIS_UNLOCK_PX long
// or more turns the run: from this scroll on it holds to the other axis.
// `route` calls it once scroll_target has begun the run or kept it going.
@(private = "file")
scroll_axis_filter :: proc(ix: ^Interaction, delta: Logical) -> Logical {
	latch, running := &ix.scroll_latch.?
	if !running {return delta}
	axis, held := latch.axis.?
	if !held {return delta}
	along, across := abs(delta[int(axis)]), abs(delta[1 - int(axis)])
	if across >= SCROLL_AXIS_UNLOCK_PX && across >= along * SCROLL_AXIS_UNLOCK_RATIO {
		axis = Axis(1 - int(axis))
		latch.axis = axis
	}
	kept: Logical
	kept[int(axis)] = delta[int(axis)]
	return kept
}

// Whether a box that blocks the pointer at `p` (a modal's scrim, a menu) is
// painted above hit box `at`. A latched run of scrolls ends there: it may go
// on while the pointer leaves its box, also onto the menu or dialog that holds
// it, but not through something that has opened over it.
@(private = "file")
blocked_above :: proc(s: ^Routing_Snapshot, p: Logical, at: int) -> bool {
	for &h in s.hitboxes[at + 1:] {
		if .Block in h.senses && holds(h.rect, p) {return true}
	}
	return false
}

// Appends typed text to Routed.text. The first piece is used as it is; a
// second one is copied with it into ix.text. False when it does not fit.
@(private = "file")
merge_text :: proc(ix: ^Interaction, r: ^Routed, s: string) -> bool {
	if r.text == "" {
		r.text = s
		return true
	}
	n := len(r.text)
	if n + len(s) > MAX_ROUTED_TEXT {return false}
	if raw_data(r.text) != raw_data(ix.text[:]) {copy(ix.text[:], r.text)}
	copy(ix.text[n:], s)
	r.text = string(ix.text[:n + len(s)])
	return true
}

@(private = "file")
accepts_text :: proc(s: ^Routing_Snapshot, id: Id) -> bool {
	if id == 0 {return false}
	for &h in s.hitboxes {
		if h.id == id {return .Text_Input in h.senses}
	}
	return false
}

// Farther apart than `distance`, in logical px.
@(private = "file")
far :: proc(a, b: Logical, distance: f32) -> bool {
	d := a - b
	return d.x * d.x + d.y * d.y > distance * distance
}

// Keeps hover and held state from `r`, drops everything event-derived (presses,
// releases, clicks, a link's click, drag and scroll deltas, pinch, actions, a
// focus move, text, IME, clipboard, dismissals, window events, a drag's
// release, and the end of the drag before): the second build pass sees no
// events, because each event is delivered once.
//
// Held buttons and drags live in Interaction, not in Routed, so they carry over
// by themselves; of a Routed only the hover stack, the link under the pointer,
// and the drop target that a drag is over are state. They come from `hover`,
// which the caller found against the layout the next pass is built on
// (route_hover). So a target keeps reporting the drag over it in every pass,
// the settle check's included.
@(private)
routed_quiet :: proc(r: Routed, hover: Routed) -> Routed {
	return {hover = hover.hover, hover_len = hover.hover_len, hot = hover.hot, hover_text = hover.hover_text, drop_over = hover.drop_over}
}

// ---------------------------------------------------------------------------
// Focus. Requests are collected during the build and resolved after every
// pass, highest priority first, so call order never decides who gets focus.
// A pass whose requests moved focus is not settled: the pass after it is
// built with focus where it went, so the frame that is shown draws one
// focused box, whichever was built first and whatever moved focus (a press, a
// request from code, a modal that opens or closes). Requests made in the
// first pass stay through the later passes: a click that focuses a field is
// only seen by the first pass.
// ---------------------------------------------------------------------------

Focus_Priority :: enum u8 {
	Restore, // an overlay closed: give focus back to its opener
	Autofocus, // a modal opened: its first focusable box
	Keyboard, // an arrow or navigation key moved between options
	Explicit, // take_focus = true, or a click on a focusable box
}

// Within one priority the last request wins. An Autofocus request names the
// focus scope (a modal) whose first stop takes focus.
@(private)
request_focus :: proc(cx: ^Context, id: Id, priority: Focus_Priority) {
	if id != 0 && current_box(cx).layer != TOOLTIP_LAYER {cx.focus_requests[priority] = id}
}

// Applies the frame's requests after a pass, against that pass's routing
// snapshot, which only exists after layout and collect; that is why
// resolution happens here and not inside the widget call. Returns whether
// focus moved, and whether it moved the way the keyboard moves it.
//
//   Explicit   the box it names
//   Keyboard   the box it names, showing keyboard focus
//   Autofocus  the first focus stop of the scope it names, or the scope itself
//              (a modal with nothing to focus takes the keys itself)
//   Restore    the box it names, or, when the topmost open modal does not
//              allow that box, that modal's first stop or the modal
//
// Focus that a press or take_focus moved is not shown as a focus look
// (Interaction.focus_visible); the other priorities leave that as it was.
//
// `by_keyboard` is true when a Keyboard or an Autofocus request moved focus
// while the focus look shows. `frame` then has the box scrolled into view
// (Context.focus_moved_frame), as it does for Tab. An Explicit request hides
// the look, and a Restore gives focus back to a box the person left, so
// neither scrolls anything.
@(private)
resolve_focus :: proc(cx: ^Context) -> (moved, by_keyboard: bool) {
	s := &cx.curr.routing
	for priority in ([?]Focus_Priority{.Explicit, .Keyboard, .Autofocus, .Restore}) {
		target := cx.focus_requests[priority]
		if target == 0 {continue}
		switch priority {
		case .Explicit:
			cx.ix.focus_visible = false
		case .Keyboard:
			cx.ix.focus_visible = true
		case .Autofocus:
			target = first_stop(s, target)
		case .Restore:
			if !modal_allows(s, target) {target = first_stop(s, s.modal)}
		}
		moved = target != cx.ix.focused
		cx.ix.focused = target
		by_keyboard = moved && cx.ix.focus_visible && (priority == .Keyboard || priority == .Autofocus)
		return
	}
	return
}

// Focus on a box that the frame shown did not build goes: nothing has focus,
// so a box built later does not come back focused.
@(private)
drop_unbuilt_focus :: proc(cx: ^Context) {
	for &d in cx.curr.routing.dispatch {
		if d.id == cx.ix.focused {return}
	}
	cx.ix.focused = 0
}

// The first focus stop in `scope`, or the scope itself when it has none.
@(private = "file")
first_stop :: proc(s: ^Routing_Snapshot, scope: Id) -> Id {
	for stop in s.focus_order {
		if stop.scope == scope {return stop.id}
	}
	return scope
}
