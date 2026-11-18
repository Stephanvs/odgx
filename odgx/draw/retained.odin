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
Retained :: distinct u32 // 0 = none

Retained_Layer :: struct {
	generation: u16,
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

retained_store_init :: proc(s: ^Retained_Store, allocator := context.allocator) {
	unimplemented()
}

retained_store_destroy :: proc(s: ^Retained_Store) {
	unimplemented()
}

// Allocates `capacity` instances up front. Capacity never grows: a layer is a
// declared limit, and a graph larger than its layer is the application's call.
retained_create :: proc(s: ^Retained_Store, capacity: int) -> (Retained, Error) {
	unimplemented()
}

// Copies `src` into the layer at `first` and widens the dirty range.
// Requires first <= count (overwrite or append, never leave a gap) and
// first + len(src) <= capacity. Writing the same data twice leaves the same
// layer, so a retried merge is harmless.
retained_write :: proc(s: ^Retained_Store, layer: Retained, first: int, src: []Instance) {
	// l := retained_layer(s, layer); ensure(l != nil, "stale retained handle")
	// ensure(first <= l.count && first + len(src) <= len(l.instances))
	// copy(l.instances[first:], src)
	// l.count = max(l.count, first + len(src))
	// l.dirty_lo = min(l.dirty_lo, first) if dirty else first; l.dirty_hi = max(...)
	// l.extent = max(l.extent, largest |rect coordinate| in src)
	// l.version += 1
	unimplemented()
}

retained_truncate :: proc(s: ^Retained_Store, layer: Retained, count: int) {
	unimplemented()
}

// Frees the CPU copy and bumps the slot generation. The GPU buffer is freed by
// the next gpu.retained_sync, which sees the generation change.
retained_destroy :: proc(s: ^Retained_Store, layer: Retained) {
	unimplemented()
}

// nil for 0 or a stale handle.
retained_layer :: proc(s: ^Retained_Store, layer: Retained) -> ^Retained_Layer {
	unimplemented()
}

// Device loss: every live layer becomes dirty over [0, count).
retained_mark_all_dirty :: proc(s: ^Retained_Store) {
	unimplemented()
}
