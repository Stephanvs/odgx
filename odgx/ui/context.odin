// Package ui is the immediate-mode core. Every frame the application rebuilds a
// tree of boxes; the core routes input against the previous frame's layout,
// lays the new tree out, and paints a draw.List. It never calls an OS or a GPU
// API, so the whole package runs headless and deterministically (package uitest).
//
// Who owns what:
//   Application state  The application. Widgets borrow it by pointer for the
//                      duration of one call (a ^Text_Field, a ^List_State, a
//                      ^Popup) and never keep the pointer past that call.
//   Visual leftovers   The core's State_Table, keyed by Id: hover and press fades,
//                      tooltip timers, caret blink, last rect. Losing an entry is
//                      harmless, so entries die the first frame their box is not built.
//   Frame records      Two Frames alternate. `prev` is the last frame that was
//                      built: its hit boxes, focus order, and action handlers
//                      route this frame's input. `curr` is being built.
//
// Which frame input is routed against. Always the most recent frame built. That
// is the frame on screen, with one deliberate exception: when several discrete
// events are already queued (a shortcut followed by typed characters), each one
// is routed against the result of the one before it, and only the last frame of
// the burst is shown. That is what makes type-ahead land where the user meant
// it: the shortcut opens the palette, and the characters go to the palette.
//
// Files of this package:
//   context.odin  Context, the frame procedure, scheduling, windows, wakers
//   ids.odin      Id derivation and the State_Table
//   box.odin      Box, Style, Signal, containers and leaves, interact
//   layout.odin   the layout passes
//   input.odin    input events (the platform port), routing, focus
//   keymap.odin   actions, key bindings, key contexts
//   paint.odin    animation and draw-list emission
//   theme.odin    Zed-derived theme tokens and metrics
//   widgets.odin  buttons, text fields, lists, tabs, title bar
//   overlay.odin  popups, context menus, modals, tooltips
//   canvas.odin   custom drawing and retained layers
package ui

import "core:mem"
import "core:mem/virtual"
import "trellis:draw"
import "trellis:text"

Rect :: draw.Rect
Color :: draw.Color

// Chrome and key-label conventions (title-bar buttons, "Ctrl" or "⌘"). Never a
// behavior switch inside the core.
OS :: enum u8 {
	Windows,
	Mac,
	Linux,
}

when ODIN_OS == .Darwin {
	DEFAULT_OS :: OS.Mac
} else when ODIN_OS == .Windows {
	DEFAULT_OS :: OS.Windows
} else {
	DEFAULT_OS :: OS.Linux
}

MAX_PASSES :: #config(TRELLIS_MAX_BUILD_PASSES, 2)
MAX_LAYERS :: 8 // base, nested overlays, tooltips last

// Every limit has a default; zero means "use the default".
//
// What happens at a limit. Reaching one usually means a list is not virtualized,
// which is a bug to fix, so debug builds assert with a message that names the
// limit. A shipped application should not die of it, so release builds drop
// what does not fit (the box and its subtree, the instance, the slot), keep
// going, and report which limits were hit in Frame_Result.over_limit.
Limits :: struct {
	max_boxes:       int, // per frame; 0 = 16_384
	max_depth:       int, // open boxes; 0 = 256
	max_slots:       int, // live State_Table entries; 0 = 16_384
	max_instances:   int, // immediate instances per frame; 0 = 262_144
	frame_arena_mib: int, // reserve per Frame; 0 = 64
}

Limit :: enum u8 {
	Boxes,
	Depth,
	Slots,
	Instances,
}
Limits_Hit :: distinct bit_set[Limit; u8]

OS_Settings :: struct {
	double_click_ms: i64, // 0 = 500
	drag_threshold:  f32, // logical px; 0 = 4
	caret_blink_ms:  i64, // 0 = 530; negative = never blink
}

// What a Context is built from. The services are shared by every window of a
// host and are main-thread only.
Context_Desc :: struct {
	text_system: ^text.System,
	theme:       ^Theme,
	keymap:      ^Keymap,
	store:       ^draw.Retained_Store, // nil when no canvas draws retained layers
	os:          OS,
	settings:    OS_Settings,
	limits:      Limits,
	allocator:   mem.Allocator,
}

