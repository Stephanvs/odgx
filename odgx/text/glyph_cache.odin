package text

import "core:hash/xxhash"
import "core:math"
import "core:mem"
import "core:slice"
import "core:unicode/utf8"
import "odgx:draw"

// Entries in each atlas's glyph table, a power of two. A window shows a few
// thousand distinct keys (glyphs by sizes by four phases), so probes stay short.
// The table holds at most three quarters of its entries, so every probe ends at
// an unused one. A glyph that would pass that limit finds no room, exactly as
// one that finds no space on a page.
@(private)
GLYPH_CACHE_CAPACITY :: 1 << 15

@(private)
glyph_cache_init :: proc(cache: ^Glyph_Cache, capacity: int, allocator: mem.Allocator) -> Error {
	assert(capacity > 0 && capacity & (capacity - 1) == 0, "the glyph cache capacity is a power of two")
	err: mem.Allocator_Error
	cache.keys, err = make([]Glyph_Key, capacity, allocator)
	if err == nil {cache.slots, err = make([]Atlas_Slot, capacity, allocator)}
	if err == nil {cache.used, err = make([]bool, capacity, allocator)}
	return .None if err == nil else .Out_Of_Memory
}

@(private)
glyph_cache_destroy :: proc(cache: ^Glyph_Cache, allocator: mem.Allocator) {
	delete(cache.keys, allocator)
	delete(cache.slots, allocator)
	delete(cache.used, allocator)
	cache^ = {}
}

// The entry that holds `key`, or the unused entry where it would go.
@(private = "file")
glyph_cache_find :: proc(cache: ^Glyph_Cache, key: Glyph_Key) -> (index: int, found: bool) {
	mask := len(cache.keys) - 1
	i := glyph_cache_home(key, mask)
	for _ in 0 ..< len(cache.keys) {
		if !cache.used[i] {return i, false}
		if cache.keys[i] == key {return i, true}
		i = (i + 1) & mask
	}
	unreachable()
}

// The entry where the probe for `key` starts.
@(private = "file")
glyph_cache_home :: proc(key: Glyph_Key, mask: int) -> int {
	packed := [2]u64{u64(key.id) << 32 | u64(key.face) << 16 | u64(key.size_q4), u64(key.subpx) | u64(key.mode) << 8}
	return int(xxhash.XXH3_64_default(mem.slice_to_bytes(packed[:]))) & mask
}

@(private = "file")
glyph_cache_limit :: proc(cache: ^Glyph_Cache) -> int {
	return len(cache.keys) - len(cache.keys) / 4
}

// Removes every entry whose glyph is on `page`.
@(private)
glyph_cache_remove_page :: proc(cache: ^Glyph_Cache, page: draw.Page_Index) {
	for i := 0; i < len(cache.keys); {
		if cache.used[i] && cache.slots[i].page == page {
			glyph_cache_delete(cache, i)
		} else {
			i += 1
		}
	}
}

@(private)
glyph_cache_clear :: proc(cache: ^Glyph_Cache) {
	mem.zero_slice(cache.used)
	cache.count = 0
}

// Deletes entry i without leaving a gap that would cut a probe short: each
// later entry of the chain whose home is not between the gap and itself moves
// back into the gap (Knuth's algorithm R for linear probing). An entry that
// moves to a slot not yet visited by glyph_cache_remove_page is visited there.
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

// The atlas slot for `key`, rasterizing and packing it on a miss. An empty
// glyph is never stored, so empty glyphs at any number of sizes cannot fill
// the table.
glyph :: proc(s: ^System, key: Glyph_Key) -> (Atlas_Slot, Glyph_Status) {
	atlas := &s.color if key.mode == .Color else &s.mono
	entry, found := glyph_cache_find(&atlas.glyphs, key)
	if found {
		slot := atlas.glyphs.slots[entry]
		atlas.pages[slot.page].last_used = s.frame
		return slot, .Ready
	}
	// Answered before the budget and never cached: an empty glyph costs no
	// rasterization, and asking again is as cheap as a lookup.
	if raster_empty(&s.raster, key) {return {}, .Empty}
	if atlas.glyphs.count >= glyph_cache_limit(&atlas.glyphs) {return {}, atlas_short(atlas, .Room, s.frame)}
	if s.raster_spent >= s.desc.raster_budget {return {}, atlas_short(atlas, .Budget, s.frame)}

	s.raster_spent += 1
	slot, status, room := glyph_make(s, atlas, entry, key)
	if !room {return {}, atlas_short(atlas, .Room, s.frame)}
	return slot, status
}

