package text

import "trellis:draw"

// One atlas texture-array slice. The CPU copy is the source of truth: the GPU
// texture is refreshed from `dirty` by draw.Texture_Upload and rebuilt from
// `pixels` after a device loss.
Page :: struct {
	pixels:     []u8,
	skyline:    [dynamic][2]i32, // skyline packer: (x, y) of each step, left to right
	last_used:  u64, // frame of the last glyph lookup that hit this page
	generation: u32, // bumps on reset; cached glyphs with an older generation are stale
	dirty:      [4]i32, // x, y, w, h written since the last flush; w == 0 means clean
}

Atlas :: struct {
	kind:      draw.Atlas_Kind,
	page_size: i32,
	pages:     [dynamic]Page, // grows to pages_max, never beyond
	pages_max: int,
	pressure:  bool, // an allocation failed this frame: evict at the next begin_frame
}

// Packs a `size` rectangle (glyph plus one texel of padding on each side).
// Tries pages most recently used first, then adds a page while under the limit.
// Never evicts: on failure the caller (text.glyph) decides whether the next
// frame can evict a page, and the glyph is skipped this frame.
@(private)
atlas_alloc :: proc(a: ^Atlas, size: [2]i32, frame: u64) -> (page: u16, origin: [2]i32, ok: bool) {
	// for p in pages ordered by last_used descending:
	//     if skyline_fit(&p.skyline, size, a.page_size) -> origin, ok: return
	// if len(a.pages) < a.pages_max: append a fresh page; fit there
	// return 0, {}, false
	unimplemented()
}

// Resets the least recently used page that `frame` has not touched: clears its
// skyline, bumps its generation (which invalidates its cache entries lazily),
// and marks it fully dirty. Returns false when every page was used this frame,
// which means one frame's text needs more than the whole atlas: the limit is
// too low for this window, and the frame draws what fit.
//
// Running it twice evicts two pages; running it with no pressure is never done.
@(private)
atlas_evict_oldest :: proc(a: ^Atlas, frame: u64) -> bool {
	unimplemented()
}
