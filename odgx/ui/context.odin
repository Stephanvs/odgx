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
//   styled_text.odin  labels whose byte ranges paint in their own colors and rules, and links in them
//   theme.odin    Zed-derived theme tokens and metrics
//   widgets.odin  buttons, text fields, lists, tabs, title bar
//   form_controls.odin  unstyled form controls with application-owned values
//   scroll.odin   the scroll view, its thumbs, and scrolling a box into view
//   motion.odin   tweens and cycles: values that move over time, owned by the application
//   drag.odin     drag and drop between boxes: sources, drop targets, the preview
//   choices.odin  radio groups and listboxes
//   overlay.odin  popups, context menus, modals, tooltips
//   canvas.odin   custom drawing and retained layers
package ui

import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "odgx:draw"
import "odgx:text"

// This package measures everything in logical pixels: every position, size,
// and rectangle below is a Logical or a Rect. Neither can be handed to package
// draw as target pixels without draw.to_target, which paint calls with the
// window's scale (see the Units note at the top of package draw).
Logical :: draw.Logical
Rect :: draw.Logical_Rect
Color :: draw.Color
// The radii of a box's four corners (Style.radius) or of a canvas rect, in
// logical px here: top left, top right, bottom right, bottom left. A scalar
// gives all four.
Corners :: draw.Corners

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

MAX_PASSES :: #config(ODGX_MAX_BUILD_PASSES, 2)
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
	max_text_ranges: int, // the ranges every styled_label of one build pass keeps, together; 0 = 16_384. One label keeps at most MAX_TEXT_RANGES_PER_LABEL
	frame_arena_mib: int, // reserve per Frame; 0 = 64. A canvas recording leaves an eighth of it free for the rest of the frame, and is cut short past that (Limit.Instances)
}

Limit :: enum u8 {
	Boxes,
	Depth,
	Slots,
	Instances,
	Commands, // draw.MAX_CMDS: every retained draw takes a command of its own
	Clips, // the draw list's clip table: an instance whose clip differs from the one before it takes an entry
	Transforms, // a canvas's transform table, and the draw list's: a transform that differs from the one before it takes an entry
	Text_Ranges, // the ranges of one styled_label, or of every one in a build pass (Limits.max_text_ranges). A label keeps the ranges that came before the one that did not fit, and its whole text
}
Limits_Hit :: distinct bit_set[Limit; u8]

@(private, rodata)
LIMIT_MESSAGES := [Limit]string {
	.Boxes      = "ODGX: box limit; use uniform_list for long lists or raise Limits.max_boxes",
	.Depth      = "ODGX: depth limit; raise Limits.max_depth",
	.Slots      = "ODGX: state table full; raise Limits.max_slots",
	.Instances  = "ODGX: instance limit; raise Limits.max_instances",
	.Commands   = "ODGX: draw command limit; a frame holds draw.MAX_CMDS commands, and each retained draw takes one",
	.Clips      = "ODGX: clip limit; a frame holds 65,535 clips, and each label that overflows its box needs one of its own",
	.Transforms = "ODGX: transform limit; a frame and each canvas hold 65,535 transforms, and a transform that differs from the one before takes one",
	.Text_Ranges = "ODGX: text range limit; a styled_label keeps 256 ranges, and a build pass Limits.max_text_ranges",
}

// The policy written on Limits, in one place.
@(private)
limit_hit :: proc(cx: ^Context, limit: Limit) {
	when ODIN_DEBUG {
		panic(LIMIT_MESSAGES[limit])
	}
	cx.curr.over_limit += {limit}
}

