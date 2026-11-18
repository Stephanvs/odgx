package text

import "core:c"
import "core:mem"
import "core:mem/virtual"
import stbtt "vendor:stb/truetype"

// The distance an Sdf glyph's field spans on each side of the outline, in
// texels of the reference size. The outline sits at 128; each texel outward
// subtracts 128 / SDF_RANGE_TEXELS, each texel inward adds it, clamped to 0 and
// 255. The Glyph_Sdf shader needs this to turn the field into coverage.
SDF_RANGE_TEXELS :: 4

// One glyph through whichever rasterizer the system holds. The status is Ready
// when the bitmap has a size and pixels, which live in the rasterizer's scratch
// memory until its next call. Empty: the outline covers no pixel at this size.
// Failed: the bitmap is larger than max_size on some side, so the glyph cannot
// be drawn.
@(private)
rasterize :: proc(r: ^Rasterizer, key: Glyph_Key, sdf_ref_px: int, max_size: i32) -> (Raster_Bitmap, Glyph_Status) {
	switch &raster in r {
	case Stb_Rasterizer:
		return stb_rasterize(&raster, key, sdf_ref_px, max_size)
	}
	unreachable()
}

// True when the glyph has no outline at all, at any size: a space. Glyphs whose
// outline covers no pixel at a small size are found by rasterize instead.
@(private)
raster_empty :: proc(r: ^Rasterizer, key: Glyph_Key) -> bool {
	switch &raster in r {
	case Stb_Rasterizer:
		return bool(stbtt.IsGlyphEmpty(&raster.infos[key.face], c.int(key.id)))
	}
	unreachable()
}

// Sets up the stb view of every face in `fonts` and reserves a scratch of
// scratch_bytes, the largest bitmap any atlas of the system takes. The scratch
// is committed whole, but the OS backs a page with memory only once a glyph
// that large writes to it.
@(private)
stb_init :: proc(r: ^Stb_Rasterizer, fonts: ^Font_Set, scratch_bytes: int) -> Error {
	for face, i in fonts.faces[:fonts.face_count] {
		offset := stbtt.GetFontOffsetForIndex(raw_data(face.data), c.int(face.index))
		if !stbtt.InitFont(&r.infos[i], raw_data(face.data), offset) {return .Font_Invalid}
	}
	scratch, err := virtual.reserve_and_commit(uint(scratch_bytes))
	if err != nil {return .Out_Of_Memory}
	r.scratch = scratch
	return .None
}

@(private)
stb_destroy :: proc(r: ^Stb_Rasterizer) {
	if r.scratch != nil {virtual.release(raw_data(r.scratch), uint(len(r.scratch)))}
	r^ = {}
}

@(private = "file")
stb_rasterize :: proc(r: ^Stb_Rasterizer, key: Glyph_Key, sdf_ref_px: int, max_size: i32) -> (Raster_Bitmap, Glyph_Status) {
	info := &r.infos[key.face]
	if stbtt.IsGlyphEmpty(info, c.int(key.id)) {return {}, .Empty}
	switch key.mode {
	case .Coverage, .Color:
		return stb_coverage(r, info, key, max_size)
	case .Sdf:
		return stb_sdf(r, info, key, sdf_ref_px, max_size)
	}
	unreachable()
}

// Coverage at the key's size and quarter-pixel phase. Color mode spreads the
// same coverage into white RGBA texels, premultiplied as the GPU contract takes
// them: every channel holds the coverage.
@(private = "file")
stb_coverage :: proc(r: ^Stb_Rasterizer, info: ^stbtt.fontinfo, key: Glyph_Key, max_size: i32) -> (Raster_Bitmap, Glyph_Status) {
	glyph := c.int(key.id)
	scale := stbtt.ScaleForMappingEmToPixels(info, f32(key.size_q4) / 4)
	shift := f32(key.subpx) / 4
	x0, y0, x1, y1: c.int
	stbtt.GetGlyphBitmapBoxSubpixel(info, glyph, scale, scale, shift, 0, &x0, &y0, &x1, &y1)
	bitmap := Raster_Bitmap {
		size   = {i32(x1 - x0), i32(y1 - y0)},
		offset = {f32(x0), f32(y0)},
		format = .Color if key.mode == .Color else .Mono,
	}
	if bitmap.size.x <= 0 || bitmap.size.y <= 0 {return {}, .Empty}
	if bitmap.size.x > max_size || bitmap.size.y > max_size {return {}, .Failed}

	texels := int(bitmap.size.x) * int(bitmap.size.y)
	pixels := r.scratch[:texels * atlas_texel_bytes(bitmap.format)]
	// stb_truetype writes nothing when its malloc fails, so the glyph draws
	// blank instead of as the previous glyph's pixels.
	mem.zero_slice(pixels[:texels])
	stbtt.MakeGlyphBitmapSubpixel(info, raw_data(pixels), x1 - x0, y1 - y0, x1 - x0, scale, scale, shift, 0, glyph)
	if bitmap.format == .Color {
		// Back to front, so each coverage byte is read before its texel overwrites it.
		for i := texels - 1; i >= 0; i -= 1 {
			coverage := pixels[i]
			pixels[4 * i + 0] = coverage
			pixels[4 * i + 1] = coverage
			pixels[4 * i + 2] = coverage
			pixels[4 * i + 3] = coverage
		}
	}
	bitmap.pixels = pixels
	return bitmap, .Ready
}

// A distance field at the reference size, with SDF_RANGE_TEXELS of field around
// the outline. Size and offset are in texels of the reference size.
@(private = "file")
stb_sdf :: proc(r: ^Stb_Rasterizer, info: ^stbtt.fontinfo, key: Glyph_Key, sdf_ref_px: int, max_size: i32) -> (Raster_Bitmap, Glyph_Status) {
	scale := stbtt.ScaleForMappingEmToPixels(info, f32(sdf_ref_px))
	w, h, x_offset, y_offset: c.int
	// Nil only when the outline covers no pixel at this scale. stb_truetype
	// does not check its own allocations here.
	field := stbtt.GetGlyphSDF(info, scale, c.int(key.id), SDF_RANGE_TEXELS, 128, 128.0 / SDF_RANGE_TEXELS, &w, &h, &x_offset, &y_offset)
	if field == nil {return {}, .Empty}
	defer stbtt.FreeSDF(field, nil)
	bitmap := Raster_Bitmap {
		size   = {i32(w), i32(h)},
		offset = {f32(x_offset), f32(y_offset)},
		format = .Mono,
	}
	if bitmap.size.x > max_size || bitmap.size.y > max_size {return {}, .Failed}
	bitmap.pixels = r.scratch[:w * h]
	copy(bitmap.pixels, field[:w * h])
	return bitmap, .Ready
}
