package text

import "base:runtime"
import "core:compress"
import "core:image/png"
import "core:math"
import "core:mem"
import "odgx:draw"

// Pictures: application pixels drawn from the Color atlas through the Image
// kind. The text system owns them because it owns that atlas: its CPU pages,
// its packer, its eviction, the uploads, and the re-upload after a lost device.
//
// Who owns what:
//   Picture_Pixels  made by a pure constructor on any thread: the picture,
//                   premultiplied, as a chain of levels, each half the size of
//                   the one before.
//   Picture         a handle. picture_create moves the levels into the system
//                   and leaves the caller's Picture_Pixels empty. The system
//                   frees them in picture_replace, picture_destroy, or
//                   system_destroy, with the allocator that made them.
//   Residency       which levels and rounded bakes of a picture are on a Color
//                   page now. It lives in the Color atlas's picture table and
//                   leaves it with its page, as a glyph leaves the glyph table.
//
// How a picture reaches the screen. ui paint calls picture_sprite with the
// size the picture is drawn at. That picks the coarsest level still at least
// that large on the axis squeezed less, so the sampler minifies by less than
// 2 to 1 there. A level that is not resident is packed with the glyph packer
// and copied in, its edge texels repeated into the texel of padding around it.
// A picture with rounded corners is baked instead, at the size it is drawn,
// with the corners' coverage multiplied in. A page reset drops the residency,
// and the next draw copies the level in, or bakes, again from the levels the
// system keeps.
//
// The texels behind a slot never change. picture_replace drops every
// residency of the picture: the old texels stay where they are, unused, until
// their page is reset, and the new pixels take new slots, so the instances
// that draw them change. A page reset bumps System.generation, which
// flush_uploads writes into the draw list, whose hash covers it.
//
// Threads. picture_pixels_from_rgba8, picture_pixels_from_png, and
// picture_pixels_destroy take no System and are safe on any thread. Every
// procedure that takes a ^System is main-thread only, like the rest of it.

// A picture of one System, or none. The low 16 bits are its entry in the
// system's picture table and the high 16 the entry's generation, which never
// repeats: an entry whose generations run out is retired. So a handle kept
// past picture_destroy names nothing for the life of the system, and draws
// nothing. A handle means nothing to another System.
Picture :: distinct u32 // 0 = no picture

// The longest side a picture may have, in texels. A picture of this size is
// as many texels as core:image/png decodes at most.
MAX_PICTURE_SIDE :: 8192

// The levels of a picture: level k is its size halved k times, rounded to the
// nearest texel, and the chain ends at 1 by 1. A side of MAX_PICTURE_SIDE gets
// there at level 13.
MAX_PICTURE_LEVELS :: 14

// The most pictures a System can hold alive, which the 16 bits of a handle
// that name its entry count.
MAX_PICTURES :: 65_536

// How many levels and rounded bakes of one picture may be resident at once.
// Past it, the one drawn longest ago loses its residency, and its texels stay
// unused until their page is reset.
PICTURE_RESIDENT_MAX :: 8

// How the color channels of incoming RGBA8 relate to alpha.
Alpha :: enum u8 {
	Straight, // what PNG and most decoders give
	Premultiplied, // already multiplied, as the Color atlas holds them. A channel above its alpha is the caller's error
}

// A picture ready to register: premultiplied sRGB RGBA8, rows tightly packed,
// top row first, as a chain of levels. Plain memory from `allocator`, with no
// tie to a System. The zero value is empty, and destroying it does nothing.
Picture_Pixels :: struct {
	size:        [2]i32, // level 0, in texels
	density:     f32, // texels per logical px: 2 for an asset drawn for 200 percent
	levels:      [MAX_PICTURE_LEVELS][]u8, // levels[k] holds the texels of level k; nil after picture_create freed it
	level_count: int,
	allocator:   mem.Allocator, // the levels' allocator; the main thread frees them with it once a System owns them
}