OS_Settings :: struct {
	double_click_ms: i64, // 0 = 500
	drag_threshold:  f32, // logical px; 0 = 4
	caret_blink_ms:  i64, // 0 = 530; negative = never blink
	// The person asked the OS for less motion. `tween` then rests at its
	// target at once and `cycle` stays at 0, and neither asks for a frame. The
	// fades of hover, press, focus, and an opening overlay change colors and
	// move nothing, so they run as they do without it. No platform reports it
	// yet.
	reduce_motion:   bool,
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
	checks:      bool, // look for Findings (see Finding) and enforce the frame's allocation rule (see `frame`). Costs one more build pass on a settled frame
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
	prev:           ^Frame, // read-only during a frame: the last frame built. Routing is given only its `routing` snapshot
	curr:           ^Frame, // being built
	state:          State_Table,
	ix:             Interaction, // pointer, buttons, focus, pending chord: persists across frames
	routed:         Routed, // this pass's routing result: what signals report
	input:          Frame_Input,
	frame:          u64,
	pass:           int,
	dt:             f32, // seconds since the previous frame, however many; 0 if the clock went back. A fade is an exponential approach, which is stable for any step
	stack:          [dynamic]Box_Index, // open boxes, innermost last
	actions_out:    [dynamic]Window_Action, // kept across passes, in the frame arena: returned, and valid until the next frame
	focus_requests: [Focus_Priority]Id, // cleared at frame start, kept across passes, resolved after each pass
	choice:         ^Choice_Build, // innermost radio group or listbox while building its options
	popups:         [dynamic]Popup_Scope, // open overlay scopes, innermost last
	out:            Window_Out,
	request:        bool, // request_frame was called this frame
	wake_at:        Maybe(i64), // the earliest request_frame_at of this frame; nil = none was made
	in_frame:       bool,
	// The frame that scrolls the box with keyboard focus into view: in each of
	// its passes, every scroll view around that box gets it as the box to show
	// (scroll_into_view). It is the frame in which keyboard focus moved, by Tab
	// or Shift+Tab or by a focus request at Keyboard or Autofocus priority while
	// the focus look showed. When the move came out of that frame's last pass,
	// it is the frame after, which that pass asks for. A frame number and not a
	// flag, so that every pass of the frame agrees and no later frame scrolls
	// anything: the person can scroll the box out of view again.
	focus_moved_frame: u64,
	// The link under the pointer as the last pass built reported it to every
	// styled_label (Routed.hover_text). A label returns its hovered link after
	// it is built, so a build that draws the link's hover look from it draws
	// it one pass late: a pass that reports another link than the pass before
	// is not settled.
	hover_text_reported: Text_Hit,
}

// One frame's worth of boxes and everything derived from them. Two of these
// alternate; all their memory comes from `arena`, freed whole when the record
// is reused two frames later.
Frame :: struct {
	arena:           virtual.Arena,
	allocator:       mem.Allocator,
	boxes:           [dynamic]Box, // [0] is the nil box; links are indices
	layer_roots:     [MAX_LAYERS]Box_Index, // a full-window root per overlay layer, created on demand
	routing:         Routing_Snapshot, // hit boxes, focus order, dispatch path, and action handlers: everything the next frame's routing may read of this one
	canvases:        [dynamic]Canvas_Rec, // canvas recordings, spliced in during paint; [0] is the nil recording
	lines:           [dynamic]text.Line, // wrapped lines of every label, ranges per box
	draw:            draw.List,
	consumed_input:  bool, // a widget reported an input-derived signal this pass
	size_mismatch:   bool, // a widget built against a size that layout did not confirm
	moved:           bool, // layout put a box with state somewhere other than the rect its signal reported
	scroll_adjusted: bool, // layout scrolled a box by another offset than the build sent, or found another extent or size for it than the build read (see Scroll_Record)
	in_motion:       bool, // a tween or a cycle that this pass called still moves. The last pass built is the one shown, so its answer decides whether the frame asks for the next refresh (see motion.odin)
	next_step:       Maybe(i64), // when the first of the stepped cycles that this pass called takes its next step; nil = none was called. The last pass's answer decides, as for in_motion
	text_ranges:     int, // the ranges the styled labels of this pass kept, against Limits.max_text_ranges
	deferred_glyphs: bool, // some glyphs are not drawn yet (see text.Glyph_Status): ask for another frame
	over_limit:      Limits_Hit, // limits this frame ran into, in any of its passes
	findings:        [dynamic]Finding, // what the checks found in this frame; empty unless Context_Desc.checks
}

Frame_Input :: struct {
	time_ns:        i64, // monotonic; the only clock the core reads
	events:         []Event, // queued since the last frame, oldest first; a frame consumes a prefix
	size:           Logical, // client area
	scale:          f32, // physical px per logical px: 1, 1.25, 1.5, 2, ...
	active:         bool, // the window has OS focus
	maximized:      bool,
	presented_hash: u64, // Frame_Result.hash of the last frame actually shown; the presenter owns it
}

Next_Frame :: struct {
	asap:        bool, // an animation is running (a fade, a tween, a cycle) or request_frame was called: next vsync
	deadline_ns: i64, // 0 = none; else the earliest timer (caret blink, tooltip delay, chord timeout, the next step of a stepped cycle, the application's request_frame_at)
}

