package ui

import "base:intrinsics"
import "base:runtime"

// Drag and drop between boxes.
//
// What is dragged belongs to the application. The core carries a name for it:
// a kind, which is a value of an enum the application defines (Drag.Tab), and
// a key, a u64 the application chooses (a document's id, a row's id). Both are
// copied when the button goes down on the source. So the core never holds a
// pointer to what is dragged, and a drag goes on while its source box is not
// built (a row that scrolled out of its list).
//
// How a drag runs:
//   declare  drag_source and drop_target record what the current box offers
//            and which kinds it takes in the frame's Routing_Snapshot, where
//            the next frame's routing reads them.
//   press    The left button goes down on a source, and routing copies the
//            offer (Interaction.drag). What the source offers later in the
//            hold changes nothing.
//   start    The move that takes the pointer past the drag threshold starts
//            the drag. A held box that is no source drags as it always did (a
//            slider, a thumb).
//   over     While the drag lasts, routing finds the box it is over
//            (Routed.drop_over): the first hit box under the pointer, topmost
//            first, that senses Drop and takes the kind. Capture still cuts
//            the hover stack to the source, so no other box shows a hover
//            look, and this walk ignores capture. It ends at a box that
//            Blocks (a menu, a modal's scrim) and at a disabled control, and
//            it passes over a target that does not take the kind. The answer
//            is state, as the hover stack is: it is found again after every
//            build pass against that pass's snapshot, and a change earns
//            another pass.
//   release  The previous frame's snapshot gives the target under the point
//            of release. That box's own drop_target call, in the frame of the
//            release, checks the kinds it takes now, and only then reports
//            the drop. A target that leaves the kind out by then, or is not
//            built, ends the drag as cancelled: the release is never handed
//            to a box behind it.
//   cancel   Escape cancels the drag before any key binding sees the key, and
//            lets go of the button's capture, so the release that follows
//            neither clicks the source nor drops anything. Its repeats reach
//            no binding either. A window that loses focus or the pointer
//            (Pointer_Kind.Cancel) cancels too, because the release may never
//            arrive, and so do a new left press and a source that is disabled
//            while it is held.
//   end      drag_ended reports every end, a drop and a cancel alike, in the
//            first pass of the frame after the one it happened in.
//
// Files that the OS drops on the window (Drop_Event) are a drag of
// Drag_Std.Files that begins and is released in one frame, at the point where
// the files landed. It goes through the same walk and the same drop_target
// call. Files that land while a drag between boxes is in progress are
// ignored: a window has one drag at a time.

// The kinds of drag the framework itself produces.
Drag_Std :: enum u8 {
	Files, // files the OS dropped on the window. Dragged.paths holds them
}

// A drag kind as plain data: an enum type and one of its values, as an Action
// is an enum type and a value. The type is part of the identity, so two enums
// that share numbers never meet.
Drag_Kind :: struct {
	type:  typeid,
	value: u32,
}

// What a drag carries through the core: its kind, and the key the application
// chose for the thing that is dragged.
Drag_Item :: struct {
	kind: Drag_Kind,
	key:  u64,
}

// Values of one enum type, by number. An enum whose values are drag kinds has
// them between 0 and 63, which drag_source, drop_target, dragging, and
// drag_ended check when they are compiled.
Drag_Kinds :: distinct bit_set[0 ..< 64; u64]

// The kinds of one enum type that a drop target takes.
Drop_Accept :: struct {
	type:  typeid, // nil = not used
	kinds: Drag_Kinds,
}

// How many enum types the kinds one box takes can come from: an enum of the
// application's, and Drag_Std for files.
MAX_DROP_ENUMS :: 2

// What one box declared about drags in one build pass: what a drag that
// starts on it carries, and the kinds it takes. A box that declares anything
// has one of these in the pass's Routing_Snapshot, so a snapshot holds at most
// as many as the frame has boxes.
Drag_Box :: struct {
	box:     Box_Index,
	origin:  Logical, // the box's top left corner in the window, not clipped: a press on a source is measured from it. Written by `collect`
	offer:   Maybe(Drag_Item), // what the box offers as a drag source; nil = it is none
	accepts: [MAX_DROP_ENUMS]Drop_Accept, // the kinds the box takes as a drop target
}