// Why a picture call did nothing. Every failure leaves what the call was
// given as it was.
Picture_Error :: enum u8 {
	None,
	Out_Of_Memory,
	Bad_Size, // a side of 0 or less, bytes that do not hold 4 per texel, or empty pixels
	Too_Large, // a side past MAX_PICTURE_SIDE, or a PNG past its Png_Limits
	Png_Invalid, // core:image/png cannot decode the bytes
	Table_Full, // System_Desc.pictures_max pictures are alive, or every free entry is retired
	Stale, // the handle names no live picture of this System
}

// What picture_pixels_from_png accepts. Both limits are checked before
// anything is inflated. Zero takes the default.
Png_Limits :: struct {
	max_bytes: int, // of the encoded file; 0 = 64 MiB
	max_side:  i32, // of either side, in texels; 0 = MAX_PICTURE_SIDE, and never more
}

// What ui paint asks of a picture: the size it is drawn at, which part of it
// shows, and how the corners of the drawn rect are rounded.
Picture_Request :: struct {
	target: [2]f32, // the drawn size in target px, before any clip; the level is chosen from it
	crop:   [4]f32, // u0, v0, u1, v1 of the whole picture, from 0 to 1; zero = all of it
	// The corners of the drawn rect in target px: top left, top right, bottom
	// right, bottom left, each clamped to half the rect's shorter side as the
	// Rect kind clamps it. Zero = square, drawn straight from a level. Rounded
	// corners are baked: the part of the picture that shows, resampled to the
	// drawn size with the rounded rect's coverage multiplied in, so that drawn
	// one texel to a pixel its edge is the edge of a Rect with these corners.
	radii:  draw.Corners,
}

// Where a request is on the Color atlas: what draw.sprite_instance takes for an
// Image. Valid until the frame ends.
Picture_Sprite :: struct {
	page: draw.Page_Index,
	uv:   [4]f32, // u0, v0, u1, v1 on the page
}

// The pictures of an atlas. A fixed table that system_init allocates for the
// Color atlas; the Mono atlas's is empty.
@(private)
Picture_Table :: struct {
	entries: []Picture_Entry,
	alive:   int,
}

@(private)
Picture_Entry :: struct {
	pixels:     Picture_Pixels, // owned while alive; empty while free
	generation: u16, // of the handle that names this entry now, or next; 0 = retired
	alive:      bool,
	resident:   [PICTURE_RESIDENT_MAX]Picture_Residency,
}

// One variant of a picture on a page, padding excluded. Dropped when its page
// is reset, when the picture is replaced or destroyed, and when a newer
// variant of the picture needs its place.
@(private)
Picture_Residency :: struct {
	variant:   Picture_Variant, // nil = unused
	page:      draw.Page_Index,
	at:        [2]i32,
	size:      [2]i32,
	last_used: u64, // the System frame that drew it last
}

// Which texels a residency holds.
@(private)
Picture_Variant :: union {
	Picture_Level,
	Picture_Rounded,
}

// One level as it is: a crop is applied through the uv.
@(private)
Picture_Level :: struct {
	level: u8,
}

// The part `crop` of level `level`, resampled to `size` texels, the drawn size
// or as much of it as a page holds, with the coverage of a rect of `target`
// target px and corners `radii` multiplied in. The same request in the next
// frame finds it again; another size, crop, or corners bakes another.
@(private)
Picture_Rounded :: struct {
	level:  u8,
	size:   [2]i32,
	target: [2]f32,
	crop:   [4]f32,
	radii:  draw.Corners,
}