Frame_Result :: struct {
	draw:    ^draw.List, // valid until this Context's next frame
	hash:    u64, // of everything in `draw`; equal hashes draw equal pixels
	present: bool, // hash != input.presented_hash: showing this frame would change the screen
	taken:   int, // events consumed; the caller drops input.events[:taken]. 0 when a chord's timeout action was the whole batch, and the next frame takes them
	next:    Next_Frame,
	out:     ^Window_Out, // window state to publish; applying it twice changes nothing
	actions: []Window_Action, // one-shot requests, in order
	over_limit: Limits_Hit, // empty in a healthy frame; see Limits
	findings: []Finding, // empty in a healthy frame, and always when Context_Desc.checks is off; valid until this Context's next frame
}

// ---------------------------------------------------------------------------
// Findings: what a checking frame noticed about how the window was built.
// Each one names the call site to fix. They are looked for only when
// Context_Desc.checks is set. The host sets it in debug builds and prints each
// call site once. uitest always sets it, and a finding ends the test.
// ---------------------------------------------------------------------------

Finding :: union {
	Unsettled,
	Unnamed_Control,
	Unanchored_Float,
}

Unsettled_Reason :: enum u8 {
	Structure, // a box appeared, disappeared, or changed place in the tree
	Content, // the same box was described differently: style, text, flags, senses, scrolling, placement (Float), decoration, or what a canvas recorded
	Action, // the extra pass emitted a Window_Action: the build acts with no input to react to
}

// The build procedure is not repeatable. A pass came out settled (it consumed
// no input, layout confirmed every size it assumed, every rect its signals
// reported, and every scroll offset it sent, neither hover, the link under the
// pointer, nor the drop target that a drag is over changed, and its styled
// labels reported the link under the pointer that the pass before did),
// so building again from the same state has to describe the same window. The
// check built once more, and it did not. The usual causes: work outside
// `if !ui.settling(cx)`, a clock other than ui.now_ns, a random number, or
// state the build writes that is not a reaction to input.
Unsettled :: struct {
	reason: Unsettled_Reason,
	id:     Id, // the first box that differs, in pre-order
	loc:    runtime.Source_Code_Location, // where that box is built
}

// A box that a person can tab to and activate (it senses Focus and Click) has
// an empty name, and so has a scroll view that is a tab stop (a view is one
// while it holds none: see scroll_view). A screen reader would announce
// nothing for it, and a test or a script cannot address it. Give the widget a
// label or a placeholder, or pass `name` (an icon-only button). Name a scroll
// view with set_accessible_name, called inside it.
Unnamed_Control :: struct {
	role: Role,
	id:   Id,
	loc:  runtime.Source_Code_Location,
}

Unanchored_Reason :: enum u8 {
	Not_Built, // no box of this frame has the anchor's Id, or the Id is 0
	Laid_Out_Later, // the anchor is built, and layout reaches it after the box that names it
}

// A box placed by an anchor (Float_Below or Float_Beside) names one that has
// no rect to place it by, so the box was put at the window's top left corner.
// Layout places boxes layer by layer, and inside a layer in the order they are
// built. Build the anchor in this frame, and before the box when both are in
// one layer, or put the box in an overlay, which is laid out after everything
// under it. One finding is reported per such box and frame.
Unanchored_Float :: struct {
	reason: Unanchored_Reason,
	anchor: Id, // the Id the placement names
	id:     Id, // the box that names it
	loc:    runtime.Source_Code_Location, // where that box is built
}

Build_Proc :: #type proc(cx: ^Context, user: rawptr)

