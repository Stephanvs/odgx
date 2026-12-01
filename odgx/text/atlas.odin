package text

import "core:mem"
import "core:mem/virtual"
import "odgx:draw"

// One atlas texture-array slice. The CPU copy is the source of truth: the GPU
// texture is refreshed from `dirty` by draw.Texture_Upload and rebuilt from
// `pixels` after a device loss.
Page :: struct {
	pixels:     []u8,
	skyline:    [dynamic][2]i32, // skyline packer: (x, y) of each step, left to right; fixed capacity
	last_used:  u64, // frame of the last glyph lookup that hit this page
	generation: u32, // counts the page's resets
	dirty:      [4]i32, // x, y, w, h written since the last flush; w == 0 means clean
}

// An atlas owns what it holds twice over: the pixels on the pages, and the
// tables that find them, one for glyphs and one for pictures. They make room
// together, a page at a time: a page reset removes the page's entries from
// both tables, so a lookup never checks whether its pixels are still there.
Atlas :: struct {
	kind:      draw.Atlas_Kind,
	page_size: i32,
	pages:     [dynamic]Page, // grows to pages_max, never beyond
	pages_max: int,
	memory:    virtual.Arena, // reserved for pages_max pages, committed as pages are added
	glyphs:    Glyph_Cache, // every glyph on the pages
	pictures:  Picture_Table, // every picture, and which of its levels and rounded bakes are on the pages; empty in the Mono atlas
	shortfall: Shortfall, // the worst way this frame has left one of its glyphs or pictures out
	refilling: bool, // no frame has drawn all of its glyphs and pictures since it was last empty
}

// The worst way the current frame has left one of an atlas's glyphs out. The
// next begin_frame acts on it.
Shortfall :: enum u8 {
	None,
	Budget, // the raster budget ran out: the next frame goes on rasterizing
	Room, // no space on a page or in the table: the next frame evicts
	Full, // no room while every page is in use and the atlas is refilling: Failed, and the next frame still evicts
}

// The most pages one atlas may hold, so the page order fits a fixed array.
MAX_PAGES :: 64

@(private)
atlas_init :: proc(a: ^Atlas, kind: draw.Atlas_Kind, page_size: i32, pages_max: int, allocator: mem.Allocator) -> Error {
	a^ = {
		kind      = kind,
		page_size = page_size,
		pages_max = pages_max,
		refilling = true,
	}
	err: mem.Allocator_Error
	a.pages, err = make([dynamic]Page, 0, pages_max, allocator)
	if err == nil {err = virtual.arena_init_static(&a.memory, uint(pages_max * atlas_page_bytes(kind, page_size)), 0)}
	if err != nil {return .Out_Of_Memory}
	return glyph_cache_init(&a.glyphs, GLYPH_CACHE_CAPACITY, allocator)
}

@(private)
atlas_destroy :: proc(a: ^Atlas, allocator: mem.Allocator) {
	glyph_cache_destroy(&a.glyphs, allocator)
	picture_table_destroy(&a.pictures, allocator)
	if a.memory.curr_block != nil {virtual.arena_destroy(&a.memory)}
	delete(a.pages)
	a^ = {}
}

@(private)
atlas_texel_bytes :: proc(kind: draw.Atlas_Kind) -> int {
	switch kind {
	case .Mono:
		return 1
	case .Color:
		return 4
	}
	unreachable()
}

// The bytes of the largest bitmap a page of this size takes: one texel of
// padding on each side leaves page_size - 2 for the glyph.
@(private)
atlas_bitmap_bytes :: proc(kind: draw.Atlas_Kind, page_size: i32) -> int {
	side := int(page_size) - 2
	return side * side * atlas_texel_bytes(kind)
}

// The bytes one page takes from its atlas's reservation: its texels, then its
// skyline at the alignment a skyline step needs.
@(private = "file")
atlas_page_bytes :: proc(kind: draw.Atlas_Kind, page_size: i32) -> int {
	texels := int(page_size) * int(page_size) * atlas_texel_bytes(kind)
	return mem.align_forward_int(texels, align_of([2]i32)) + int(page_size) * size_of([2]i32)
}