// Converts RGBA8 pixels into a picture's levels, in `allocator`. Pure: any
// thread. Premultiplies Straight input, c * a / 255 rounded, then makes each
// level from the one before with an area-weighted box filter on the
// premultiplied texels, accumulated in f32 and rounded to the nearest step.
//
// `rgba` holds size.x * size.y texels, rows tightly packed, top row first. It
// is read, not kept. A density that is not a positive number is taken as 1.
// On an error nothing is allocated.
picture_pixels_from_rgba8 :: proc(rgba: []u8, size: [2]i32, alpha := Alpha.Straight, density: f32 = 1, allocator := context.allocator) -> (pixels: Picture_Pixels, err: Picture_Error) {
	if size.x <= 0 || size.y <= 0 {return {}, .Bad_Size}
	if size.x > MAX_PICTURE_SIDE || size.y > MAX_PICTURE_SIDE {return {}, .Too_Large}
	if len(rgba) != int(size.x) * int(size.y) * 4 {return {}, .Bad_Size}
	pixels = {size = size, density = density if density > 0 && density < math.F32_MAX else 1, allocator = allocator}
	defer if err != .None {picture_pixels_destroy(&pixels)}

	alloc_err: mem.Allocator_Error
	pixels.levels[0], alloc_err = make([]u8, len(rgba), allocator)
	if alloc_err != nil {return {}, .Out_Of_Memory}
	pixels.level_count = 1
	copy(pixels.levels[0], rgba)
	if alpha == .Straight {
		texels := pixels.levels[0]
		for i := 0; i < len(texels); i += 4 {
			a := u32(texels[i + 3])
			if a == 255 {continue}
			for c in 0 ..< 3 {texels[i + c] = u8((u32(texels[i + c]) * a + 127) / 255)}
		}
	}

	first := level_size(size, 1)
	row, row_err := make([][4]f32, first.x, allocator)
	defer delete(row, allocator)
	sum, sum_err := make([][4]f32, first.x, allocator)
	defer delete(sum, allocator)
	if row_err != nil || sum_err != nil {return pixels, .Out_Of_Memory}
	for k := 1; k < MAX_PICTURE_LEVELS; k += 1 {
		from := level_size(size, k - 1)
		if from == {1, 1} {break}
		to := level_size(size, k)
		pixels.levels[k], alloc_err = make([]u8, int(to.x) * int(to.y) * 4, allocator)
		if alloc_err != nil {return pixels, .Out_Of_Memory}
		pixels.level_count = k + 1
		shrink_level(pixels.levels[k - 1], from, pixels.levels[k], to, row, sum)
	}
	return pixels, .None
}