// A left press on a drag source. From the move that takes the pointer past
// the drag threshold on, it is the drag in progress.
Drag_Press :: struct {
	source: Id, // the box the button went down on. It need not be built any more
	item:   Drag_Item, // what the source offered when the button went down
	grab:   Logical, // from the source's top left corner to the point of the press
}

// A drag that was let go in this batch of events: the button was released, or
// the OS dropped files.
Drag_Release :: struct {
	item:   Drag_Item,
	target: Id, // the drop target under the point of release in the previous frame's snapshot; 0 = none. It takes the drop only if its drop_target call in this frame takes the kind
	paths:  []string, // the files of an OS drop, which the host's event arena keeps until the frame ends. Empty for a drag between boxes
}

// How a drag ended.
Drag_End :: struct {
	item:   Drag_Item,
	target: Id, // the drop target that took the drop; 0 = none did, and the drag was cancelled
}

// A drag as an application reads it, with its kind as a value of the enum the
// reader named.
Dragged :: struct($E: typeid) {
	kind:  E,
	key:   u64, // what the source passed to drag_source; 0 for files
	paths: []string, // the files of an OS drop, only where a target reads `dropped`. They live until the frame ends, so copy what you keep. Empty for every other drag
}

// What one drop target learns in a frame. Both are nil for a drag the target
// does not take, and for every other box.
Drop :: struct($E: typeid) {
	// A drag that this target takes is over it now: the state to highlight.
	// It follows the pointer and the layout as hover does, so the frame that
	// is shown marks the target the drag is over in that frame.
	over:    Maybe(Dragged(E)),
	// A drag that this target takes was released over it. Reported once, in
	// the first pass of the frame of the release, as a click is. It counts as
	// input, so the frame is built again and shows what the drop changed.
	dropped: Maybe(Dragged(E)),
}

// What a debug build stops with at a drop_target call that names a third enum
// type on one box.
@(private = "file")
DROP_TARGET_ENUMS :: "ui.drop_target: a box takes drag kinds of at most two enum types"

// Makes the current box a drag source for the thing the application names by
// `kind` and `key`. The box senses Drag: a left press on it that moves past
// the drag threshold starts a drag, and is then no click.
//
// Returns true while a drag that began on this box is in progress, in every
// build pass.
//
// The kind and the key are copied when the button goes down, from what the
// box declared in the frame before. What a later call passes during the hold
// changes nothing of the drag in progress. A box is the source of one thing:
// a second call on the same box replaces the first.
//
// The drag belongs to the window, not to this box. It goes on while the box
// is not built, and ends by a release, by Escape, or when the window loses
// focus. A control that is disabled while it is pressed lets go of its press,
// and so cancels the drag that began on it. Read how a drag ended with
// drag_ended.
drag_source :: proc(cx: ^Context, kind: $E, key: u64) -> bool where intrinsics.type_is_enum(E), int(min(E)) >= 0, int(max(E)) < 64 {
	return declare_drag_source(cx, Drag_Item{kind = {typeid_of(E), u32(kind)}, key = key})
}

