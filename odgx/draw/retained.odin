package draw

import "core:mem"

// Retained layers: instance buffers that live on the GPU across frames, for
// content too large to rebuild every frame (the graph's 50,000 nodes and
// 150,000 edges). A frame references a layer with one Cmd_Retained; panning
// changes the Xform, not the layer.
//
// Single source of truth: the store's CPU copy. The GPU copy is a cache that
// gpu.retained_sync refreshes from each layer's dirty range before drawing.
// After a device loss the host calls retained_mark_all_dirty and the next sync
// rebuilds every buffer; the application never notices.
//
// Main thread only. Background threads build []Instance and send them over;
// retained_write is a copy into the CPU array plus a dirty-range update.
//
// Precision limit. Layer coordinates are f32 world units and the vertex shader
// computes p*scale + offset in f32, so the error on screen is about
// |p| * scale * 2^-23 pixels. Keeping |p| * scale below RETAINED_COORD_LIMIT
// holds it to a quarter pixel: at 8x zoom that is 262,144 world units from the
// origin, several times the extent of a 50,000-node graph centered on it.
// Each layer tracks the largest coordinate written to it, and push_retained
// asserts the bound in debug builds, when the actual scale is known. If a
// product outgrows it, the next step is a float64 origin per layer with
// layer-relative coordinates; the Instance format does not change.

RETAINED_MAX_LAYERS :: #config(TRELLIS_RETAINED_MAX_LAYERS, 64)
RETAINED_COORD_LIMIT :: f32(1 << 21) // largest |world coordinate| * transform scale

// A handle: slot index in the low 16 bits, slot generation in the high 16.
// A handle to a destroyed layer is stale: lookups return nil and writes assert.
//
// A slot's generations run from 1 to 65,535 and never repeat. When they run
// out, the slot is retired. So a stale handle stays stale for the life of the
// store, and no two layers ever share a handle, which is what lets a frame hash
// name a layer by its handle and version. The price is a limit: a store creates
// at most RETAINED_MAX_LAYERS * 65,535 layers, and then retained_create
// reports Too_Many_Layers.
Retained :: distinct u32 // 0 = none

Retained_Layer :: struct {
	generation: u16, // 0 = retired: this slot has used every generation
	alive:      bool,
	instances:  []Instance, // capacity fixed at create
	count:      int, // instances in use: [0, count)
	dirty_lo:   int, // [dirty_lo, dirty_hi) is not yet on the GPU; lo >= hi means clean
	dirty_hi:   int,
	version:    u64, // bumps on every write; Cmd_Retained records it for the frame hash
	extent:     f32, // largest |coordinate| ever written: the precision check at draw time
}

Retained_Store :: struct {
	layers:    [RETAINED_MAX_LAYERS]Retained_Layer,
	allocator: mem.Allocator,
}

// Prepares an empty store whose layers allocate from `allocator`. Call it
// before any other procedure here.
retained_store_init :: proc(s: ^Retained_Store, allocator := context.allocator) {
	s^ = {allocator = allocator}
	for &layer in s.layers {layer.generation = 1}
}

// Frees every live layer's CPU copy and leaves the zero store.
retained_store_destroy :: proc(s: ^Retained_Store) {
	for &layer in s.layers {
		if layer.alive {delete(layer.instances, s.allocator)}
	}
	s^ = {}
}

// Allocates `capacity` instances up front. Capacity never grows: a layer is a
// declared limit, and a graph larger than its layer is the application's call.
// A new layer holds no instances, is clean, and has version 0. Returns
// Too_Many_Layers when every slot is live or retired and Out_Of_Memory when the
// allocation fails; the handle is 0 in both cases.
retained_create :: proc(s: ^Retained_Store, capacity: int) -> (Retained, Error) {
	ensure(capacity > 0, "a retained layer holds at least one instance")
	for &layer, slot in s.layers {
		if layer.alive || layer.generation == 0 {continue}
		instances, err := make([]Instance, capacity, s.allocator)
		if err != nil {return 0, .Out_Of_Memory}
		layer = {generation = layer.generation, alive = true, instances = instances}
		return Retained(u32(layer.generation) << 16 | u32(slot)), .None
	}
	return 0, .Too_Many_Layers
}