// Decodes a PNG into a picture's levels, in `allocator`. Pure: any thread.
// The size the header gives and the length of `bytes` are checked against
// `limits` before anything is inflated. A picture without alpha is opaque,
// and 16-bit channels are rounded to 8 bits.
picture_pixels_from_png :: proc(bytes: []u8, density: f32 = 1, limits := Png_Limits{}, allocator := context.allocator) -> (Picture_Pixels, Picture_Error) {
	max_bytes := limits.max_bytes if limits.max_bytes > 0 else 64 << 20
	max_side := min(limits.max_side, MAX_PICTURE_SIDE) if limits.max_side > 0 else MAX_PICTURE_SIDE
	if len(bytes) > max_bytes {return {}, .Too_Large}
	// The signature, then the IHDR chunk: its length, its type, and the
	// width and height first in its data, big endian.
	if len(bytes) < 33 || string(bytes[:8]) != "\x89PNG\r\n\x1a\n" || string(bytes[12:16]) != "IHDR" {return {}, .Png_Invalid}
	width := u32(bytes[16]) << 24 | u32(bytes[17]) << 16 | u32(bytes[18]) << 8 | u32(bytes[19])
	height := u32(bytes[20]) << 24 | u32(bytes[21]) << 16 | u32(bytes[22]) << 8 | u32(bytes[23])
	if width == 0 || height == 0 {return {}, .Png_Invalid}
	if width > u32(max_side) || height > u32(max_side) {return {}, .Too_Large}

	// png.destroy frees the image with context.allocator.
	context.allocator = allocator
	img, decode_err := png.load_from_bytes(bytes, {.alpha_add_if_missing}, allocator)
	defer png.destroy(img)
	if decode_err != nil {
		if e, ok := decode_err.(runtime.Allocator_Error); ok && e != .None {return {}, .Out_Of_Memory}
		if c, ok := decode_err.(compress.Error); ok {
			if e, inner := c.(runtime.Allocator_Error); inner && e != .None {return {}, .Out_Of_Memory}
		}
		return {}, .Png_Invalid
	}
	size := [2]i32{i32(img.width), i32(img.height)}
	if img.channels == 4 && img.depth == 8 {
		return picture_pixels_from_rgba8(img.pixels[:], size, .Straight, density, allocator)
	}
	if img.channels < 1 || img.channels > 4 || (img.depth != 8 && img.depth != 16) {return {}, .Png_Invalid}
	rgba, alloc_err := make([]u8, int(size.x) * int(size.y) * 4, allocator)
	if alloc_err != nil {return {}, .Out_Of_Memory}
	defer delete(rgba, allocator)
	channel :: proc(img: ^png.Image, texel, c: int) -> u8 {
		at := texel * img.channels + c
		if img.depth == 8 {return img.pixels[at]}
		wide := mem.slice_data_cast([]u16, img.pixels[:])[at]
		return u8((u32(wide) * 255 + 32_767) / 65_535)
	}
	for texel in 0 ..< int(size.x) * int(size.y) {
		out := rgba[texel * 4:][:4]
		switch img.channels {
		case 1, 2:
			grey := channel(img, texel, 0)
			out[0], out[1], out[2] = grey, grey, grey
			out[3] = channel(img, texel, 1) if img.channels == 2 else 255
		case 3, 4:
			for c in 0 ..< 3 {out[c] = channel(img, texel, c)}
			out[3] = channel(img, texel, 3) if img.channels == 4 else 255
		}
	}
	return picture_pixels_from_rgba8(rgba, size, .Straight, density, allocator)
}

// Frees the levels and leaves the zero value. Safe on an empty value, and so
// on one whose levels picture_create took.
picture_pixels_destroy :: proc(pixels: ^Picture_Pixels) {
	for level in pixels.levels[:pixels.level_count] {
		if level != nil {delete(level, pixels.allocator)}
	}
	pixels^ = {}
}

// Registers a picture. Main thread. Takes the levels: on success `pixels^` is
// left empty, and the system frees them later; on an error they stay with the
// caller as they were. Levels larger than a Color page less its padding are
// freed at once, since no page could hold them, and the picture draws from
// the largest one left. Nothing is packed yet: a level reaches the atlas the
// first time a frame draws it.
picture_create :: proc(s: ^System, pixels: ^Picture_Pixels) -> (Picture, Picture_Error) {
	if pixels.level_count == 0 {return 0, .Bad_Size}
	table := &s.color.pictures
	for &entry, index in table.entries {
		if entry.alive || entry.generation == 0 {continue}
		entry.pixels = pixels^
		pixels^ = {}
		entry.alive = true
		table.alive += 1
		drop_unpackable_levels(&entry.pixels, s.color.page_size - 2)
		return Picture(u32(entry.generation) << 16 | u32(index)), .None
	}
	return 0, .Table_Full
}

// Gives a picture new pixels, of any size, under the same handle. Main thread.
// Takes the levels as picture_create does, and frees the old ones. Every
// residency of the picture is dropped, so the next frame that draws it packs
// the new pixels into new slots: the texels behind a slot never change, and
// an instance of the new pixels differs from one of the old. On an error the
// picture and `pixels^` are as they were.
picture_replace :: proc(s: ^System, picture: Picture, pixels: ^Picture_Pixels) -> Picture_Error {
	entry := picture_entry(&s.color.pictures, picture) or_return
	if pixels.level_count == 0 {return .Bad_Size}
	picture_pixels_destroy(&entry.pixels)
	entry.pixels = pixels^
	pixels^ = {}
	entry.resident = {}
	drop_unpackable_levels(&entry.pixels, s.color.page_size - 2)
	return .None
}