// Makes the current box a drop target for the kinds in `accepts`, values of
// the enum E, and reports what reached it. The box senses Drop.
//
// A box takes kinds of at most two enum types, one call for each: a tab that
// takes tabs and files calls this once with its own enum and once with
// Drag_Std. A second call with the same enum replaces the first. A third enum
// type on one box is a programmer error: a debug build stops at the call, and
// a release build takes nothing for it.
//
// Which box a drag is over is decided before the build, from what the boxes
// declared in the frame before, so build order never decides who gets a drop.
// The topmost target under the pointer that takes the kind wins. One that
// does not take it lets the drag through to the target behind it.
//
// To refuse one particular item, leave its kind out of `accepts` while that
// item is dragged, deciding from `dragging`:
//
//     takes := bit_set[Drag]{.Row}
//     if d, ok := ui.dragging(cx, Drag); ok && !can_take(list, d.key) {takes = {}}
//     drop := ui.drop_target(cx, Drag, takes)
//
// `over` follows that in the same frame, and the drag is then over the next
// target behind this one. A drop reaches this box only if this call, in the
// frame of the release, still takes the kind. A target that refuses only in
// that frame cancels the drag: the box behind it does not get the drop.
//
// A drag that starts and is released between two frames is offered to the
// targets as they declared themselves before it started, when `dragging`
// still said nothing. Where taking an item would be wrong, check it again in
// the `dropped` branch.
drop_target :: proc(cx: ^Context, $E: typeid, accepts: bit_set[E], loc := #caller_location) -> (drop: Drop(E)) where intrinsics.type_is_enum(E), int(min(E)) >= 0, int(max(E)) < 64 {
	kinds: Drag_Kinds
	for kind in accepts {kinds += {int(kind)}}
	over, released := declare_drop_target(cx, typeid_of(E), kinds, loc)
	if item, is_over := over.?; is_over {drop.over = Dragged(E){kind = E(item.kind.value), key = item.key}}
	if release, taken := released.?; taken {drop.dropped = Dragged(E){kind = E(release.item.kind.value), key = release.item.key, paths = release.paths}}
	return
}

// The drag in progress, when there is one and its kind is a value of E. The
// same in every pass of a frame. Any code may ask, whichever box the drag
// began on and whether or not that box is built.
//
// It is true from the frame in which the pointer passes the drag threshold
// to the last frame before the one that ends the drag. The frame of the
// release reports `dropped` to the target and no drag in progress. Files from
// the OS are never in progress: they arrive already dropped.
dragging :: proc(cx: ^Context, $E: typeid) -> (item: Dragged(E), ok: bool) where intrinsics.type_is_enum(E), int(min(E)) >= 0, int(max(E)) < 64 {
	press := drag_in_progress(&cx.ix) or_return
	if press.item.kind.type != typeid_of(E) {return}
	return {kind = E(press.item.kind.value), key = press.item.key}, true
}

// The drag of a kind of E that ended in the frame before this one, and the
// drop target that took it. A `target` of 0 means that none did: the drag was
// cancelled.
//
// Every end is reported here, once: a drop that a target took, a release over
// no target, a release over a target that no longer took the kind or was not
// built, Escape, a new left press, a source disabled while it was held, and
// a window that lost focus or the pointer. The same goes for files from the
// OS, with their paths left out, since those lived only in the frame of the
// drop.
//
// It is reported in the first pass of one frame, the frame after the one in
// which the drag ended, and the core asks for that frame. So the target has
// had its turn by then: `target` names a box only when that box reported
// `dropped`. Reading an end counts as input, so the frame is built again and
// shows what the application changed. Any code may read it, so a source that
// is not built loses nothing.
drag_ended :: proc(cx: ^Context, $E: typeid) -> (item: Dragged(E), target: Id, ended: bool) where intrinsics.type_is_enum(E), int(min(E)) >= 0, int(max(E)) < 64 {
	end := cx.routed.drag_ended.? or_return
	if end.item.kind.type != typeid_of(E) {return}
	cx.curr.consumed_input = true
	return {kind = E(end.item.kind.value), key = end.item.key}, end.target, true
}

