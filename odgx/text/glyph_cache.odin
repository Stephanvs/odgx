package text

import "core:hash/xxhash"
import "core:math"
import "core:mem"

// Entries in the glyph table, a power of two. A window shows a few thousand
// distinct keys (glyphs by sizes by four phases), so probes stay short.
//
// Eviction. The table holds at most three quarters of its entries, so every
// probe ends at an unused one. A new glyph that finds it at that limit first
// evicts the older half of the entries, by the frame that last used each one;
// an entry whose page was reset counts as the oldest. An entry that the current
// frame used is never evicted during that frame. A frame that uses more glyphs
// than the table holds gets Failed for the rest, as for a full atlas, and the
// next frame evicts the older half again. An evicted glyph's pixels stay on
// their page until atlas pressure resets it.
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
	if err == nil {cache.frames, err = make([]u64, capacity, allocator)}
	return .None if err == nil else .Out_Of_Memory
}

@(private)
glyph_cache_destroy :: proc(cache: ^Glyph_Cache, allocator: mem.Allocator) {
	delete(cache.keys, allocator)
	delete(cache.slots, allocator)
	delete(cache.gens, allocator)
	delete(cache.used, allocator)
	delete(cache.frames, allocator)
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
	i := glyph_cache_home(key, mask)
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

// The entry where the probe for `key` starts.
@(private = "file")
glyph_cache_home :: proc(key: Glyph_Key, mask: int) -> int {
	packed := [2]u64{u64(key.id) << 32 | u64(key.face) << 16 | u64(key.size_q4), u64(key.subpx) | u64(key.mode) << 8}
	return int(xxhash.XXH3_64_default(mem.slice_to_bytes(packed[:]))) & mask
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
glyph_cache_put :: proc(cache: ^Glyph_Cache, i: int, key: Glyph_Key, slot: Atlas_Slot, generation: u32, frame: u64) {
	if !cache.used[i] {cache.count += 1}
	cache.used[i] = true
	cache.keys[i] = key
	cache.slots[i] = slot
	cache.gens[i] = generation
	cache.frames[i] = frame
}

@(private = "file")
glyph_cache_limit :: proc(cache: ^Glyph_Cache) -> int {
	return len(cache.keys) - len(cache.keys) / 4
}

// Evicts the older half of the table by last use, but nothing the current
// frame used. Returns false when nothing could go: then the current frame
// alone has filled the table.
@(private = "file")
glyph_cache_evict :: proc(s: ^System) -> bool {
	cache := &s.glyphs
	// The earliest frame such that the entries used before it, and the stale
	// ones, make up half the table; the current frame when they never do.
	before, after := u64(0), s.frame
	for before < after {
		middle := before + (after - before) / 2
		if glyph_cache_count_older(s, middle) >= cache.count / 2 {after = middle} else {before = middle + 1}
	}
	evicted := false
	for i := 0; i < len(cache.keys); {
		if cache.used[i] && glyph_cache_older(s, i, before) {
			glyph_cache_delete(cache, i)
			evicted = true
		} else {
			i += 1
		}
	}
	return evicted
}

@(private = "file")
glyph_cache_older :: proc(s: ^System, i: int, frame: u64) -> bool {
	return s.glyphs.frames[i] < frame || !glyph_cache_live(s, i)
}

@(private = "file")
glyph_cache_count_older :: proc(s: ^System, frame: u64) -> (count: int) {
	for used, i in s.glyphs.used {
		if used && glyph_cache_older(s, i, frame) {count += 1}
	}
	return count
}

// Deletes entry i without leaving a gap that would cut a probe short: each
// later entry of the chain whose home is not between the gap and itself moves
// back into the gap (Knuth's algorithm R for linear probing). An entry that
// moves to a slot not yet visited by glyph_cache_evict is visited there.
@(private = "file")
glyph_cache_delete :: proc(cache: ^Glyph_Cache, i: int) {
	mask := len(cache.keys) - 1
	gap, j := i, i
	for _ in 0 ..< len(cache.keys) {
		j = (j + 1) & mask
		if !cache.used[j] {break}
		home := glyph_cache_home(cache.keys[j], mask)
		stays := (gap < home && home <= j) if gap < j else (gap < home || home <= j)
		if stays {continue}
		cache.keys[gap] = cache.keys[j]
		cache.slots[gap] = cache.slots[j]
		cache.gens[gap] = cache.gens[j]
		cache.frames[gap] = cache.frames[j]
		gap = j
	}
	cache.used[gap] = false
	cache.count -= 1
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
		s.glyphs.frames[probe.hit] = s.frame
		return slot, .Ready
	}
	// Answered before the budget and never cached: an empty glyph costs no
	// rasterization, and asking again is as cheap as a lookup.
	if raster_empty(&s.raster, key) {return {}, .Empty}
	if s.raster_spent >= s.desc.raster_budget {return {}, .Deferred}
	if !s.glyphs.used[probe.free] && s.glyphs.count >= glyph_cache_limit(&s.glyphs) {
		if s.glyphs.full_frame == s.frame || !glyph_cache_evict(s) {
			s.glyphs.full_frame = s.frame
			return {}, .Failed
		}
		probe = glyph_cache_probe(s, key)
	}

	s.raster_spent += 1
	bitmap, status := rasterize(&s.raster, key, s.desc.sdf_ref_px, atlas.page_size - 2)
	if status != .Ready {return {}, status}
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
	glyph_cache_put(&s.glyphs, probe.free, key, slot, atlas.pages[page].generation, s.frame)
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
