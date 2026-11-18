package ui

import "base:runtime"

// Identity.
//
// A stateful box (interactive, focusable, scrollable, or an overlay) gets a
// 64-bit Id derived from its nearest identified ancestor plus either an explicit
// `id` argument or its call site (#caller_location). Display text never feeds
// identity: a button whose label counts clicks stays one widget.
//
// A loop runs one call site many times under one parent, so the box built per
// iteration passes `id`. Forgetting is caught: two boxes with one Id in a frame
// assert in debug builds and name both call sites. Release builds salt the
// second Id with an occurrence count, report the duplicate in the frame trace,
// and keep going; only a hover fade can jump.
//
// A helper procedure that builds widgets should take `loc := #caller_location`
// and pass it on, as core:mem does for allocations. Otherwise every call of the
// helper shares the helper's own call site.
Id :: distinct u64 // 0 = no identity (labels, icons, spacers)

Id_Source :: union {
	int, // a loop index or a stable application id: id = int(sym.id)
	string, // a name: id = "save"
	rawptr, // an address that outlives the frame: id = rawptr(&node)
}

// Pure. A call site hashes (file path data pointer, line, column): a location's
// strings are static data, so the pointer is stable for the life of the binary.
// Hot reload changes it, which resets only visual leftovers.
id_derive :: proc(parent: Id, source: Id_Source, loc: runtime.Source_Code_Location) -> Id {
	unimplemented()
}

Slot_Index :: distinct u32 // 0 = none

// Visual leftovers for one Id. Nothing here is application state: if a slot is
// evicted and recreated, the user sees at most a fade restart.
Slot :: struct {
	id:             Id,
	seen_frame:     u64,
	seen_pass:      u8,
	hot_t:          f32, // hover fade, 0..1
	active_t:       f32, // press fade, 0..1
	focus_t:        f32, // focus border fade, 0..1
	open_t:         f32, // overlay open animation, 0..1
	hover_since_ns: i64, // tooltip delay; 0 = not hovered
	blink_epoch_ns: i64, // caret blink phase origin; reset by every edit
	rect:           Rect, // latest laid-out rect, window space, logical px
	content:        [2]f32, // latest content extent, for scroll clamping
	loc:            runtime.Source_Code_Location, // who built it this frame: duplicate diagnostics
}

// Open addressing with linear probing over a power-of-two array, at most half
// full (ensure on insert). `live` lists occupied slots densely, so per-frame
// eviction walks the live entries, not the whole table. Deletion shifts
// following entries back; there are no tombstones to accumulate.
State_Table :: struct {
	slots: []Slot,
	live:  [dynamic]Slot_Index,
	mask:  u64,
}

@(private)
state_init :: proc(t: ^State_Table, max_slots: int, allocator := context.allocator) -> Error {
	unimplemented()
}

@(private)
state_destroy :: proc(t: ^State_Table) {
	unimplemented()
}

// Finds or inserts the slot for `id` and stamps it seen. `duplicate` is true
// when the same Id was already stamped in this frame and pass.
@(private)
state_touch :: proc(t: ^State_Table, id: Id, frame: u64, pass: u8, loc: runtime.Source_Code_Location) -> (slot: ^Slot, duplicate: bool) {
	// At max_slots (the table is kept at most half full): assert in debug builds
	// ("TRELLIS: state table full; raise Limits.max_slots"). In release builds
	// return nil and let the caller record Limit.Slots: the box still draws, with
	// no fades and no remembered rect.
	unimplemented()
}

@(private)
state_find :: proc(t: ^State_Table, id: Id) -> ^Slot {
	unimplemented()
}

// Removes every live slot the final pass of `frame` did not stamp: those with
// seen_frame < frame, and those stamped only in a discarded first pass
// (seen_frame == frame but seen_pass < final_pass). Runs after paint, which is
// the only time slots move: deletion shifts the entries behind it back and
// rewrites their indices in `live`, and no Box.slot pointer is read afterwards.
// Running it twice for the same frame removes nothing the second time.
@(private)
state_evict :: proc(t: ^State_Table, frame: u64, final_pass: int) {
	unimplemented()
}