// Allocates everything the Context keeps: the state table, both Frames' draw
// lists, and the reserve of both frame arenas. The Context points into itself
// afterwards, so it must stay where it is until context_destroy. On an error it
// holds nothing and context_destroy is still safe to call.
context_init :: proc(cx: ^Context, desc: Context_Desc) -> Error {
	assert(desc.text_system != nil && desc.theme != nil, "ui: a Context needs a text system and a theme")
	allocator := desc.allocator if desc.allocator.procedure != nil else context.allocator
	limits := desc.limits
	if limits.max_boxes == 0 {limits.max_boxes = 16_384}
	if limits.max_depth == 0 {limits.max_depth = 256}
	if limits.max_slots == 0 {limits.max_slots = 16_384}
	if limits.max_instances == 0 {limits.max_instances = 262_144}
	if limits.max_text_ranges == 0 {limits.max_text_ranges = 16_384}
	if limits.frame_arena_mib == 0 {limits.frame_arena_mib = 64}

	cx^ = {
		desc   = desc,
		limits = limits,
	}
	cx.desc.allocator = allocator
	cx.prev, cx.curr = &cx.frames[0], &cx.frames[1]
	err := state_init(&cx.state, limits.max_slots, allocator)
	for &f in cx.frames {
		if err != .None {break}
		if virtual.arena_init_static(&f.arena, uint(limits.frame_arena_mib) << 20) != nil ||
		   draw.list_init(&f.draw, limits.max_instances, allocator) != nil {
			err = .Out_Of_Memory
		}
		f.allocator = virtual.arena_allocator(&f.arena)
	}
	if err == .None {
		stack_err, popups_err: mem.Allocator_Error
		cx.stack, stack_err = make([dynamic]Box_Index, 0, limits.max_depth + 1, allocator)
		cx.popups, popups_err = make([dynamic]Popup_Scope, 0, MAX_LAYERS, allocator)
		if stack_err != nil || popups_err != nil {err = .Out_Of_Memory}
	}
	if err != .None {context_destroy(cx)}
	return err
}

context_destroy :: proc(cx: ^Context) {
	state_destroy(&cx.state)
	for &f in cx.frames {
		if f.arena.curr_block != nil {virtual.arena_destroy(&f.arena)}
		draw.list_destroy(&f.draw)
	}
	delete(cx.stack)
	delete(cx.popups)
	cx^ = {}
}

