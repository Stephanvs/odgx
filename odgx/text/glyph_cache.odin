package text

import "core:hash/xxhash"
import "core:math"
import "core:mem"

// Entries in the glyph table, a power of two. A window shows a few thousand
// distinct keys (glyphs by sizes by four phases), so probes stay short. When
// live entries fill the table, glyph answers as it does for a full atlas.
@(private)
GLYPH_CACHE_CAPACITY :: 1 << 15

@(private)
glyph_cache_init :: proc(cache: ^Glyph_Cache, capacity: int, allocator: mem.Allocator) -> Error {
	assert(capacity > 0 && capacity & (capacity - 1) == 0, "the glyph cache capacity is a power of two")
	err: mem.Allocator_Error
	cache.keys, err = make([]Glyph_Key, capacity, allocator)
	if err == nil {cache.slots, err = make([]Atlas_Slot, capacity, allocator)}
	if err == nil {cache.gens, err = make([]u32, capacity, allocator)}
	if err == nil {cache.used, err = make([]bool, capacity, allocator)}
	return .None if err == nil else .Out_Of_Memory
}

@(private)
glyph_cache_destroy :: proc(cache: ^Glyph_Cache, allocator: mem.Allocator) {
	delete(cache.keys, allocator)
	delete(cache.slots, allocator)
	delete(cache.gens, allocator)
	delete(cache.used, allocator)
	cache^ = {}
}

// Where a probe for a key ended: the live entry for it, or the entry an
// insertion may take (the key's own stale entry, else the first stale or unused
// one on its chain). Both are -1 when there is none.
@(private = "file")
Probe :: struct {
	hit:  int,
	free: int,
}

@(private = "file")
glyph_cache_probe :: proc(s: ^System, key: Glyph_Key) -> Probe {
	cache := &s.glyphs
	mask := len(cache.keys) - 1
	packed := [2]u64{u64(key.id) << 32 | u64(key.face) << 16 | u64(key.size_q4), u64(key.subpx) | u64(key.mode) << 8}
	i := int(xxhash.XXH3_64_default(mem.slice_to_bytes(packed[:]))) & mask
	free := -1
	for _ in 0 ..< len(cache.keys) {
		if !cache.used[i] {return {-1, free if free >= 0 else i}}
		live := glyph_cache_live(s, i)
		if cache.keys[i] == key {return {i, -1} if live else {-1, i}}
		if free < 0 && !live {free = i}
		i = (i + 1) & mask
	}
	return {-1, free}
}

// An entry is live while its page has not been reset since it was written.
// Every entry lives on a page: an empty glyph is never stored, so empty glyphs
// at any number of sizes cannot fill the table.
@(private = "file")
glyph_cache_live :: proc(s: ^System, i: int) -> bool {
	slot := s.glyphs.slots[i]
	atlas := &s.color if slot.atlas == .Color else &s.mono
	return s.glyphs.gens[i] == atlas.pages[slot.page].generation
}

@(private = "file")
glyph_cache_put :: proc(cache: ^Glyph_Cache, i: int, key: Glyph_Key, slot: Atlas_Slot, generation: u32) {
	if !cache.used[i] {cache.count += 1}
	cache.used[i] = true
	cache.keys[i] = key
	cache.slots[i] = slot
	cache.gens[i] = generation
}

// Quantizes a glyph placement into a cache key and the pen x to draw at.
// Coverage: size to 1/4 px, pen x floored to a pixel plus one of four phases.
// Color: size to 1/4 px, pen x rounded to a pixel. Sdf: neither; draw_x is
// pen_x. For Coverage and Color draw_x is a whole pixel, and the bitmap goes
// at draw_x + slot.offset.x.
glyph_key_for :: proc(g: Glyph, physical_size, pen_x: f32, mode: Raster_Mode) -> (key: Glyph_Key, draw_x: f32) {
	key = {
		face = g.face,
		id   = g.id,
		mode = mode,
	}
	switch mode {
	case .Sdf:
		return key, pen_x
	case .Color:
		key.size_q4 = u16(clamp(math.round(physical_size * 4), 0, f32(max(u16))))
		return key, math.round(pen_x)
	case .Coverage:
		key.size_q4 = u16(clamp(math.round(physical_size * 4), 0, f32(max(u16))))
		whole := math.floor(pen_x)
		quarters := math.round((pen_x - whole) * 4)
		if quarters == 4 {
			whole += 1
			quarters = 0
		}
		key.subpx = u8(quarters)
		return key, whole
	}
	unreachable()
}

// The atlas slot for `key`, rasterizing and packing it on a miss.
glyph :: proc(s: ^System, key: Glyph_Key) -> (Atlas_Slot, Glyph_Status) {
	atlas := &s.color if key.mode == .Color else &s.mono
	probe := glyph_cache_probe(s, key)
	if probe.hit >= 0 {
		slot := s.glyphs.slots[probe.hit]
		atlas.pages[slot.page].last_used = s.frame
		return slot, .Ready
	}
	// Answered before the budget and never cached: an empty glyph costs no
	// rasterization, and asking again is as cheap as a lookup.
	if raster_empty(&s.raster, s.fonts, key) {return {}, .Empty}
	if s.raster_spent >= s.desc.raster_budget {return {}, .Deferred}
	if probe.free < 0 {return {}, atlas_full(atlas, s.frame)}

	s.raster_spent += 1
	bitmap := rasterize(&s.raster, s.fonts, key, s.desc.sdf_ref_px, atlas.page_size - 2)
	if bitmap.size.x <= 0 || bitmap.size.y <= 0 {return {}, .Empty}
	if bitmap.pixels == nil {return {}, .Failed}
	page, origin, ok := atlas_alloc(atlas, bitmap.size + 2, s.frame)
	if !ok {return {}, atlas_full(atlas, s.frame)}
	at := origin + 1
	atlas_write(atlas, page, at, bitmap)

	texels := f32(atlas.page_size)
	slot := Atlas_Slot {
		atlas  = atlas.kind,
		page   = page,
		uv     = {f32(at.x) / texels, f32(at.y) / texels, f32(at.x + bitmap.size.x) / texels, f32(at.y + bitmap.size.y) / texels},
		size   = {f32(bitmap.size.x), f32(bitmap.size.y)},
		offset = bitmap.offset,
	}
	if key.mode == .Sdf {
		slot.size /= f32(s.desc.sdf_ref_px)
		slot.offset /= f32(s.desc.sdf_ref_px)
	}
	glyph_cache_put(&s.glyphs, probe.free, key, slot, atlas.pages[page].generation)
	return slot, .Ready
}

// The status of a glyph that found no room. When some page went unused this
// frame, begin_frame evicts it before the next frame, and the glyph is drawn
// there. Otherwise this frame alone fills the atlas.
@(private = "file")
atlas_full :: proc(a: ^Atlas, frame: u64) -> Glyph_Status {
	for page in a.pages {
		if page.last_used < frame {
			a.pressure = true
			return .Deferred
		}
	}
	return .Failed
}
