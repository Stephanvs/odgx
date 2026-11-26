package text

import "core:c"
import "core:math"
import "core:mem/virtual"
import stbtt "vendor:stb/truetype"

@(private = "file")
Embedded_Face :: struct {
	font:   Font,
	data:   []u8,
	source: string,
}

// The faces the library ships, each the primary face of its logical font.
@(private = "file", rodata)
EMBEDDED_FACES := [?]Embedded_Face {
	{.Ui, #load("fonts/IBMPlexSans-Regular.ttf"), "IBMPlexSans-Regular.ttf"},
	{.Ui_Semibold, #load("fonts/IBMPlexSans-SemiBold.ttf"), "IBMPlexSans-SemiBold.ttf"},
	{.Mono, #load("fonts/Lilex-Regular.ttf"), "Lilex-Regular.ttf"},
}

// The logical fonts whose stacks end in the system fallback faces. Icons has
// none: a missing icon is a programming error, not a script to cover.
@(private = "file")
FALLBACK_FONTS :: bit_set[Font]{.Ui, .Ui_Semibold, .Mono}

// Loads the embedded fonts and, unless system_fallbacks is false, memory-maps
// the OS fallback faces (CJK, symbols, emoji outlines) up front. Mapping copies
// nothing, but face_parse reads a little of every face to validate it:
// stb_truetype's InitFont walks the table directory and reads maxp, head, and
// the cmap's encoding records (and a CFF face's header and indexes), and the
// metrics come from hhea. The pages that hold those load now. The rest of a
// face loads on use: shaper_create reads its shaping tables, and a glyph's
// outline loads when it is first rasterized. Afterwards the set never
// changes, which is what makes sharing it across threads safe without a lock.
// Fails only when an embedded font is corrupt. Without system fallbacks the
// result is the same on every machine, which is what headless tests need.
font_set_load_default :: proc(fs: ^Font_Set, system_fallbacks := true, allocator := context.allocator) -> Error {
	fs^ = {}
	fs.missing = make([dynamic]string, allocator)
	for embedded in EMBEDDED_FACES {
		face, ok := face_parse(embedded.data, 0, embedded.source)
		if !ok {
			font_set_destroy(fs)
			return .Font_Invalid
		}
		index := font_set_push_face(fs, face) or_return
		stack_append(fs, embedded.font, index)
	}
	if !system_fallbacks {return .None}

	for path in system_fallback_paths() {
		data, map_err := virtual.map_file_from_path(path, {.Read})
		if map_err != nil {
			append(&fs.missing, path)
			continue
		}
		face, ok := face_parse(data, 0, path)
		if !ok || fs.face_count == MAX_FACES {
			virtual.unmap_file(data)
			append(&fs.missing, path)
			continue
		}
		index, _ := font_set_push_face(fs, face)
		fs.mapped[index] = data
		for font in FALLBACK_FONTS {stack_append(fs, font, index)}
	}
	return .None
}

// Adds an application font in front of the fallbacks of `font`: it becomes the
// first face of that stack, and the faces already there back it up. Call before
// the set is shared with any thread. The set keeps `data` and never copies it,
// so it must outlive the set.
font_set_add_face :: proc(fs: ^Font_Set, font: Font, data: []u8, index := 0) -> Error {
	face, ok := face_parse(data, index, "application font")
	if !ok {return .Font_Invalid}
	if fs.stack_len[font] == MAX_STACK {return .Too_Many_Faces}
	face_index := font_set_push_face(fs, face) or_return
	stack := &fs.stacks[font]
	for i := fs.stack_len[font]; i > 0; i -= 1 {stack[i] = stack[i - 1]}
	stack[0] = face_index
	fs.stack_len[font] += 1
	return .None
}

// Unmaps the system faces and frees the diagnostics. Embedded and application
// font bytes are not the set's to free.
font_set_destroy :: proc(fs: ^Font_Set) {
	for data in fs.mapped {
		if data != nil {virtual.unmap_file(data)}
	}
	delete(fs.missing)
	fs^ = {}
}

@(private = "file")
font_set_push_face :: proc(fs: ^Font_Set, face: Face) -> (Face_Index, Error) {
	if fs.face_count == MAX_FACES {return 0, .Too_Many_Faces}
	fs.faces[fs.face_count] = face
	fs.face_count += 1
	return Face_Index(fs.face_count - 1), .None
}

// A full stack drops the face: the stack already covers more than any label needs.
@(private = "file")
stack_append :: proc(fs: ^Font_Set, font: Font, index: Face_Index) {
	if fs.stack_len[font] == MAX_STACK {return}
	fs.stacks[font][fs.stack_len[font]] = index
	fs.stack_len[font] += 1
}

// Validates a face with stb_truetype and reads its vertical metrics from hhea.
@(private = "file")
face_parse :: proc(data: []u8, index: int, source: string) -> (face: Face, ok: bool) {
	if len(data) == 0 {return}
	offset := stbtt.GetFontOffsetForIndex(raw_data(data), c.int(index))
	if offset < 0 {return}
	info: stbtt.fontinfo
	if !stbtt.InitFont(&info, raw_data(data), offset) {return}
	ascent, descent, line_gap: c.int
	stbtt.GetFontVMetrics(&info, &ascent, &descent, &line_gap)
	face = {
		data         = data,
		index        = index,
		units_per_em = math.round(1 / stbtt.ScaleForMappingEmToPixels(&info, 1)),
		ascent       = f32(ascent),
		descent      = f32(-descent),
		line_gap     = f32(line_gap),
		source       = source,
	}
	return face, true
}