// Runs one frame: route, build (once or twice), lay out, paint, schedule.
// The host calls it for real windows; uitest calls it with synthetic input.
//
// The allocation rule, enforced when cx.desc.checks is set: everything here
// except the calls to `build` runs with context.allocator set to the panic
// allocator. A Frame's lists name the frame arena themselves, so they are
// unaffected, and a call that reaches for the default heap during route,
// layout, collect, or paint stops at its own location. The application's build
// keeps the allocator it was given.
//
// The settle check, when cx.desc.checks is set and the loop ended on a settled
// pass: that pass claims the build has nothing left to react to, so building
// once more with the same quiet routing must describe the same window. The
// extra pass is the one shown. Its window actions and focus requests are
// discarded, and an action it emits is itself a finding. In a frame that
// reached a limit, which Frame_Result.over_limit reports, a difference between
// the passes is no finding: the limit may have cut them at different places.
frame :: proc(cx: ^Context, input: Frame_Input, build: Build_Proc, user: rawptr) -> Frame_Result {
	ensure(!cx.in_frame, "ui.frame re-entered: frames never nest")
	assert(input.scale > 0, "ui.frame: Frame_Input.scale must be positive")
	cx.in_frame = true
	cx.frame += 1
	cx.request = false
	cx.wake_at = nil
	cx.focus_requests = {}
	cx.dt = max(f32(input.time_ns - cx.input.time_ns) / 1e9, 0)
	cx.input = input

	build_allocator := context.allocator
	// Not inside an `if`: a context change lasts only to the end of its block.
	context.allocator = mem.panic_allocator() if cx.desc.checks else context.allocator
	ts := cx.desc.text_system
	text.begin_frame(ts)
	f := cx.curr
	free_all(f.allocator)
	cx.actions_out = make([dynamic]Window_Action, f.allocator)
	f.findings = make([dynamic]Finding, f.allocator)
	f.deferred_glyphs = false
	f.over_limit = {}

	// Routing reads only the previous frame's snapshot.
	routed, taken := route(&cx.prev.routing, &cx.ix, cx.desc.keymap, input, cx.desc.settings)
	cx.routed = routed
	if routed.focus_moved {cx.focus_moved_frame = cx.frame}

	// A click mutates application state partway through the build, so widgets
	// built before it saw the old state. Rebuilding once without the events
	// makes the presented frame consistent.
	unsettled: bool
	for cx.pass = 0;; cx.pass += 1 {
		reported_other_link := cx.routed.hover_text != cx.hover_text_reported
		cx.hover_text_reported = cx.routed.hover_text
		run_pass(cx, build, user, build_allocator)
		refocused, by_keyboard := resolve_focus(cx)
		// The pass after this one scrolls the newly focused box into view. With
		// no pass left, the frame this one asks for does.
		if by_keyboard {cx.focus_moved_frame = cx.frame if cx.pass + 1 < MAX_PASSES else cx.frame + 1}
		hover := route_hover(&cx.curr.routing, &cx.ix)
		unsettled = f.consumed_input || f.size_mismatch || f.moved || f.scroll_adjusted || refocused || reported_other_link || hover.hover_len != cx.routed.hover_len || hover.hover != cx.routed.hover || hover.hover_text != cx.routed.hover_text || hover.drop_over != cx.routed.drop_over
		if !unsettled || cx.pass + 1 >= MAX_PASSES {
			cx.routed.hover, cx.routed.hover_len, cx.routed.hot, cx.routed.hover_text, cx.routed.drop_over = hover.hover, hover.hover_len, hover.hot, hover.hover_text, hover.drop_over
			// Out of passes: show this one, and settle in the next frame.
			if unsettled {cx.request = true}
			break
		}
		cx.routed = routed_quiet(cx.routed, hover)
	}

	if cx.desc.checks {
		if !unsettled {settle_check(cx, build, user, build_allocator)}
		for &b, i in f.boxes[1:] {
			reached := b.senses >= {.Focus, .Click} || (b.role == .Scroll_View && .Focus in b.senses)
			if reached && b.name == "" && b.label == "" {
				append(&f.findings, Unnamed_Control{role = b.role, id = b.id, loc = b.loc})
			}
			if anchor, anchored := float_anchor(b.style.float); anchored {
				if _, unusable := anchor_box(f, Box_Index(i + 1), anchor); unusable != nil {
					append(&f.findings, Unanchored_Float{reason = unusable.?, anchor = anchor, id = b.id, loc = b.loc})
				}
			}
		}
	}

	publish_cursor(cx)
	drop_unbuilt_focus(cx)
	publish_ime(cx)
	animating := animate(cx)
	paint(cx)
	text.flush_uploads(ts, &f.draw)
	text.end_frame(ts)
	state_evict(&cx.state, cx.frame, cx.pass)
	if cx.ix.pending_len > 0 {request_frame_at(cx, cx.ix.pending_deadline_ns)}
	// A drag ended in this frame, by an event or in any of its passes. The
	// next frame reports the end (drag_ended), so it is asked for here, for
	// the whole frame.
	if cx.ix.drag_end != nil {request_frame(cx)}
	// What the last pass built is what is shown, so its tweens and cycles are
	// the ones that ask. A pass before it may have called others.
	if step, stepped := f.next_step.?; stepped {request_frame_at(cx, step)}

	next := Next_Frame {
		asap        = animating || cx.request || f.deferred_glyphs || f.in_motion,
		deadline_ns = cx.wake_at.? or_else 0,
	}
	hash := draw.list_hash(&f.draw)
	cx.prev, cx.curr = cx.curr, cx.prev
	cx.in_frame = false
	return {
		draw = &cx.prev.draw,
		hash = hash,
		present = hash != input.presented_hash,
		taken = taken,
		next = next,
		out = &cx.out,
		actions = cx.actions_out[:],
		over_limit = cx.prev.over_limit,
		findings = cx.prev.findings[:],
	}
}

// One build pass into cx.curr, then its layout and its routing snapshot. The
// previous pass's boxes stay in the frame arena, which the settle check reads.
@(private = "file")
run_pass :: proc(cx: ^Context, build: Build_Proc, user: rawptr, build_allocator: mem.Allocator) {
	f := cx.curr
	a := f.allocator
	// Sized like the previous frame, so a warm frame does not grow its lists.
	f.boxes = make([dynamic]Box, 0, max(len(cx.prev.boxes), 64), a)
	f.lines = make([dynamic]text.Line, 0, max(len(cx.prev.lines), 16), a)
	f.canvases = make([dynamic]Canvas_Rec, 0, max(len(cx.prev.canvases), 1), a)
	append(&f.canvases, Canvas_Rec{}) // Canvas_Index 0 is "not a canvas"
	f.routing = {
		hitboxes    = make([dynamic]Hitbox, 0, max(len(cx.prev.routing.hitboxes), 16), a),
		focus_order = make([dynamic]Focus_Stop, 0, max(len(cx.prev.routing.focus_order), 16), a),
		dispatch    = make([dynamic]Dispatch_Node, 0, max(len(cx.prev.routing.dispatch), 16), a),
		handlers    = make([dynamic]Handler, 0, max(len(cx.prev.routing.handlers), 16), a),
		// A window with no drag source and no drop target takes no room for them,
		// and one with no link none for its tags.
		drag_boxes  = make([dynamic]Drag_Box, 0, len(cx.prev.routing.drag_boxes), a),
		text_tags   = make([dynamic]Text_Tag, 0, len(cx.prev.routing.text_tags), a),
	}
	f.layer_roots = {}
	f.consumed_input = false
	f.size_mismatch = false
	f.moved = false
	f.scroll_adjusted = false
	f.in_motion = false
	f.next_step = nil
	f.text_ranges = 0

	append(&f.boxes, Box{})
	append(
		&f.boxes,
		Box {
			id = id_derive(0, "odgx.window", {}),
			role = .Window,
			flags = {.Dispatch},
			style = {w = px(cx.input.size.x), h = px(cx.input.size.y), dir = .Column},
			loc = #location(),
		},
	)
	f.layer_roots[0] = 1
	clear(&cx.stack)
	append(&cx.stack, 1)

	checking_allocator := context.allocator
	context.allocator = build_allocator
	build(cx, user)
	context.allocator = checking_allocator

	ensure(len(cx.stack) == 1, "ui: a box opened in the build was never closed")
	layout(cx, f)
	collect(cx, f)
}