// The glyphs prepare_sdf_glyphs tried and could not make since the atlas last
// reset a page: too large for a page, nothing to draw at the reference size, or
// a failed rasterization. They are not tried or counted again until then.
Unmakeable_Glyphs :: struct {
	keys:       [UNMAKEABLE_GLYPHS_MAX]Glyph_Key,
	count:      int,
	generation: u64, // the System generation these keys were found in
}

// The most glyphs prepare_sdf_glyphs remembers it cannot make. When one more is
// found, the call makes nothing more and returns 0.
UNMAKEABLE_GLYPHS_MAX :: 64

// The most distinct missing glyphs one call of prepare_sdf_glyphs tells apart.
// Past it, the number returned may count a glyph more than once.
@(private = "file")
PREPARE_COUNTED_MAX :: 256

// Makes the distance-field glyphs of the characters of `str` in `font` before
// a frame draws them, so that the frame finds them in the cache. Rasterizes at
// most `count` glyphs that are not in the cache yet, in the order of `str`.
// Call it once in each frame that runs anyway, until it returns 0: a glyph
// costs about 0.45 ms to make, and a frame that draws a name whose glyphs were
// not made ahead pays that for each of them.
//
// Returns how many distinct glyphs of `str` are not in the cache and a later
// call could still make. A glyph it tried and could not make (too large for a
// page, nothing to draw, a failed rasterization) is not counted again until the
// atlas resets a page. So each call that returns more than 0 makes a glyph or
// rules one out, and a caller that calls until 0 always ends. 0 means one of:
// every glyph that can be made is in the cache; the atlas has no room left
// for glyphs made ahead; its glyph table is full; `count` is 0 or less; the
// string could not be shaped; or more than UNMAKEABLE_GLYPHS_MAX glyphs could
// not be made. A call that stops for lack of room keeps what it made before.
//
// A glyph made ahead never takes the room a drawn glyph would have had: it is
// packed only where the atlas keeps a page that holds no glyph, so with one
// page it makes nothing. It does not mark its page as used by the frame, so it
// never keeps a page from being evicted.
//
// Each character is shaped on its own, so a ligature in `str` makes the glyphs
// of its characters, not the ligature. A glyph that a name shapes differently
// in context is made when that name is drawn.
//
// It asks for no frame, takes nothing from the frame's raster budget, and
// leaves the status of every glyph a frame draws as it was.
prepare_sdf_glyphs :: proc(s: ^System, str: string, font: Font, count: int) -> (missing: int) {
	if count <= 0 {return 0}
	unmakeable := &s.unmakeable
	if unmakeable.generation != s.generation {unmakeable^ = {generation = s.generation}}
	counted: [PREPARE_COUNTED_MAX]Glyph_Key
	counted_len, tried := 0, 0
	for r, start in str {
		run := shape_cached(s, str[start:][:utf8.rune_size(r)], font)
		if run == nil {return 0}
		for g in run.glyphs {
			if .Line_Break in g.flags {continue}
			key, _ := glyph_key_for(g, 0, 0, .Sdf)
			entry, found := glyph_cache_find(&s.mono.glyphs, key)
			if found || raster_empty(&s.raster, key) {continue}
			if slice.contains(unmakeable.keys[:unmakeable.count], key) {continue}
			if tried < count {
				tried += 1
				if s.mono.glyphs.count >= glyph_cache_limit(&s.mono.glyphs) {return 0}
				_, status, room := glyph_make(s, &s.mono, entry, key, ahead = true)
				if !room {return 0}
				if status == .Ready {continue}
				if unmakeable.count == len(unmakeable.keys) {return 0}
				unmakeable.keys[unmakeable.count] = key
				unmakeable.count += 1
				continue
			}
			if slice.contains(counted[:counted_len], key) {continue}
			if counted_len < len(counted) {
				counted[counted_len] = key
				counted_len += 1
			}
			missing += 1
		}
	}
	return missing
}

// Rasterizes `key`, packs it on a page of `atlas`, and puts it in the table at
// `entry`, the unused entry where it goes. `room` is false when no page has
// space for it, and then the atlas is as it was. `ahead` as for atlas_alloc.
@(private = "file")
glyph_make :: proc(s: ^System, atlas: ^Atlas, entry: int, key: Glyph_Key, ahead := false) -> (Atlas_Slot, Glyph_Status, bool) {
	bitmap, status := rasterize(&s.raster, key, s.desc.sdf_ref_px, atlas.page_size - 2)
	if status != .Ready {return {}, status, true}
	page, origin, ok := atlas_alloc(atlas, bitmap.size + 2, s.frame, ahead)
	if !ok {return {}, .Deferred, false}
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
	atlas.glyphs.used[entry] = true
	atlas.glyphs.keys[entry] = key
	atlas.glyphs.slots[entry] = slot
	atlas.glyphs.count += 1
	return slot, .Ready, true
}