Error :: enum u8 {
	None,
	Out_Of_Memory,
}

// One window's UI. The host (or a test harness) owns it and passes it to every
// call; there is no global or thread-local current context, so two windows are
// two Contexts and cannot build into each other.
Context :: struct {
	desc:           Context_Desc,
	limits:         Limits, // desc.limits with defaults applied
	frames:         [2]Frame,
	prev:           ^Frame, // read-only during a frame: the last frame built, which routes this frame's input
	curr:           ^Frame, // being built
	state:          State_Table,
	ix:             Interaction, // pointer, buttons, focus, pending chord: persists across frames
	routed:         Routed, // this pass's routing result: what signals report
	input:          Frame_Input,
	frame:          u64,
	pass:           int,
	dt:             f32, // seconds since the previous frame, clamped to [0, 0.05]
	stack:          [dynamic]Box_Index, // open boxes, innermost last
	actions_out:    [dynamic]Window_Action, // kept across passes; returned, then cleared next frame
	focus_requests: [Focus_Priority]Id, // cleared at frame start, kept across passes, resolved once after the last pass
	popups:         [dynamic]^Popup, // open overlay scopes, innermost last; each pointer lives only inside its scope
	out:            Window_Out,
	request:        bool, // request_frame was called this frame
	in_frame:       bool,
}

// One frame's worth of boxes and everything derived from them. Two of these
// alternate; all their memory comes from `arena`, freed whole when the record
// is reused two frames later.
Frame :: struct {
	arena:           virtual.Arena,
	allocator:       mem.Allocator,
	boxes:           [dynamic]Box, // [0] is the nil box; links are indices
	layer_roots:     [MAX_LAYERS]Box_Index, // a full-window root per overlay layer, created on demand
	hitboxes:        [dynamic]Hitbox, // paint order, after layout
	focus_order:     [dynamic]Focus_Stop, // paint order, after layout
	handlers:        [dynamic]Handler, // (box, action) pairs declared by ui.action
	canvases:        [dynamic]Canvas_Rec, // canvas recordings, spliced in during paint
	lines:           [dynamic]text.Line, // wrapped lines of every label, ranges per box
	draw:            draw.List,
	consumed_input:  bool, // a widget reported an input-derived signal this pass
	size_mismatch:   bool, // a widget built against a size that layout did not confirm
	deferred_glyphs: bool, // some glyphs are not drawn yet (see text.Glyph_Status): ask for another frame
	over_limit:      Limits_Hit, // limits this frame ran into
}

Frame_Input :: struct {
	time_ns:        i64, // monotonic; the only clock the core reads
	events:         []Event, // queued since the last frame, oldest first; a frame consumes a prefix
	size:           [2]f32, // client area, logical px
	scale:          f32, // physical px per logical px: 1, 1.25, 1.5, 2, ...
	active:         bool, // the window has OS focus
	maximized:      bool,
	presented_hash: u64, // Frame_Result.hash of the last frame actually shown; the presenter owns it
}

Next_Frame :: struct {
	asap:        bool, // an animation is running or request_frame was called: next vsync
	deadline_ns: i64, // 0 = none; else the earliest timer (caret blink, tooltip delay, chord timeout)
}

Frame_Result :: struct {
	draw:    ^draw.List, // valid until this Context's next frame
	hash:    u64, // of everything in `draw`; equal hashes draw equal pixels
	present: bool, // hash != input.presented_hash: showing this frame would change the screen
	taken:   int, // events consumed; the caller drops input.events[:taken]
	next:    Next_Frame,
	out:     ^Window_Out, // window state to publish; applying it twice changes nothing
	actions: []Window_Action, // one-shot requests, in order
	over_limit: Limits_Hit, // empty in a healthy frame; see Limits
}

Build_Proc :: #type proc(cx: ^Context, user: rawptr)

context_init :: proc(cx: ^Context, desc: Context_Desc) -> Error {
	unimplemented()
}

context_destroy :: proc(cx: ^Context) {
	unimplemented()
}