// The cursor of the hot box, or of the held one while a button is held, so a
// drag keeps its cursor when the pointer outruns the box.
@(private = "file")
publish_cursor :: proc(cx: ^Context) {
	f := cx.curr
	target := cx.routed.hot
	for held in cx.ix.held {
		if held != 0 {
			target = held
			break
		}
	}
	cx.out.cursor = .Arrow
	for &h in f.routing.hitboxes {
		if target != 0 && h.id == target {
			cx.out.cursor = f.boxes[h.box].style.cursor
			return
		}
	}
}

// The input method's view of the focused text field, from the Edit_Decoration
// on its label (field, then its clipping box, then the label). The label's text
// is what the field shows, a composition included, so its byte offsets convert
// to UTF-16 here, the one place that does.
@(private = "file")
publish_ime :: proc(cx: ^Context) {
	cx.out.ime = {handled_serial = cx.ix.text_serial}
	f := cx.curr
	if cx.ix.focused == 0 {return}
	for &field in f.boxes[1:] {
		if field.id != cx.ix.focused {continue}
		if field.role != .Text_Field || field.first == 0 {return}
		label := &f.boxes[f.boxes[field.first].first]
		edit, ok := label.deco.(Edit_Decoration)
		if !ok {return}
		shown := "" if edit.placeholder else label.label
		x := label.rect.min.x + label.style.pad[3]
		if label.run != nil {x += text.caret_x(label.run, text_px(cx, label), edit.caret)}
		lo, hi := min(edit.caret, edit.anchor), max(edit.caret, edit.anchor)
		cx.out.ime = {
			active          = true,
			caret           = {{x, label.rect.min.y}, {x + max(0, edit.paint.caret_width), label.rect.max.y}},
			selection_utf16 = {utf16_offset(shown, lo), utf16_offset(shown, hi)},
			marked_utf16    = {utf16_offset(shown, edit.compose[0]), utf16_offset(shown, edit.compose[1])},
			field           = field.id,
			handled_serial  = cx.ix.text_serial,
		}
		return
	}
}

// How many UTF-16 code units the first `at` bytes of `s` take.
@(private = "file")
utf16_offset :: proc(s: string, at: int) -> (n: int) {
	for c in s[:at] {n += 2 if c >= 0x10000 else 1}
	return
}

@(private = "file")
settle_check :: proc(cx: ^Context, build: Build_Proc, user: rawptr, build_allocator: mem.Allocator) {
	f := cx.curr
	settled := f.boxes[:]
	recorded := f.canvases[:]
	actions := len(cx.actions_out)
	focus := cx.focus_requests
	cx.routed = routed_quiet(cx.routed, cx.routed)
	cx.pass += 1
	run_pass(cx, build, user, build_allocator)
	cx.focus_requests = focus
	acted := len(cx.actions_out) > actions
	resize(&cx.actions_out, actions)
	// A limit can cut the two passes at different places, since they share
	// the frame arena, and over_limit reports it already.
	if finding, differs := first_difference(settled, f.boxes[:], recorded, f.canvases[:]); differs && f.over_limit == {} {
		append(&f.findings, finding)
	} else if acted {
		append(&f.findings, Unsettled{reason = .Action, id = f.boxes[1].id, loc = f.boxes[1].loc})
	}
}