// Frees a picture's levels and its entry in the table. Main thread. Its
// texels stay unused on their pages until those are reset. Destroying 0 does
// nothing; a handle that names no live picture is Stale, and nothing changes.
picture_destroy :: proc(s: ^System, picture: Picture) -> Picture_Error {
	if picture == 0 {return .None}
	table := &s.color.pictures
	entry := picture_entry(table, picture) or_return
	picture_pixels_destroy(&entry.pixels)
	// 65,535 + 1 wraps to 0, the retired mark.
	entry^ = {generation = entry.generation + 1}
	table.alive -= 1
	return .None
}

// The picture's size in logical px: its texels divided by its density. ok is
// false for a handle that names no live picture.
picture_size :: proc(s: ^System, picture: Picture) -> (size: [2]f32, ok: bool) {
	entry, err := picture_entry(&s.color.pictures, picture)
	if err != .None {return}
	return {f32(entry.pixels.size.x), f32(entry.pixels.size.y)} / entry.pixels.density, true
}

// Where `request` is on the Color atlas, packing its level on a miss. Main
// thread, during paint: the twin of `glyph`, with the same statuses.
//   Ready     drawn: the sprite is valid until this frame ends.
//   Empty     nothing to draw: a handle that names no live picture, or a target
//             or crop with no area.
//   Deferred  not packed this frame: the frame's picture budget is spent
//             (System_Desc.picture_budget_texels), or no page has room and the
//             next begin_frame evicts. The frame asks for another.
//   Failed    no room while every page is in use by this frame and the atlas
//             is refilling: one frame needs more than the atlas holds. No
//             frame is asked for, and the next frame that runs still evicts.
// The level is the coarsest whose part in the crop is still at least the
// target on the axis that is squeezed less; a picture squeezed much more on
// one axis than on the other still aliases on that one. A request with
// rounded corners is baked from that level (see Picture_Request.radii), and
// its sprite covers the bake whole. A hit marks its page as used by this
// frame. A miss counts the texels it writes against the budget, which one
// write may pass, so that any picture can be drawn.
picture_sprite :: proc(s: ^System, picture: Picture, request: Picture_Request) -> (Picture_Sprite, Glyph_Status) {
	entry, err := picture_entry(&s.color.pictures, picture)
	if err != .None {return {}, .Empty}
	crop := request.crop if request.crop != {} else {0, 0, 1, 1}
	for &edge in crop {edge = clamp(edge, 0, 1)}
	target := request.target
	if !(crop[2] > crop[0] && crop[3] > crop[1] && target.x > 0 && target.y > 0 && target.x < math.F32_MAX && target.y < math.F32_MAX) {return {}, .Empty}

	atlas := &s.color
	level := picture_level(&entry.pixels, crop, target)
	variant := Picture_Variant(Picture_Level{level = u8(level)})
	size := level_size(entry.pixels.size, level)
	rounded := request.radii != {}
	if rounded {
		payload := f32(atlas.page_size - 2)
		size = {i32(clamp(math.round(target.x), 1, payload)), i32(clamp(math.round(target.y), 1, payload))}
		variant = Picture_Rounded{level = u8(level), size = size, target = target, crop = crop, radii = request.radii}
	}
	resident: ^Picture_Residency
	for &r in entry.resident {
		if r.variant == variant {
			resident = &r
			break
		}
	}
	if resident == nil {
		if s.picture_spent >= s.desc.picture_budget_texels {return {}, atlas_short(atlas, .Budget, s.frame)}
		page, origin, ok := atlas_alloc(atlas, size + 2, s.frame)
		if !ok {return {}, atlas_short(atlas, .Room, s.frame)}
		s.picture_spent += int(size.x) * int(size.y)
		if rounded {
			atlas_write_rounded(atlas, page, origin + 1, &entry.pixels, variant.(Picture_Rounded))
		} else {
			atlas_write_extruded(atlas, page, origin + 1, size, entry.pixels.levels[level])
		}
		resident = &entry.resident[0]
		for &r in entry.resident[1:] {
			if resident.variant == nil {break}
			if r.variant == nil || r.last_used < resident.last_used {resident = &r}
		}
		resident^ = {variant = variant, page = page, at = origin + 1, size = size}
	}
	resident.last_used = s.frame
	atlas.pages[resident.page].last_used = s.frame
	if rounded {crop = {0, 0, 1, 1}}
	texels := f32(atlas.page_size)
	at, extent := [2]f32{f32(resident.at.x), f32(resident.at.y)}, [2]f32{f32(resident.size.x), f32(resident.size.y)}
	return {
		page = resident.page,
		uv = {(at.x + crop[0] * extent.x) / texels, (at.y + crop[1] * extent.y) / texels, (at.x + crop[2] * extent.x) / texels, (at.y + crop[3] * extent.y) / texels},
	}, .Ready
}