// Runs one frame: route, build (once or twice), lay out, paint, schedule.
// The host calls it for real windows; uitest calls it with synthetic input.
frame :: proc(cx: ^Context, input: Frame_Input, build: Build_Proc, user: rawptr) -> Frame_Result {
	// ensure(!cx.in_frame, "ui.frame re-entered: frames never nest")
	// cx.in_frame = true; cx.frame += 1; clear(&cx.actions_out); cx.request = false
	// cx.dt = clamp(f32(input.time_ns - cx.input.time_ns) / 1e9, 0, 0.05)   (real time, not 1/refresh)
	// cx.input = input
	// text.begin_frame(cx.desc.text_system)
	//
	// 1. Route. A pure function of the previous frame and the event queue. It
	//    consumes events up to and including the first discrete one (a button
	//    press or release, or a key that resolves to an action); moves coalesce
	//    to the latest position, scrolls and pinches sum, and plain text runs
	//    merge. So a shortcut that opens a palette and the characters typed right
	//    after it land in different frames, and the characters reach the palette.
	//    cx.routed, taken := route(cx.prev, &cx.ix, cx.desc.keymap, input, cx.desc.settings)
	//
	// 2. Build, at most MAX_PASSES times.
	//    for cx.pass = 0; ; cx.pass += 1 {
	//        pass_begin(cx)       reset cx.curr; open the root (window-sized column, a dispatch node)
	//        build(cx, user)
	//        pass_end(cx)         ensure(len(cx.stack) == 1); close the root
	//        layout(cx, cx.curr)  rects, clips, wrapped lines; copies rects into State_Table slots
	//        collect(cx, cx.curr) hit boxes and focus stops in paint order
	//        hover := route_hover(cx.curr, &cx.ix)    the pointer against the new layout
	//        unsettled := cx.curr.consumed_input || cx.curr.size_mismatch || hover != cx.routed.hover
	//        if !unsettled || cx.pass + 1 >= MAX_PASSES {
	//            cx.routed.hover = hover
	//            if unsettled { cx.request = true }       out of passes: show this, settle next frame
	//            break
	//        }
	//        cx.routed = routed_quiet(cx.routed, hover)   events stay delivered exactly once
	//    }
	//    Why: a click mutates application state partway through the build, so
	//    widgets built before the click saw the old state. Rebuilding once,
	//    without the events, makes the presented frame consistent. RAD instead
	//    renders four more frames after any input.
	//
	// 3. resolve_focus(cx): one winner by priority, not call order:
	//    take_focus and clicks > modal autofocus > restore-on-close.
	// 4. animating := animate(cx)  hot/active/focus/open fades with cx.dt; new boxes start settled
	// 5. paint(cx); text.flush_uploads(cx.desc.text_system, &cx.curr.draw); text.end_frame(cx.desc.text_system)
	// 6. state_evict(&cx.state, cx.frame, cx.pass)   entries the final pass did not build
	// 7. publish_window_out(cx)            cursor, IME caret rect, hit regions for the title bar
	// 8. next := Next_Frame{asap = animating || cx.request || cx.curr.deferred_glyphs,
	//                       deadline_ns = earliest_timer(cx)}
	//    hash := draw.list_hash(&cx.curr.draw)    (retained layer versions are inside; uploads are not)
	//    present := hash != input.presented_hash
	//    The presenter, not the core, records what was shown: a host that skips
	//    presenting mid-burst simply does not update its presented_hash.
	// 9. cx.prev, cx.curr = cx.curr, cx.prev;  cx.in_frame = false
	//    return {&cx.prev.draw, hash, present, taken, next, &cx.out, cx.actions_out[:], cx.prev.over_limit}
	unimplemented()
}

// Asks for another frame at the next vsync even if nothing else happens. For
// work the application knows is pending (a channel with queued batches).
request_frame :: proc(cx: ^Context) {
	unimplemented()
}

// True during the second build pass of a frame.
//
// The contract a build procedure lives by: it may run twice in one frame. The
// first pass delivers this frame's input. If that pass consumed input, or the
// layout it produced contradicts what the build assumed (hover, a list's
// viewport height), the build runs once more with no input, and only that
// second result is shown. Two rules follow:
//   1. React to input through signals and ui.action. They fire in the first
//      pass only, so every handler runs once.
//   2. Do work that is not a reaction to input (draining a channel, advancing a
//      simulation) under `if !ui.settling(cx)`, so it also runs once per frame.
// Everything else a build does is reading application state and describing
// boxes, which is safe to repeat.
settling :: proc(cx: ^Context) -> bool {
	// return cx.pass > 0
	unimplemented()
}