// The first box, in pre-order, that two builds of the same state describe
// differently. A canvas box is described by its recording too: its items and
// its transforms. A retained draw is its layer and its transform; the layer's
// contents are not compared. A text run is compared by its glyphs, so a run
// shaped again in each pass into the frame arena is the same run. A styled
// label's ranges are compared one by one, in order, so ranges copied again in
// each pass are the same ranges.
@(private = "file")
first_difference :: proc(a, b: []Box, a_canvases, b_canvases: []Canvas_Rec) -> (Unsettled, bool) {
	for i in 1 ..< min(len(a), len(b)) {
		x, y := &a[i], &b[i]
		if x.id != y.id || x.parent != y.parent || x.role != y.role || x.layer != y.layer {
			return {reason = .Structure, id = y.id, loc = y.loc}, true
		}
		if x.style.properties != y.style.properties || !slice.equal(x.style.shadows, y.style.shadows) || x.label != y.label || x.name != y.name || x.range_value != y.range_value || x.flags != y.flags || x.senses != y.senses || x.scroll != y.scroll || x.scrolls != y.scrolls || x.scroll_room != y.scroll_room || x.key_context != y.key_context || !same_decoration(x.deco, y.deco) {
			return {reason = .Content, id = y.id, loc = y.loc}, true
		}
		recorded, again := a_canvases[x.canvas], b_canvases[y.canvas]
		if !same_items(recorded.items[:], again.items[:]) || !slice.equal(recorded.xforms[:], again.xforms[:]) {
			return {reason = .Content, id = y.id, loc = y.loc}, true
		}
	}
	if len(a) != len(b) {
		extra := &a[len(b)] if len(a) > len(b) else &b[len(a)]
		return {reason = .Structure, id = extra.id, loc = extra.loc}, true
	}
	return {}, false
}

@(private = "file")
same_decoration :: proc(a, b: Decoration) -> bool {
	switch x in a {
	case nil:
		return b == nil
	case Edit_Decoration:
		y, ok := b.(Edit_Decoration)
		return ok && x == y
	case Styled_Text:
		y, ok := b.(Styled_Text)
		return ok && slice.equal(x.ranges, y.ranges)
	case Picture_Decoration:
		y, ok := b.(Picture_Decoration)
		return ok && x == y
	}
	return false
}

@(private = "file")
same_items :: proc(a, b: []Canvas_Item) -> bool {
	if len(a) != len(b) {return false}
	for x, i in a {
		x_text, x_is := x.(Canvas_Text)
		y_text, y_is := b[i].(Canvas_Text)
		if !x_is || !y_is {
			if x != b[i] {return false}
			continue
		}
		if x_text.run != y_text.run && (x_text.run == nil || y_text.run == nil || !slice.equal(x_text.run.glyphs, y_text.run.glyphs)) {return false}
		x_text.run, y_text.run = nil, nil
		if x_text != y_text {return false}
	}
	return true
}

// Asks for another frame at the next vsync even if nothing else happens. For
// work the application knows is pending (a channel with queued batches).
request_frame :: proc(cx: ^Context) {
	cx.request = true
}

// Asks for a frame once the frame clock (now_ns) reaches `time_ns`, even if
// nothing else happens before then. For work the application wants to do
// later: refilter 150 ms after the last keystroke, clear a status message
// after three seconds. The window sleeps until then, so waiting costs no
// frames.
//
// The request joins the framework's own timers in Next_Frame.deadline_ns, and
// the earliest wins. Like request_frame, it lasts for one frame: a build that
// still wants the wake-up asks again each time it runs, and one that no longer
// wants it stops asking. The timer's state is therefore the application's own
// (the time it is waiting for), and there is nothing to cancel.
request_frame_at :: proc(cx: ^Context, time_ns: i64) {
	cx.wake_at = min(cx.wake_at.? or_else time_ns, time_ns)
}

// The frame's time: Frame_Input.time_ns. Monotonic, in nanoseconds, and the
// same in both build passes. Read this, never the OS clock, for anything on
// screen that depends on time. A second pass then describes the same window as
// the first, and a test that moves the harness clock moves the application
// with it.
now_ns :: proc(cx: ^Context) -> i64 {
	return cx.input.time_ns
}

