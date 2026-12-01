package ui

import "base:runtime"
import "core:hash/xxhash"
import "core:mem"

// Identity.
//
// A stateful box (interactive, focusable, scrollable, or an overlay) gets a
// 64-bit Id derived from its nearest identified ancestor plus either an explicit
// `id` argument or its call site (#caller_location). Display text never feeds
// identity: a button whose label counts clicks stays one widget.
//
// A loop runs one call site many times under one parent, so the box built per
// iteration passes `id`. Forgetting is caught: two boxes with one Id in a frame
// assert in debug builds and name both call sites. Release builds report
// nothing: they salt the second Id with an occurrence count and keep going.
// Each box keeps a slot of its own, but the salted Id goes to whichever box is
// built second, so when the build order changes, the boxes trade their fades
// and focus.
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
	// The first word names the kind of source, so an int and an address with
	// the same bits never give the same Id.
	key: [3]u64
	switch v in source {
	case nil:
		key = {0, u64(uintptr(raw_data(loc.file_path))), u64(u32(loc.line)) << 32 | u64(u32(loc.column))}
	case int:
		key = {1, u64(v), 0}
	case rawptr:
		key = {2, u64(uintptr(v)), 0}
	case string:
		key = {3, xxhash.XXH3_64_default(transmute([]u8)v) if len(v) > 0 else 0, u64(len(v))}
	}
	id := Id(xxhash.XXH3_64_with_seed(mem.slice_to_bytes(key[:]), u64(parent)))
	return id if id != 0 else 1
}

Slot_Index :: distinct u32 // 0 = none

// Visual leftovers for one Id. Nothing here is application state: if a slot is
// evicted and recreated, the user sees at most a fade restart.
Slot :: struct {
	id:             Id,
	born_frame:     u64, // the frame that created this slot: its fades start settled there
	seen_frame:     u64,
	seen_pass:      u8,
	hot_t:          f32, // hover fade, 0..1
	active_t:       f32, // press fade, 0..1
	focus_t:        f32, // focus border fade, 0..1
	open_t:         f32, // overlay open animation, 0..1
	fade_targets:   [3]f32, // where hot_t, active_t, and focus_t were going in the last frame
	hover_since_ns: i64, // tooltip delay; 0 = not hovered, -1 = pressed while hovered
	selected_tab:   Id, // the selected tab of this tab bar when it was last built; 0 = none
	revealed_size:  Logical, // this tab bar's length along its direction as its last build read it; a change scrolls the selection into view again
	blink_epoch_ns: i64, // caret blink phase origin; reset by every edit
	revealed_frame: u64, // a list or a tab bar revealed its selection in this frame, so its later passes reveal it again in the size layout gave
	rect:           Rect, // latest laid-out rect, window space
	scroll:         Scroll_Record, // what the last layout did with this box's scrolling, for a box that layout scrolls (Box.scrolls)
	loc:            runtime.Source_Code_Location, // who built it this frame: duplicate diagnostics
	live_at:        u32, // this slot's position in State_Table.live, so removal and shifting update it in O(1)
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
	capacity := 2
	for capacity < 2 * max_slots {capacity <<= 1}
	slots, slots_err := make([]Slot, capacity, allocator)
	if slots_err != nil {return .Out_Of_Memory}
	live, live_err := make([dynamic]Slot_Index, 0, max_slots, allocator)
	if live_err != nil {
		delete(slots, allocator)
		return .Out_Of_Memory
	}
	t^ = {
		slots = slots,
		live  = live,
		mask  = u64(capacity - 1),
	}
	return .None
}

@(private)
state_destroy :: proc(t: ^State_Table) {
	delete(t.slots, t.live.allocator)
	delete(t.live)
	t^ = {}
}

// Finds or inserts the slot for `id` and stamps it seen. `duplicate` is true
// when the same Id was already stamped in this frame and pass.
// At max_slots (the table is kept at most half full) returns nil, and the
// caller applies the policy on Limits to Limit.Slots: the box still draws, with
// no fades and no remembered rect. A duplicate keeps the first builder's `loc`,
// so the diagnostic can name both call sites.
@(private)
state_touch :: proc(t: ^State_Table, id: Id, frame: u64, pass: u8, loc: runtime.Source_Code_Location) -> (slot: ^Slot, duplicate: bool) {
	i := u64(id) & t.mask
	for _ in 0 ..< len(t.slots) {
		s := &t.slots[i]
		if s.id == id {
			duplicate = s.seen_frame == frame && s.seen_pass == pass
			s.seen_frame, s.seen_pass = frame, pass
			if !duplicate {s.loc = loc}
			return s, duplicate
		}
		if s.id == 0 {break}
		i = (i + 1) & t.mask
	}
	if len(t.live) == cap(t.live) {return nil, false}
	t.slots[i] = {
		id         = id,
		born_frame = frame,
		seen_frame = frame,
		seen_pass  = pass,
		loc        = loc,
		live_at    = u32(len(t.live)),
	}
	append(&t.live, Slot_Index(i + 1))
	return &t.slots[i], false
}

@(private)
state_find :: proc(t: ^State_Table, id: Id) -> ^Slot {
	if id == 0 {return nil}
	i := u64(id) & t.mask
	for _ in 0 ..< len(t.slots) {
		s := &t.slots[i]
		if s.id == id {return s}
		if s.id == 0 {return nil}
		i = (i + 1) & t.mask
	}
	return nil
}

// Removes every live slot the final pass of `frame` did not stamp: those with
// seen_frame < frame, and those stamped only in a discarded first pass
// (seen_frame == frame but seen_pass < final_pass). Runs after paint, which is
// the only time slots move: deletion shifts the entries behind it back and
// rewrites their indices in `live`, and no Box.slot pointer is read afterwards.
// Running it twice for the same frame removes nothing the second time.
@(private)
state_evict :: proc(t: ^State_Table, frame: u64, final_pass: int) {
	for k := 0; k < len(t.live); {
		i := u64(t.live[k] - 1)
		s := &t.slots[i]
		if s.seen_frame == frame && int(s.seen_pass) >= final_pass {
			k += 1
			continue
		}
		// Removal moves the last live entry into position k, so k is read again.
		state_remove(t, i)
	}
}

@(private = "file")
state_remove :: proc(t: ^State_Table, i: u64) {
	at := t.slots[i].live_at
	last := t.live[len(t.live) - 1]
	t.live[at] = last
	t.slots[u64(last) - 1].live_at = at
	pop(&t.live)

	// Backward shift: an entry after the hole moves into it when its home is
	// not between the hole and the entry, so every probe chain stays unbroken.
	hole := i
	j := (i + 1) & t.mask
	for _ in 0 ..< len(t.slots) {
		if t.slots[j].id == 0 {break}
		home := u64(t.slots[j].id) & t.mask
		if (j - home) & t.mask >= (j - hole) & t.mask {
			t.slots[hole] = t.slots[j]
			t.live[t.slots[hole].live_at] = Slot_Index(hole + 1)
			hole = j
		}
		j = (j + 1) & t.mask
	}
	t.slots[hole] = {}
}