// The entry of a live picture, or Stale.
@(private = "file")
picture_entry :: proc(t: ^Picture_Table, picture: Picture) -> (^Picture_Entry, Picture_Error) {
	index, generation := int(u32(picture) & 0xFFFF), u16(u32(picture) >> 16)
	if picture == 0 || index >= len(t.entries) {return nil, .Stale}
	entry := &t.entries[index]
	if !entry.alive || entry.generation != generation {return nil, .Stale}
	return entry, .None
}

// The size of level k: each side halved k times, rounded to the nearest
// texel, and never below 1. 300 by 200 gives 150 by 100, 75 by 50, 38 by 25.
@(private = "file")
level_size :: proc(size: [2]i32, k: int) -> [2]i32 {
	half := i32(1) << uint(k) >> 1
	return {max(1, (size.x + half) >> uint(k)), max(1, (size.y + half) >> uint(k))}
}

// The level a request draws from: the coarsest whose part in `crop` is still
// at least `target` on the axis squeezed less, so the sampler minifies by
// less than 2 to 1 on that axis; then the next one a page can hold.
@(private = "file")
picture_level :: proc(pixels: ^Picture_Pixels, crop: [4]f32, target: [2]f32) -> int {
	span := [2]f32{(crop[2] - crop[0]) * f32(pixels.size.x), (crop[3] - crop[1]) * f32(pixels.size.y)}
	// Past 2^20 every picture is at its last level.
	ratio := min(span.x / target.x, span.y / target.y, 1 << 20)
	k := int(math.floor(math.log2(ratio))) if ratio >= 2 else 0
	k = min(k, pixels.level_count - 1)
	for pixels.levels[k] == nil {k += 1}
	return k
}

// Frees the levels whose sides pass `payload`, which no page could hold. The
// last level is 1 by 1, so one is always left.
@(private = "file")
drop_unpackable_levels :: proc(pixels: ^Picture_Pixels, payload: i32) {
	for k in 0 ..< pixels.level_count {
		size := level_size(pixels.size, k)
		if size.x <= payload && size.y <= payload {break}
		delete(pixels.levels[k], pixels.allocator)
		pixels.levels[k] = nil
	}
}

// Level `to` of a picture from level `from`, each destination texel the mean
// of the source area it covers, every source texel weighted by how much of it
// lies inside. `row` and `sum` hold at least to.x entries.
@(private = "file")
shrink_level :: proc(src: []u8, from: [2]i32, dst: []u8, to: [2]i32, row, sum: [][4]f32) {
	w0, h0, w1, h1 := int(from.x), int(from.y), int(to.x), int(to.y)
	for y1 in 0 ..< h1 {
		mem.zero_slice(sum[:w1])
		// Destination row y1 covers source rows lo to hi, counted in steps of
		// 1 / h1 of a row, so every overlap is a whole number.
		lo, hi := y1 * h0, (y1 + 1) * h0
		for y0 := lo / h1; y0 * h1 < hi; y0 += 1 {
			overlap := min(hi, (y0 + 1) * h1) - max(lo, y0 * h1)
			shrink_row(src[y0 * w0 * 4:][:w0 * 4], w0, row[:w1])
			weight := f32(overlap) / f32(h0)
			for x in 0 ..< w1 {sum[x] += row[x] * weight}
		}
		for x in 0 ..< w1 {
			for c in 0 ..< 4 {dst[(y1 * w1 + x) * 4 + c] = u8(clamp(sum[x][c], 0, 255) + 0.5)}
		}
	}
}