// Packs a `size` rectangle (glyph plus one texel of padding on each side).
// Tries pages most recently used first, then adds a page while under the limit.
// Never evicts: on failure the caller records the shortfall (atlas_short), and
// the next begin_frame evicts.
//
// A glyph made `ahead` of the frames that draw it leaves every page's last use
// as it was, so it never keeps a page from being evicted. It is packed only
// where, after it, the atlas still has an untouched page, one that holds no
// glyph or is not added yet, because a drawn glyph always fits on such a page.
@(private)
atlas_alloc :: proc(a: ^Atlas, size: [2]i32, frame: u64, ahead := false) -> (page: draw.Page_Index, origin: [2]i32, ok: bool) {
	keep_untouched := false
	if ahead {
		untouched := a.pages_max - len(a.pages)
		for &p in a.pages {
			if atlas_page_untouched(&p) {untouched += 1}
		}
		if untouched == 0 {return}
		keep_untouched = untouched == 1
	}
	order: [MAX_PAGES]draw.Page_Index
	for i in 0 ..< len(a.pages) {
		j := i
		for j > 0 && a.pages[order[j - 1]].last_used < a.pages[i].last_used {
			order[j] = order[j - 1]
			j -= 1
		}
		order[j] = draw.Page_Index(i)
	}
	for index in order[:len(a.pages)] {
		if keep_untouched && atlas_page_untouched(&a.pages[index]) {continue}
		if origin, ok = skyline_fit(&a.pages[index], size, a.page_size); ok {
			if !ahead {a.pages[index].last_used = frame}
			return index, origin, true
		}
	}
	if keep_untouched || len(a.pages) == a.pages_max || !atlas_add_page(a) {return}
	index := draw.Page_Index(len(a.pages) - 1)
	origin, ok = skyline_fit(&a.pages[index], size, a.page_size)
	if ok && !ahead {a.pages[index].last_used = frame}
	return index, origin, ok
}

// True when the page holds no glyph: its skyline is the empty page's.
@(private = "file")
atlas_page_untouched :: proc(p: ^Page) -> bool {
	return len(p.skyline) == 1 && p.skyline[0] == {0, 0}
}

// Takes the next page's memory from the reservation in one piece, so a page is
// either added whole or not at all. Fresh memory is zero, which every padding
// texel needs.
@(private = "file")
atlas_add_page :: proc(a: ^Atlas) -> bool {
	block, err := virtual.arena_alloc(&a.memory, uint(atlas_page_bytes(a.kind, a.page_size)), align_of([2]i32))
	if err != nil {return false}
	texels := int(a.page_size) * int(a.page_size) * atlas_texel_bytes(a.kind)
	// One step per texel column is the most a skyline can hold, so it never grows.
	steps := mem.slice_data_cast([][2]i32, block[mem.align_forward_int(texels, align_of([2]i32)):])
	skyline := mem.buffer_from_slice(steps[:a.page_size])
	append(&skyline, [2]i32{0, 0})
	append(&a.pages, Page{pixels = block[:texels], skyline = skyline})
	return true
}

// Bottom-left skyline packing: the lowest position where the rectangle fits,
// leftmost among equals. Raises the skyline under the rectangle on success.
@(private = "file")
skyline_fit :: proc(p: ^Page, size: [2]i32, page_size: i32) -> (origin: [2]i32, ok: bool) {
	sky := &p.skyline
	best := -1
	best_y := page_size
	for step, i in sky {
		if step.x + size.x > page_size {break}
		y := step.y
		for j := i + 1; j < len(sky) && sky[j].x < step.x + size.x; j += 1 {y = max(y, sky[j].y)}
		if y + size.y <= page_size && y < best_y {
			best, best_y = i, y
		}
	}
	if best < 0 {return}

	x := sky[best].x
	right := x + size.x
	last := best
	for last + 1 < len(sky) && sky[last + 1].x < right {last += 1}
	tail_y := sky[last].y
	tail_end := sky[last + 1].x if last + 1 < len(sky) else page_size
	remove_range(sky, best, last + 1)
	inject_at(sky, best, [2]i32{x, best_y + size.y})
	if right < tail_end {inject_at(sky, best + 1, [2]i32{right, tail_y})}
	return {x, best_y}, true
}

// Records that the current frame left a glyph of `a` out, and answers for it.
// A glyph that found no room is Deferred, and the next begin_frame evicts. It
// is Failed when every page is in use by this frame and no frame has drawn all
// of the atlas's glyphs since it was last empty: then the frame's text alone
// most likely fills it, and asking for another frame would repeat this one.
// From then on the frame's other glyphs that the atlas leaves out are Failed
// too, so that none of them asks for another frame.
@(private)
atlas_short :: proc(a: ^Atlas, cause: Shortfall, frame: u64) -> Glyph_Status {
	cause := cause
	if cause == .Room && a.refilling && atlas_all_used(a, frame) {cause = .Full}
	if cause > a.shortfall {a.shortfall = cause}
	return .Failed if a.shortfall == .Full else .Deferred
}

@(private = "file")
atlas_all_used :: proc(a: ^Atlas, frame: u64) -> bool {
	for page in a.pages {
		if page.last_used < frame {return false}
	}
	return true
}