theme :: proc(cx: ^Context) -> ^Theme {
	unimplemented()
}

// ---------------------------------------------------------------------------
// Windows. The core describes; the host acts after the frame. A frame never
// calls into the OS, which is what keeps frames from nesting.
// ---------------------------------------------------------------------------

Chrome :: enum u8 {
	Custom, // the application draws the title bar with ui.title_bar
	System, // OS decorations
}

Window_Desc :: struct {
	title:     string,
	size:      [2]f32, // logical px; zero = 1280 x 800
	min_size:  [2]f32, // zero = 360 x 240
	chrome:    Chrome,
	maximized: bool,
}

Cursor :: enum u8 {
	Arrow,
	Pointer,
	Text,
	Resize_EW,
	Resize_NS,
	Grab,
	Grabbing,
	Not_Allowed,
}

// What the OS must know between frames, published after every frame so the
// platform can answer synchronous questions (WM_NCHITTEST, NSTextInputClient)
// from a copy instead of calling into the UI.
Hit_Zone :: enum u8 {
	Client,
	Caption, // drags the window; the OS adds snap, double-click maximize, system menu
	Minimize,
	Maximize, // on Windows 11 this zone shows the snap-layout flyout on hover
	Close,
}

Hit_Region :: struct {
	rect: Rect,
	zone: Hit_Zone,
}

MAX_HIT_REGIONS :: 64

// Offsets here are UTF-16 code units, because that is what the OS text services
// ask in (NSTextInputClient, IMM32). Everything else in ui counts UTF-8 bytes.
// The conversion happens once, in publish_window_out, and the field names say
// which unit they hold.
Ime_State :: struct {
	active:          bool, // a text field has focus
	caret:           Rect, // window space, logical px: where the candidate window goes
	selection_utf16: [2]int, // selection within the field
	marked_utf16:    [2]int, // composition range within the field
}

// Plain data with no pointers, so a copy is a copy: the platform keeps its own
// by value and never reads UI memory between frames.
Window_Out :: struct {
	cursor:       Cursor,
	ime:          Ime_State,
	regions:      [MAX_HIT_REGIONS]Hit_Region, // topmost first; first containing region wins; none = Client
	region_count: int,
}

Clipboard_Write :: struct {
	text: string,
}

// Answered by a Clipboard_Event in a later frame (the host runs that frame
// at once). Keeps clipboard reads out of the build.
Clipboard_Read :: struct {
	target: Id,
}

Minimize_Window :: struct {}
Toggle_Maximize :: struct {}
Close_Window :: struct {}

Open_Window :: struct {
	desc:  Window_Desc,
	user:  rawptr,
	build: Build_Proc,
}

Window_Action :: union {
	Clipboard_Write,
	Clipboard_Read,
	Minimize_Window,
	Toggle_Maximize,
	Close_Window,
	Open_Window,
}

// Opens another window after this frame. `build` receives `user` typed, the
// same as host.open_window.
open_window :: proc(cx: ^Context, desc: Window_Desc, user: ^$T, build: proc(cx: ^Context, user: ^T)) {
	// append(&cx.actions_out, Open_Window{desc, rawptr(user), transmute(Build_Proc)build})
	unimplemented()
}

clipboard_set :: proc(cx: ^Context, s: string) {
	unimplemented()
}

// ---------------------------------------------------------------------------
// Waking a window from another thread.
// ---------------------------------------------------------------------------

// A thread-safe doorbell for one window. Ringing it makes the host run that
// window's next frame. It carries no data: data travels in the application's
// own channels, so the core never shares memory with a background thread.
// Copyable, allocation-free, and harmless after its window closed (the host
// checks a generation and ignores stale rings).
Waker :: struct {
	data: rawptr,
	ring: proc "contextless" (data: rawptr),
}

// Trivial bodies are written out where unimplemented() could not be called
// (a "contextless" procedure has no context to report through).
wake :: proc "contextless" (w: Waker) {
	if w.ring != nil {
		w.ring(w.data)
	}
}
