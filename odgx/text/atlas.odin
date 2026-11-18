package text

import "core:mem"
import "core:mem/virtual"
import "trellis:draw"

// One atlas texture-array slice. The CPU copy is the source of truth: the GPU
// texture is refreshed from `dirty` by draw.Texture_Upload and rebuilt from
// `pixels` after a device loss.
Page :: struct {
	pixels:     []u8,
	skyline:    [dynamic][2]i32, // skyline packer: (x, y) of each step, left to right; fixed capacity
	last_used:  u64, // frame of the last glyph lookup that hit this page
	generation: u32, // bumps on reset; cached glyphs with an older generation are stale
	dirty:      [4]i32, // x, y, w, h written since the last flush; w == 0 means clean
}

Atlas :: struct {
	kind:      draw.Atlas_Kind,
	page_size: i32,
	pages:     [dynamic]Page, // grows to pages_max, never beyond
	pages_max: int,
	memory:    virtual.Arena, // reserved for pages_max pages, committed as pages are added
	pressure:  bool, // an allocation failed this frame: evict at the next begin_frame
}

// The most pages one atlas may hold, so the page order fits a fixed array.
MAX_PAGES :: 64

@(private)
atlas_init :: proc(a: ^Atlas, kind: draw.Atlas_Kind, page_size: i32, pages_max: int, allocator: mem.Allocator) -> Error {
	a^ = {
		kind      = kind,
		page_size = page_size,
		pages_max = pages_max,
	}
	err: mem.Allocator_Error
	a.pages, err = make([dynamic]Page, 0, pages_max, allocator)
	if err == nil {err = virtual.arena_init_static(&a.memory, uint(pages_max * atlas_page_bytes(kind, page_size)), 0)}
	return .None if err == nil else .Out_Of_Memory
}

@(private)
atlas_destroy :: proc(a: ^Atlas) {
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
// Never evicts: on failure the caller (text.glyph) decides whether the next
// frame can evict a page, and the glyph is skipped this frame.
@(private)
atlas_alloc :: proc(a: ^Atlas, size: [2]i32, frame: u64) -> (page: draw.Page_Index, origin: [2]i32, ok: bool) {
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
		if origin, ok = skyline_fit(&a.pages[index], size, a.page_size); ok {
			a.pages[index].last_used = frame
			return index, origin, true
		}
	}
	if len(a.pages) == a.pages_max || !atlas_add_page(a) {return}
	index := draw.Page_Index(len(a.pages) - 1)
	origin, ok = skyline_fit(&a.pages[index], size, a.page_size)
	if ok {a.pages[index].last_used = frame}
	return index, origin, ok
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

// Resets the least recently used page that `frame` has not touched: clears its
// skyline, bumps its generation (which invalidates its cache entries lazily),
// and marks it fully dirty. Returns false when every page was used this frame,
// which means one frame's text needs more than the whole atlas: the limit is
// too low for this window, and the frame draws what fit.
//
// Running it twice evicts two pages; running it with no pressure is never done.
@(private)
atlas_evict_oldest :: proc(a: ^Atlas, frame: u64) -> bool {
	oldest := -1
	for page, i in a.pages {
		if page.last_used >= frame {continue}
		if oldest < 0 || page.last_used < a.pages[oldest].last_used {oldest = i}
	}
	if oldest < 0 {return false}
	page := &a.pages[oldest]
	mem.zero_slice(page.pixels)
	clear(&page.skyline)
	append(&page.skyline, [2]i32{0, 0})
	page.generation += 1
	page.dirty = {0, 0, a.page_size, a.page_size}
	return true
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
	padded := [4]i32{at.x - 1, at.y - 1, bitmap.size.x + 2, bitmap.size.y + 2}
	if p.dirty.z == 0 {
		p.dirty = padded
		return
	}
	x0 := min(p.dirty.x, padded.x)
	y0 := min(p.dirty.y, padded.y)
	x1 := max(p.dirty.x + p.dirty.z, padded.x + padded.z)
	y1 := max(p.dirty.y + p.dirty.w, padded.y + padded.w)
	p.dirty = {x0, y0, x1 - x0, y1 - y0}
}

// Appends one Texture_Upload per dirty page rectangle, then marks pages clean.
flush_uploads :: proc(s: ^System, list: ^draw.List) {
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