// One source row of w0 texels shrunk to len(row), as shrink_level does down.
@(private = "file")
shrink_row :: proc(src: []u8, w0: int, row: [][4]f32) {
	w1 := len(row)
	for x1 in 0 ..< w1 {
		lo, hi := x1 * w0, (x1 + 1) * w0
		total: [4]f32
		for x0 := lo / w1; x0 * w1 < hi; x0 += 1 {
			overlap := f32(min(hi, (x0 + 1) * w1) - max(lo, x0 * w1))
			texel := src[x0 * 4:][:4]
			total += [4]f32{f32(texel[0]), f32(texel[1]), f32(texel[2]), f32(texel[3])} * overlap
		}
		row[x1] = total / f32(w0)
	}
}

// Copies `size` texels of RGBA8 to a Color page at `at`, and its edge texels
// once more into the ring of padding around it, corners included: a glyph's
// padding is transparent, a picture's repeats its edge. A bilinear sample at
// the edge of an enlarged picture then reads the edge color twice, as clamped
// addressing would, instead of fading toward transparent.
@(private = "file")
atlas_write_extruded :: proc(a: ^Atlas, page: draw.Page_Index, at, size: [2]i32, texels: []u8) {
	p := &a.pages[page]
	stride := int(a.page_size) * 4
	row := int(size.x) * 4
	for y in 0 ..< int(size.y) {copy(p.pixels[(int(at.y) + y) * stride + int(at.x) * 4:][:row], texels[y * row:][:row])}
	atlas_extrude(a, page, at, size)
}

// Fills the ring of padding around the `size` texels at `at` with their edge
// texels, corners included, and widens the page's dirty rectangle to the ring.
@(private = "file")
atlas_extrude :: proc(a: ^Atlas, page: draw.Page_Index, at, size: [2]i32) {
	p := &a.pages[page]
	stride := int(a.page_size) * 4
	row := int(size.x) * 4
	first := int(at.y) * stride + int(at.x) * 4
	last := first + (int(size.y) - 1) * stride
	copy(p.pixels[first - stride:][:row], p.pixels[first:][:row])
	copy(p.pixels[last + stride:][:row], p.pixels[last:][:row])
	for y in -1 ..= int(size.y) {
		at_row := first + y * stride
		copy(p.pixels[at_row - 4:][:4], p.pixels[at_row:][:4])
		copy(p.pixels[at_row + row:][:4], p.pixels[at_row + row - 4:][:4])
	}
	atlas_dirty(p, {at.x - 1, at.y - 1, size.x + 2, size.y + 2})
}