// Copies `src` into the layer at `first` and widens the dirty range.
// Requires first <= count (overwrite or append, never leave a gap) and
// first + len(src) <= capacity. Writing the same data twice leaves the same
// layer, so a retried merge is harmless. An empty `src` changes nothing.
// Each instance's xform must be 0: Cmd_Retained supplies the transform.
retained_write :: proc(s: ^Retained_Store, layer: Retained, first: int, src: []Instance) {
	l := retained_layer(s, layer)
	ensure(l != nil, "stale retained handle")
	ensure(first >= 0 && first <= l.count && first + len(src) <= len(l.instances), "retained_write past the layer's count or capacity")
	if len(src) == 0 {return}

	extent := l.extent
	for inst in src {
		assert(inst.xform == 0, "a retained instance takes its transform from Cmd_Retained: its xform must be 0")
		for coordinate in inst.rect {extent = max(extent, abs(coordinate))}
	}
	copy(l.instances[first:], src)

	last := first + len(src)
	l.count = max(l.count, last)
	if l.dirty_lo < l.dirty_hi {
		l.dirty_lo = min(l.dirty_lo, first)
		l.dirty_hi = max(l.dirty_hi, last)
	} else {
		l.dirty_lo, l.dirty_hi = first, last
	}
	l.extent = extent
	l.version += 1
}

// Shrinks the layer to its first `count` instances; growing is a programmer
// error (write to grow). The dirty range shrinks with it, and the version bumps
// when the count changes. Extent is kept: it is the largest coordinate ever written.
retained_truncate :: proc(s: ^Retained_Store, layer: Retained, count: int) {
	l := retained_layer(s, layer)
	ensure(l != nil, "stale retained handle")
	ensure(count >= 0 && count <= l.count, "retained_truncate can only shrink a layer")
	if count == l.count {return}
	l.count = count
	l.dirty_hi = min(l.dirty_hi, count)
	if l.dirty_lo >= l.dirty_hi {l.dirty_lo, l.dirty_hi = 0, 0}
	l.version += 1
}

// Frees the CPU copy and moves the slot to its next generation, or retires the
// slot after its last one. The GPU buffer is freed by the next
// gpu.retained_sync, which sees the generation change. Destroying 0 does
// nothing; destroying a stale handle is a programmer error.
retained_destroy :: proc(s: ^Retained_Store, layer: Retained) {
	if layer == 0 {return}
	l := retained_layer(s, layer)
	ensure(l != nil, "stale retained handle")
	delete(l.instances, s.allocator)
	// 65,535 + 1 wraps to 0, the retired mark.
	l^ = {generation = l.generation + 1}
}

// nil for 0 or a stale handle.
retained_layer :: proc(s: ^Retained_Store, layer: Retained) -> ^Retained_Layer {
	slot := int(u32(layer) & 0xFFFF)
	generation := u16(u32(layer) >> 16)
	if layer == 0 || slot >= RETAINED_MAX_LAYERS {return nil}
	l := &s.layers[slot]
	if !l.alive || l.generation != generation {return nil}
	return l
}

// Records that the layer's GPU copy now holds its instances [0, count): the
// dirty range becomes empty. gpu.retained_sync calls it after uploading that
// range. The version does not change, because what the layer draws did not.
retained_mark_synced :: proc(layer: ^Retained_Layer) {
	layer.dirty_lo, layer.dirty_hi = 0, 0
}

// Device loss: every live layer becomes dirty over [0, count).
retained_mark_all_dirty :: proc(s: ^Retained_Store) {
	for &layer in s.layers {
		if layer.alive && layer.count > 0 {layer.dirty_lo, layer.dirty_hi = 0, layer.count}
	}
}