// Opens the preview of the drag in progress: a box that follows the pointer.
// Its top left corner is at the pointer less the offset at which the source
// was grabbed, so a preview the size of its source covers the source when
// the drag starts and moves with the pointer from there. It is pinned on the
// root of the top layer (Float_Pin), above every overlay, and is neither
// flipped nor moved back inside the window: it leaves the window with the
// pointer and is cut off at the window's edge. A margin in the style moves
// the preview off that corner, as it does for every pinned box: a top margin
// hangs it lower, where it does not cover what the pointer is on.
//
// Nothing in the top layer takes input. No box of the preview is hovered,
// pressed, or focused, none is a drag source or a drop target, and the
// preview never covers a drop target: the drag is over what lies under it.
//
// The preview shows at once, in the frame the drag starts, where an overlay
// fades in. An opacity in the style makes it translucent from that frame on
// and does not make it fade in. A drag that rests asks for no frame.
//
// Returns false, building nothing, while no drag between boxes is in
// progress. Files from the OS have no preview. Read `dragging` to choose what
// to build inside.
@(deferred_in_out = _drag_preview_end)
drag_preview :: proc(cx: ^Context, style := Style{}, loc := #caller_location) -> bool {
	press, in_progress := drag_in_progress(&cx.ix)
	if !in_progress {return false}
	id := id_derive(current_box(cx).id, nil, loc)
	if !open_layer(cx, TOOLTIP_LAYER, {}, loc) {return false}
	b := open_box_with_id(cx, style, .Group, {.Drag_Preview}, id, loc)
	if b == nil {
		close_box(cx)
		return false
	}
	at := cx.ix.pointer - press.grab
	b.style.float = Float_Pin{left = at.x, top = at.y}
	return true
}

@(private)
_drag_preview_end :: proc(cx: ^Context, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	close_box(cx) // the preview
	close_box(cx) // the layer root
}

// The body of drag_source. A box of the top layer declares nothing: that
// layer takes no input.
@(private)
declare_drag_source :: proc(cx: ^Context, item: Drag_Item) -> bool {
	if current_box(cx).layer == TOOLTIP_LAYER {return false}
	interact(cx, {.Drag})
	if declared := drag_box(cx); declared != nil {declared.offer = item}
	press, in_progress := drag_in_progress(&cx.ix)
	return in_progress && press.source == current_box(cx).id
}

// The body of drop_target: records that the current box takes `kinds` of the
// enum `type`, and returns what reached the box of those kinds. A box of the
// top layer declares nothing: that layer takes no input.
//
// A drop is reported to the first call that takes it, and that call records
// the delivery: the end that the next frame reports names this box.
@(private)
declare_drop_target :: proc(cx: ^Context, type: typeid, kinds: Drag_Kinds, loc: runtime.Source_Code_Location) -> (over: Maybe(Drag_Item), released: Maybe(Drag_Release)) {
	if current_box(cx).layer == TOOLTIP_LAYER {return}
	interact(cx, {.Drop})
	declared := drag_box(cx)
	if declared == nil {return}
	at := -1
	for accept, i in declared.accepts {
		if accept.type == type {
			at = i
			break
		}
		if at < 0 && accept.type == nil {at = i}
	}
	if at < 0 {
		when ODIN_DEBUG {
			panic(DROP_TARGET_ENUMS, loc)
		}
		return
	}
	declared.accepts[at] = {type, kinds}

	id := current_box(cx).id
	if press, in_progress := drag_in_progress(&cx.ix); in_progress && cx.routed.drop_over == id && takes(press.item, type, kinds) {
		over = press.item
	}
	if release, let_go := cx.routed.drag_release.?; let_go && release.target == id && takes(release.item, type, kinds) {
		released = release
		cx.routed.drag_release = nil
		if end, pending := &cx.ix.drag_end.?; pending {end.target = id}
		cx.curr.consumed_input = true
	}
	return
}

// Whether a target that takes `kinds` of the enum `type` takes `item`.
@(private = "file")
takes :: proc(item: Drag_Item, type: typeid, kinds: Drag_Kinds) -> bool {
	return item.kind.type == type && int(item.kind.value) in kinds
}

// What the current box declared about drags in this pass, added to the
// snapshot at the box's first declaration. nil when the frame arena is full:
// the box then declares nothing.
//
// The records are in the order the boxes first declared. A box that declares
// while this one is open was opened after it, so it has a higher index, and
// a box with a lower index declared before this one was opened. So the
// search goes back from the end and stops at the first lower index.
@(private = "file")
drag_box :: proc(cx: ^Context) -> ^Drag_Box {
	declared := &cx.curr.routing.drag_boxes
	box := cx.stack[len(cx.stack) - 1]
	#reverse for &d in declared {
		if d.box == box {return &d}
		if d.box < box {break}
	}
	if _, err := append(declared, Drag_Box{box = box}); err != nil {return nil}
	return &declared[len(declared) - 1]
}