// Bakes a rounded variant to a Color page at `at`: each of its texels is the
// part `crop` of its level sampled bilinearly at the texel's center, edges
// clamped, times the coverage of the rounded rect at that center, which is
// the Rect kind's: clamp(0.5 - d / s, 0, 1), with d the signed distance in
// target px and s the target px a texel spans, 1 when the bake is drawn one
// texel to a pixel.
@(private = "file")
atlas_write_rounded :: proc(a: ^Atlas, page: draw.Page_Index, at: [2]i32, pixels: ^Picture_Pixels, v: Picture_Rounded) {
	p := &a.pages[page]
	stride := int(a.page_size) * 4
	level := pixels.levels[v.level]
	level_extent := level_size(pixels.size, int(v.level))
	w, h := int(level_extent.x), int(level_extent.y)
	size := [2]f32{f32(v.size.x), f32(v.size.y)}
	span := max(v.target.x / size.x, v.target.y / size.y)
	fetch :: proc(level: []u8, w, x, y: int) -> [4]f32 {
		t := level[(y * w + x) * 4:][:4]
		return {f32(t[0]), f32(t[1]), f32(t[2]), f32(t[3])}
	}
	for y in 0 ..< int(v.size.y) {
		fy := (f32(y) + 0.5) / size.y
		ty := (v.crop[1] + fy * (v.crop[3] - v.crop[1])) * f32(h) - 0.5
		y0 := math.floor(ty)
		wy := ty - y0
		row0, row1 := clamp(int(y0), 0, h - 1), clamp(int(y0) + 1, 0, h - 1)
		for x in 0 ..< int(v.size.x) {
			fx := (f32(x) + 0.5) / size.x
			tx := (v.crop[0] + fx * (v.crop[2] - v.crop[0])) * f32(w) - 0.5
			x0 := math.floor(tx)
			wx := tx - x0
			col0, col1 := clamp(int(x0), 0, w - 1), clamp(int(x0) + 1, 0, w - 1)
			top := fetch(level, w, col0, row0) * (1 - wx) + fetch(level, w, col1, row0) * wx
			bottom := fetch(level, w, col0, row1) * (1 - wx) + fetch(level, w, col1, row1) * wx
			d := rounded_rect_distance({fx * v.target.x, fy * v.target.y}, v.target, v.radii)
			texel := (top * (1 - wy) + bottom * wy) * clamp(0.5 - d / span, 0, 1)
			out := p.pixels[(int(at.y) + y) * stride + (int(at.x) + x) * 4:][:4]
			for c in 0 ..< 4 {out[c] = u8(clamp(texel[c], 0, 255) + 0.5)}
		}
	}
	atlas_extrude(a, page, at, v.size)
}

// The signed distance from `p` to a rect from the origin to `size` with
// corners `radii` (top left, top right, bottom right, bottom left), negative
// inside: each corner takes the radius of its quarter, clamped to half the
// shorter side, as the Rect kind does.
@(private = "file")
rounded_rect_distance :: proc(p, size: [2]f32, radii: draw.Corners) -> f32 {
	half := size / 2
	q := p - half
	r := radii[0] if q.y < 0 else radii[3]
	if q.x >= 0 {r = radii[1] if q.y < 0 else radii[2]}
	r = clamp(r, 0, min(half.x, half.y))
	d := [2]f32{abs(q.x), abs(q.y)} - half + r
	outside := [2]f32{max(d.x, 0), max(d.y, 0)}
	return math.sqrt(outside.x * outside.x + outside.y * outside.y) + min(max(d.x, d.y), 0) - r
}

// The picture table of `capacity` entries, from the system's allocator, at
// system_init: the one allocation pictures take from it.
@(private)
picture_table_init :: proc(t: ^Picture_Table, capacity: int, allocator: mem.Allocator) -> Error {
	entries, err := make([]Picture_Entry, capacity, allocator)
	if err != nil {return .Out_Of_Memory}
	for &entry in entries {entry.generation = 1}
	t^ = {entries = entries}
	return .None
}

// Frees the levels of every picture still alive, then the table.
@(private)
picture_table_destroy :: proc(t: ^Picture_Table, allocator: mem.Allocator) {
	for &entry in t.entries {
		if entry.alive {picture_pixels_destroy(&entry.pixels)}
	}
	delete(t.entries, allocator)
	t^ = {}
}

// Drops every residency on `page`, as glyph_cache_remove_page drops glyphs.
@(private)
picture_table_remove_page :: proc(t: ^Picture_Table, page: draw.Page_Index) {
	if t.alive == 0 {return}
	for &entry in t.entries {
		if !entry.alive {continue}
		for &r in entry.resident {
			if r.variant != nil && r.page == page {r = {}}
		}
	}
}
