package text

import "core:c"
import stbtt "vendor:stb/truetype"

// The distance an Sdf glyph's field spans on each side of the outline, in
// texels of the reference size. The outline sits at 128; each texel outward
// subtracts 128 / SDF_RANGE_TEXELS, each texel inward adds it, clamped to 0 and
// 255. The Glyph_Sdf shader needs this to turn the field into coverage.
SDF_RANGE_TEXELS :: 4

// One glyph through whichever rasterizer the system holds. A bitmap with a zero
// size is an empty glyph. A bitmap with a size but no pixels is larger than
// max_size on some side, or memory ran out: the glyph cannot be drawn.
@(private)
rasterize :: proc(r: ^Rasterizer, fonts: ^Font_Set, key: Glyph_Key, sdf_ref_px: int, max_size: i32) -> Raster_Bitmap {
	switch &raster in r {
	case Stb_Rasterizer:
		return stb_rasterize(&raster, fonts, key, sdf_ref_px, max_size)
	}
	return {}
}

// True when the glyph has no outline at all, at any size: a space. Glyphs whose
// outline covers no pixel at a small size are found by rasterize instead.
@(private)
raster_empty :: proc(r: ^Rasterizer, fonts: ^Font_Set, key: Glyph_Key) -> bool {
	switch &raster in r {
	case Stb_Rasterizer:
		info := stb_font_info(&raster, fonts, key.face)
		return info != nil && bool(stbtt.IsGlyphEmpty(info, c.int(key.id)))
	}
	return false
}

@(private)
stb_destroy :: proc(r: ^Stb_Rasterizer) {
	for info in r.infos {
		if info != nil {free(info, r.scratch.allocator)}
	}
	delete(r.scratch)
	r^ = {}
}

@(private = "file")
stb_rasterize :: proc(r: ^Stb_Rasterizer, fonts: ^Font_Set, key: Glyph_Key, sdf_ref_px: int, max_size: i32) -> Raster_Bitmap {
	info := stb_font_info(r, fonts, key.face)
	if info == nil || stbtt.IsGlyphEmpty(info, c.int(key.id)) {return {}}
	switch key.mode {
	case .Coverage, .Color:
		return stb_coverage(r, info, key, max_size)
	case .Sdf:
		return stb_sdf(r, info, key, sdf_ref_px, max_size)
	}
	return {}
}

// Coverage at the key's size and quarter-pixel phase. Color mode spreads the
// same coverage into white RGBA texels, premultiplied as the GPU contract takes
// them: every channel holds the coverage.
@(private = "file")
stb_coverage :: proc(r: ^Stb_Rasterizer, info: ^stbtt.fontinfo, key: Glyph_Key, max_size: i32) -> Raster_Bitmap {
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
	if bitmap.size.x <= 0 || bitmap.size.y <= 0 {return {}}
	if bitmap.size.x > max_size || bitmap.size.y > max_size {return bitmap}

	texels := int(bitmap.size.x) * int(bitmap.size.y)
	if resize(&r.scratch, texels * atlas_texel_bytes(bitmap.format)) != nil {return bitmap}
	stbtt.MakeGlyphBitmapSubpixel(info, raw_data(r.scratch), x1 - x0, y1 - y0, x1 - x0, scale, scale, shift, 0, glyph)
	if bitmap.format == .Color {
		// Back to front, so each coverage byte is read before its texel overwrites it.
		for i := texels - 1; i >= 0; i -= 1 {
			coverage := r.scratch[i]
			r.scratch[4 * i + 0] = coverage
			r.scratch[4 * i + 1] = coverage
			r.scratch[4 * i + 2] = coverage
			r.scratch[4 * i + 3] = coverage
		}
	}
	bitmap.pixels = r.scratch[:]
	return bitmap
}

// A distance field at the reference size, with SDF_RANGE_TEXELS of field around
// the outline. Size and offset are in texels of the reference size.
@(private = "file")
stb_sdf :: proc(r: ^Stb_Rasterizer, info: ^stbtt.fontinfo, key: Glyph_Key, sdf_ref_px: int, max_size: i32) -> Raster_Bitmap {
	scale := stbtt.ScaleForMappingEmToPixels(info, f32(sdf_ref_px))
	w, h, x_offset, y_offset: c.int
	field := stbtt.GetGlyphSDF(info, scale, c.int(key.id), SDF_RANGE_TEXELS, 128, 128.0 / SDF_RANGE_TEXELS, &w, &h, &x_offset, &y_offset)
	if field == nil {return {}}
	defer stbtt.FreeSDF(field, nil)
	bitmap := Raster_Bitmap {
		size   = {i32(w), i32(h)},
		offset = {f32(x_offset), f32(y_offset)},
		format = .Mono,
	}
	if bitmap.size.x > max_size || bitmap.size.y > max_size {return bitmap}
	if resize(&r.scratch, int(w) * int(h)) != nil {return bitmap}
	copy(r.scratch[:], field[:w * h])
	bitmap.pixels = r.scratch[:]
	return bitmap
}

// The stb view of a face, set up the first time the face rasterizes. Faces in
// a Font_Set passed InitFont when they were added, so this fails only when
// memory runs out.
@(private = "file")
stb_font_info :: proc(r: ^Stb_Rasterizer, fonts: ^Font_Set, index: Face_Index) -> ^stbtt.fontinfo {
	if r.infos[index] != nil {return (^stbtt.fontinfo)(r.infos[index])}
	face := &fonts.faces[index]
	info := new(stbtt.fontinfo, r.scratch.allocator)
	if info == nil {return nil}
	offset := stbtt.GetFontOffsetForIndex(raw_data(face.data), c.int(face.index))
	if !stbtt.InitFont(info, raw_data(face.data), offset) {
		free(info, r.scratch.allocator)
		return nil
	}
	r.infos[index] = info
	return info
}