// True during the second build pass of a frame, and during the extra pass of
// the settle check (see Unsettled).
//
// The contract a build procedure lives by: it may run twice in one frame. The
// first pass delivers this frame's input. If that pass consumed input, or the
// layout it produced contradicts what the build assumed (hover, a list's
// viewport height, a scroll offset past the end of its content), the build
// runs once more with no input, and only that second result is shown. Two
// rules follow:
//   1. React to input through signals and ui.action. They fire in the first
//      pass only, so every handler runs once.
//   2. Do work that is not a reaction to input (draining a channel, advancing a
//      simulation) under `if !ui.settling(cx)`, so it also runs once per frame.
// Everything else a build does is reading application state and describing
// boxes, which is safe to repeat.
settling :: proc(cx: ^Context) -> bool {
	return cx.pass > 0
}

theme :: proc(cx: ^Context) -> ^Theme {
	return cx.desc.theme
}

// Names the current semantic scope, including a dialog or menu with custom
// contents, and a scroll view: call it inside the view, before its content.
set_accessible_name :: proc(cx: ^Context, name: string) {
	current_box(cx).name = strings.clone(name, cx.curr.allocator)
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
	size:      Logical, // zero = 1280 x 800
	min_size:  Logical, // zero = 360 x 240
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
//
// The field's text here is what it shows: its text with the composition in
// place of the selection. While composing, the selection is the caret inside
// the composition.
Ime_State :: struct {
	active:          bool, // a text field has focus
	caret:           Rect, // window space: where the candidate window goes
	selection_utf16: [2]int, // selection within the field
	marked_utf16:    [2]int, // composition range within the field; empty = none
	field:           Id, // the focused field, equal across frames for the same field; 0 = none
	// The largest Key_Event, Text_Event, or Ime_Event serial this frame and the
	// frames before it routed. A platform that numbers those events knows a
	// frame older than its last one by a smaller number here. It is the last
	// such event the frame took from the queue, whether or not a field applied
	// it, so it rises also with no field focused, under a modal, and for a field
	// disabled during the build.
	handled_serial:  u64,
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

// What a file or folder dialog lets the person choose.
Dialog_Pick :: enum u8 {
	Folder, // one folder
	File, // one file
	Files, // one file or more
}

// Asks for the OS's file or folder dialog. Answered by a Dialog_Event with
// the same id in a later frame, so no frame waits for the person: the window
// keeps running frames while the dialog is open. A window has at most one
// dialog open, and a platform may allow one for all its windows, as Windows
// does. A request while one is open is not shown and is answered at once with
// Dialog_Outcome.Busy. Make one with dialog_open.
Dialog_Open :: struct {
	id:    Id, // any value but 0, chosen by the caller; the answer carries it back
	pick:  Dialog_Pick,
	title: string, // empty = the OS's own title
	start: string, // the folder the dialog opens in; empty = the OS's choice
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
	Dialog_Open,
	Minimize_Window,
	Toggle_Maximize,
	Close_Window,
	Open_Window,
}

// Opens another window after this frame. `build` receives `user` typed, the
// same as host.open_window.
open_window :: proc(cx: ^Context, desc: Window_Desc, user: ^$T, build: proc(cx: ^Context, user: ^T)) {
	append(&cx.actions_out, Open_Window{desc, rawptr(user), transmute(Build_Proc)build})
}

// The text is copied into the frame arena, so a temporary is a fine argument.
clipboard_set :: proc(cx: ^Context, s: string) {
	append(&cx.actions_out, Clipboard_Write{strings.clone(s, cx.curr.allocator)})
}

// Asks for a file or folder dialog after this frame. The title and the start
// folder are copied into the frame arena, so temporaries are fine arguments.
// Read the answer with dialog_answer in a later frame.
dialog_open :: proc(cx: ^Context, request: Dialog_Open) {
	assert(request.id != 0, "ui.dialog_open: the id 0 cannot be told from no answer")
	r := request
	r.title = strings.clone(r.title, cx.curr.allocator)
	r.start = strings.clone(r.start, cx.curr.allocator)
	append(&cx.actions_out, r)
}

// The answer to the dialog request `id`, in the one frame it arrives. Its paths
// live until the frame ends, so copy what you keep. Reading an answer counts
// as input: the frame is built again before it is shown, so what the answer
// changed is drawn at once.
dialog_answer :: proc(cx: ^Context, id: Id) -> (answer: Dialog_Event, ok: bool) {
	answer = cx.routed.dialog.? or_return
	if answer.id != id {return {}, false}
	cx.curr.consumed_input = true
	return answer, true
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