// Acts on how `frame`, the frame that just ended, left the atlas's glyphs out.
// After no room, it evicts. After a frame that used the atlas and left nothing
// out, the atlas is no longer refilling. Returns whether pages were reset.
@(private)
atlas_settle :: proc(a: ^Atlas, frame: u64) -> (reset: bool) {
	switch a.shortfall {
	case .None:
		for page in a.pages {
			if page.last_used == frame {a.refilling = false}
		}
	case .Budget:
	case .Room, .Full:
		atlas_evict(a, frame)
		reset = true
	}
	a.shortfall = .None
	return reset
}

// Makes room after a frame that left a glyph out for lack of it. Resets the
// least recently used page that `frame` did not use. When it used every page,
// its glyphs share each page with older ones, and only emptying the atlas is
// sure to make room: the next frames pack their glyphs afresh in the order
// they ask for them. A page's glyphs and picture levels leave their tables
// with its pixels.
@(private = "file")
atlas_evict :: proc(a: ^Atlas, frame: u64) {
	oldest := -1
	for page, i in a.pages {
		if page.last_used >= frame {continue}
		if oldest < 0 || page.last_used < a.pages[oldest].last_used {oldest = i}
	}
	if oldest >= 0 {
		atlas_reset_page(a, oldest)
		glyph_cache_remove_page(&a.glyphs, draw.Page_Index(oldest))
		picture_table_remove_page(&a.pictures, draw.Page_Index(oldest))
		return
	}
	for i in 0 ..< len(a.pages) {
		atlas_reset_page(a, i)
		picture_table_remove_page(&a.pictures, draw.Page_Index(i))
	}
	glyph_cache_clear(&a.glyphs)
	a.refilling = true
}

@(private = "file")
atlas_reset_page :: proc(a: ^Atlas, index: int) {
	page := &a.pages[index]
	mem.zero_slice(page.pixels)
	clear(&page.skyline)
	append(&page.skyline, [2]i32{0, 0})
	page.generation += 1
	page.dirty = {0, 0, a.page_size, a.page_size}
}

// Copies a bitmap into a page at `at` and widens the page's dirty rectangle to
// cover it and its padding.
@(private)
atlas_write :: proc(a: ^Atlas, page: draw.Page_Index, at: [2]i32, bitmap: Raster_Bitmap) {
	p := &a.pages[page]
	texel := atlas_texel_bytes(a.kind)
	row := int(bitmap.size.x) * texel
	for y in 0 ..< int(bitmap.size.y) {
		dst := ((int(at.y) + y) * int(a.page_size) + int(at.x)) * texel
		copy(p.pixels[dst:][:row], bitmap.pixels[y * row:][:row])
	}
	atlas_dirty(p, {at.x - 1, at.y - 1, bitmap.size.x + 2, bitmap.size.y + 2})
}

// Widens the page's dirty rectangle to cover `written` (x, y, w, h).
@(private)
atlas_dirty :: proc(p: ^Page, written: [4]i32) {
	if p.dirty.z == 0 {
		p.dirty = written
		return
	}
	x0 := min(p.dirty.x, written.x)
	y0 := min(p.dirty.y, written.y)
	x1 := max(p.dirty.x + p.dirty.z, written.x + written.z)
	y1 := max(p.dirty.y + p.dirty.w, written.y + written.w)
	p.dirty = {x0, y0, x1 - x0, y1 - y0}
}

// Appends one Texture_Upload per dirty page rectangle, then marks pages clean.
// Writes the system's generation into list.atlas_generation, which the frame
// hash covers: it grows with every page reset, so a frame drawn after one
// never hashes equal to a frame drawn before it.
flush_uploads :: proc(s: ^System, list: ^draw.List) {
	list.atlas_generation = s.generation
	for atlas in ([2]^Atlas{&s.mono, &s.color}) {
		texel := atlas_texel_bytes(atlas.kind)
		stride := int(atlas.page_size) * texel
		for &page, i in atlas.pages {
			r := page.dirty
			if r.z == 0 {continue}
			first := int(r.y) * stride + int(r.x) * texel
			last := int(r.y + r.w - 1) * stride + int(r.x + r.z) * texel
			upload := draw.Texture_Upload {
				atlas  = atlas.kind,
				rect   = r,
				pixels = page.pixels[first:last],
				stride = stride,
			}
			upload.page = auto_cast i
			append(&list.uploads, upload)
			page.dirty = {}
		}
	}
}

// Device loss: every page becomes fully dirty and re-uploads from its CPU copy.
atlas_mark_all_dirty :: proc(s: ^System) {
	for atlas in ([2]^Atlas{&s.mono, &s.color}) {
		for &page in atlas.pages {page.dirty = {0, 0, atlas.page_size, atlas.page_size}}
	}
}
