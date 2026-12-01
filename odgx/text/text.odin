// Package text turns strings into positioned glyphs, and glyphs and pictures
// into atlas pixels.
//
//   Shaping      vendor:kb_text_shape on every OS: OpenType GSUB/GPOS, bidi,
//                line-break opportunities, and fallback through each logical
//                font's stack of faces. One shaper everywhere means identical
//                layout on every OS and in headless tests. The Icons stack maps
//                each codepoint to one glyph through the cmap instead.
//   Rasterizing  behind the Rasterizer port. stb_truetype everywhere: coverage
//                masks with quarter-pixel horizontal phases, and signed distance
//                fields for world-space text. DirectWrite (Windows) and Core Text
//                (macOS) are later implementations of the same port, adopted per
//                OS only if a side-by-side capture shows crisper text.
//   Atlas        R8 pages (coverage and SDF) and RGBA8 pages (color), packed with
//                a skyline packer, evicted a whole page at a time, least recently
//                used first, or all at once when one frame uses every page. Each
//                atlas keeps the table of its glyphs, and a page leaves it with
//                its pixels. Each page keeps a CPU copy, so a lost GPU device
//                re-uploads instead of re-rasterizing.
//   Pictures     application pixels in the RGBA8 pages, beside color glyphs:
//                decoded and shrunk into levels off the main thread, registered
//                once, and packed, or baked with rounded corners, the first
//                time a frame draws them (see picture.odin).
//
// Threads. Font_Set is immutable after loading: share it freely. A Shaper holds
// per-thread state: one per thread. System (shape cache, glyph cache, atlas) is
// main-thread only.
//
// Files that implement this package:
//   text.odin                   this API
//   fonts.odin                  Font_Set loading, embedded fonts (#load), fallback stacks
//   system_fonts_windows.odin   fallback face paths per OS, memory-mapped read-only
//   system_fonts_darwin.odin
//   system_fonts_linux.odin
//   shape.odin                  Shaper over kb_text_shape and the icon cmap, break opportunities, shape cache
//   lines.odin                  wrap, measure, caret and hit positions, cluster cells (pure)
//   glyph_cache.odin            Glyph_Key table, per-frame raster budget, glyphs made ahead
//   atlas.odin                  pages, skyline packer, shortfalls, eviction, uploads
//   picture.odin                pictures: decoding, levels, the picture table, residency
//   raster_stb.odin             portable rasterizer: coverage and SDF
//   raster_dwrite_windows.odin  later: IDWriteGlyphRunAnalysis over in-memory font files
//   raster_coretext_darwin.odin later: CTFontDrawGlyphs into a CGBitmapContext
//   fonts/                      IBM Plex Sans (UI), Lilex (code), and their licenses
package text

import "core:mem"
import "odgx:draw"
import stbtt "vendor:stb/truetype"

// Logical fonts. Each is a stack of faces: the primary face, then fallbacks in
// order. Shaping walks the stack per cluster, so a CJK identifier in a Latin
// label shapes with the first face that covers it.
Font :: enum u8 {
	Ui, // IBM Plex Sans
	Ui_Semibold,
	Mono, // Lilex
	Icons, // the application's icon font: empty until a face is added, one codepoint per icon
}

Face_Index :: distinct u16

Face :: struct {
	data:         []u8, // font file bytes, embedded or memory-mapped; never written
	index:        int, // face index within a collection (.ttc)
	units_per_em: f32,
	ascent:       f32, // font units, from hhea
	descent:      f32, // font units, positive below the baseline
	line_gap:     f32,
	source:       string, // file name, for diagnostics
}

MAX_FACES :: 32
MAX_STACK :: 8

// The range the rasterizer writes an Sdf glyph's field with, in texels of the
// reference size: the one value the Glyph_Sdf shader reads (see draw).
SDF_RANGE_TEXELS :: draw.SDF_RANGE_TEXELS

Font_Set :: struct {
	faces:      [MAX_FACES]Face,
	face_count: int,
	stacks:     [Font][MAX_STACK]Face_Index,
	stack_len:  [Font]int,
	mapped:     [MAX_FACES][]u8, // memory-mapped files, unmapped by font_set_destroy
	missing:    [dynamic]string, // fallback fonts this system lacks: a diagnostic, not an error
}

Error :: enum u8 {
	None,
	Font_Unreadable,
	Font_Invalid,
	Too_Many_Faces,
	Out_Of_Memory,
}

// ---------------------------------------------------------------------------
// Shaping. Positions are in em units (font size 1): a run is shaped once and
// drawn at any size, scale, or zoom without reshaping.
// ---------------------------------------------------------------------------

Glyph :: struct {
	id:         u32, // glyph index within `face`
	face:       Face_Index,
	flags:      Glyph_Flags,
	cluster:    u32, // byte offset in the source string where this glyph's cluster starts
	x_em:       f32, // pen position from the start of the run, plus the glyph's own offset
	y_em:       f32, // vertical offset from the baseline, y down (marks)
	advance_em: f32,
}

// What the source codepoint of a glyph means for line layout.
Glyph_Flag :: enum u8 {
	Whitespace, // hangs past the end of a wrapped line: never counts toward its width
	Line_Break, // a newline or paragraph separator: ends its line in wrap; draw nothing for it
}
Glyph_Flags :: distinct bit_set[Glyph_Flag; u8]

Shaped_Run :: struct {
	glyphs:     []Glyph,
	breaks:     []u32, // byte offsets inside the string where a line may break (UAX #14), ascending
	byte_len:   int, // length of the source string
	width_em:   f32,
	ascent_em:  f32, // maximum over the faces used
	descent_em: f32,
	allocator:  mem.Allocator,
}

// Per-thread shaping state. kb_text_shape parses each face once per shaper from
// the shared, immutable bytes; nothing here is shared between threads.
Shaper :: struct {
	fonts:    ^Font_Set,
	kb:       rawptr, // ^Kb_State: one kbts context per font, and the allocator they call back into
	kb_faces:  [MAX_FACES]rawptr, // ^kbts.Font, parsed by shaper_create from fonts.faces[i].data
	allocator: mem.Allocator,
}

// ---------------------------------------------------------------------------
// Lines. Pure procedures over a run; sizes are pixels (the caller picks logical
// or physical).
// ---------------------------------------------------------------------------

Line :: struct {
	first_glyph: int,
	end_glyph:   int,
	start_byte:  int,
	end_byte:    int,
	width:       f32,
}

Line_Metrics :: struct {
	ascent:      f32,
	descent:     f32,
	line_height: f32,
}

// A position in a string, counted in UTF-8 bytes: not a codepoint, a
// cluster, or a glyph.
Byte_Offset :: distinct u32

// The bytes from `first` up to, and not including, `end`. Empty when they are
// equal.
Byte_Range :: struct {
	first, end: Byte_Offset,
}

// One cluster of a line as it is drawn (see cluster_cells): the source bytes
// it holds, and the advance its glyphs take, from x0 to x1, measured from the
// pen of the line's first glyph. x0 <= x1. A cell is as wide as the advances
// of its glyphs and no wider, so a mark drawn over its base widens nothing.
Cluster_Cell :: struct {
	bytes:  Byte_Range,
	x0, x1: f32,
}

// ---------------------------------------------------------------------------
// The main-thread system: shape cache, glyph cache, atlas, rasterizer.
// ---------------------------------------------------------------------------

Raster_Mode :: enum u8 {
	Coverage, // exact physical size, quarter-pixel horizontal phase: chrome text
	Sdf, // one reference size for all scales: world-space text (graph labels)
	Color, // RGBA: color glyphs
}

// The glyph cache key. Coverage glyphs quantize their physical size to 1/4 px
// and their pen x to one of four phases; SDF glyphs ignore both (size_q4 = 0,
// subpx = 0), so a continuous zoom never creates a new key.
Glyph_Key :: struct {
	face:    Face_Index,
	id:      u32,
	size_q4: u16,
	subpx:   u8,
	mode:    Raster_Mode,
}

Atlas_Slot :: struct {
	atlas:  draw.Atlas_Kind,
	page:   draw.Page_Index,
	uv:     [4]f32, // normalized u0, v0, u1, v1
	size:   [2]f32, // bitmap size: physical px (Coverage, Color) or em (Sdf)
	offset: [2]f32, // bearing from the pen position, same units as size
}

Glyph_Status :: enum u8 {
	Ready,
	Empty, // nothing to draw (spaces)
	// Not drawn this frame, and will be on a later one: either this frame's
	// raster budget is spent, or the glyph found no room on a page or in its
	// atlas's glyph table, and the next frame evicts to make some. The frame asks
	// for another frame.
	Deferred,
	// Not drawn this frame, and the frame asks for no other frame for it: the
	// glyph's bitmap is larger than an atlas page, or it found no room while
	// every page of its atlas is in use by this frame and no frame has drawn all
	// of that atlas's glyphs since it was last empty. Then one frame's text most
	// likely needs more than the whole atlas or its table, and a window does not
	// spin on it. Nothing reports the glyph. The next frame that runs still
	// evicts, so text that fits is drawn again whatever came before.
	Failed,
}

Raster_Backend :: enum u8 {
	Portable, // stb_truetype; the only choice headless and on Linux
	Native, // DirectWrite or Core Text where implemented, else Portable
}

System_Desc :: struct {
	raster:          Raster_Backend,
	mono_page_size:  i32, // 0 = 2048
	mono_pages_max:  int, // 0 = 8   (32 MiB of R8 at most)
	color_page_size: i32, // 0 = 1024; a picture level is at most this less 2 on a side
	color_pages_max: int, // 0 = 2; color glyphs and pictures share these pages
	raster_budget:   int, // new rasterizations per frame; 0 = 256
	shape_cache_max: int, // cached runs per generation; 0 = 16_384
	shape_cache_mib: int, // storage per generation, reserved up front; 0 = 64
	sdf_ref_px:      int, // SDF rasterization size; 0 = 48
	// Pictures alive at once: the size of the picture table, which system_init
	// allocates. 0 = 1_024; at most MAX_PICTURES.
	pictures_max:    int,
	// Texels a frame may copy into the Color atlas for pictures, counted
	// before each copy. A picture asked for after the budget is spent is
	// Deferred, so the frame asks for another. One copy may pass the budget,
	// so any picture can be drawn. 0 = 4_194_304 (16 MiB of RGBA8).
	picture_budget_texels: int,
}

// Two generations of shaped runs. The key is (string hash, string length,
// font). An entry also keeps its source text and a hit compares it, so two
// strings that collide on the hash can never be handed each other's run: the
// newcomer is shaped and takes the entry. Size never enters the key.
//
// Each generation owns one arena, and entries live in it: the maps hold
// pointers, so a returned ^Shaped_Run does not move when a map grows. A lookup
// that hits the previous generation copies the entry (text, glyphs, breaks)
// into the current arena. end_frame frees the previous arena whole and swaps.
// Nothing is freed piecemeal.
//
// Lifetime rule: a ^Shaped_Run from shape_cached is valid until the end_frame
// of the frame that asked for it, and must not be kept longer. The text system
// is shared by every window and each window's frame ends a generation, so a
// longer promise would not hold with two windows. Frames run one after another
// on the main thread, so within its own frame a run cannot disappear.
Shape_Entry :: struct {
	text: string, // the source string, in this generation's arena
	run:  Shaped_Run,
}

Shape_Cache :: struct {
	current:  map[Shape_Key]^Shape_Entry,
	previous: map[Shape_Key]^Shape_Entry,
	arenas:   [2]mem.Allocator, // one per generation, freed whole
	max:      int,
}

Shape_Key :: struct {
	hash: u64,
	len:  u32,
	font: Font,
}

// Fixed-capacity open-addressing table of one atlas's glyphs. Every entry
// points at pixels on a page of that atlas: resetting a page removes its
// entries, so a lookup never checks whether its pixels are still there, and a
// hit writes nothing to the table.
Glyph_Cache :: struct {
	keys:  []Glyph_Key,
	slots: []Atlas_Slot,
	used:  []bool,
	count: int,
}

// The rasterizer port. A tagged union, dispatched with a switch: no vtables.
// Later variants: Dwrite_Rasterizer (raster_dwrite_windows.odin) and
// Core_Text_Rasterizer (raster_coretext_darwin.odin).
Rasterizer :: union {
	Stb_Rasterizer,
}

Stb_Rasterizer :: struct {
	infos:   [MAX_FACES]stbtt.fontinfo, // one per face of the Font_Set, set up by system_init
	scratch: []u8, // the last bitmap; reserved by system_init for the largest bitmap any atlas takes
}

// What a rasterizer returns for one glyph, with a Ready status. Pixels live in
// scratch memory until the atlas copies them.
Raster_Bitmap :: struct {
	size:   [2]i32,
	offset: [2]f32,
	pixels: []u8,
	format: draw.Atlas_Kind,
}

System :: struct {
	fonts:        ^Font_Set,
	desc:         System_Desc,
	shaper:       Shaper,
	shapes:       Shape_Cache,
	mono:         Atlas,
	color:        Atlas,
	raster:       Rasterizer,
	frame:        u64,
	raster_spent: int,
	picture_spent: int, // texels copied for pictures this frame (System_Desc.picture_budget_texels)
	generation:   u64, // bumps when begin_frame resets pages; flush_uploads copies it into draw.List.atlas_generation
	unmakeable:   Unmakeable_Glyphs, // what prepare_sdf_glyphs found it cannot make
}

// The allocation rule of text: a System takes memory from `allocator` here and
// never again, and never from context.allocator. The memory that grows with use
// (the shaper's pools, the shape cache generations, the atlas pages, the raster
// scratch) is address space reserved here for the limits in desc and committed
// as it fills, so atlas pages are committed as they are added. One allocation
// escapes the rule: stb_truetype calls the C library's malloc while it
// rasterizes a glyph. Odgx cannot route that call, and a tracking allocator
// cannot see it. The levels of a picture are not the system's memory: the
// application makes them in an allocator of its choice, picture_create takes
// them, and the system frees them with that allocator.
//
// On an error the system holds nothing and system_destroy is still safe to call.
system_init :: proc(s: ^System, fonts: ^Font_Set, desc := System_Desc{}, allocator := context.allocator) -> Error {
	d := desc
	if d.mono_page_size == 0 {d.mono_page_size = 2048}
	if d.mono_pages_max == 0 {d.mono_pages_max = 8}
	if d.color_page_size == 0 {d.color_page_size = 1024}
	if d.color_pages_max == 0 {d.color_pages_max = 2}
	if d.raster_budget == 0 {d.raster_budget = 256}
	if d.shape_cache_max == 0 {d.shape_cache_max = 16_384}
	if d.shape_cache_mib == 0 {d.shape_cache_mib = 64}
	if d.sdf_ref_px == 0 {d.sdf_ref_px = 48}
	if d.pictures_max == 0 {d.pictures_max = 1_024}
	if d.picture_budget_texels == 0 {d.picture_budget_texels = 4_194_304}
	assert(d.mono_page_size > 2 && d.color_page_size > 2, "an atlas page holds at least one texel and its padding")
	assert(d.mono_pages_max <= MAX_PAGES && d.color_pages_max <= MAX_PAGES, "an atlas holds at most MAX_PAGES pages")
	assert(d.pictures_max > 0 && d.pictures_max <= MAX_PICTURES, "a system holds at most MAX_PICTURES pictures")

	s^ = {fonts = fonts, desc = d}
	s.shaper = shaper_create(fonts, allocator)
	s.raster = Stb_Rasterizer{}
	err := Error.None if s.shaper.kb != nil else .Out_Of_Memory
	if err == .None {
		largest_bitmap := max(atlas_bitmap_bytes(.Mono, d.mono_page_size), atlas_bitmap_bytes(.Color, d.color_page_size))
		err = stb_init(&s.raster.(Stb_Rasterizer), fonts, largest_bitmap)
	}
	if err == .None {err = shape_cache_init(&s.shapes, d.shape_cache_max, uint(d.shape_cache_mib) << 20, allocator)}
	if err == .None {err = atlas_init(&s.mono, .Mono, d.mono_page_size, d.mono_pages_max, allocator)}
	if err == .None {err = atlas_init(&s.color, .Color, d.color_page_size, d.color_pages_max, allocator)}
	if err == .None {err = picture_table_init(&s.color.pictures, d.pictures_max, allocator)}
	if err != .None {system_destroy(s)}
	return err
}

system_destroy :: proc(s: ^System) {
	allocator := s.shaper.allocator
	atlas_destroy(&s.mono, allocator)
	atlas_destroy(&s.color, allocator)
	shape_cache_destroy(&s.shapes, allocator)
	switch &raster in s.raster {
	case Stb_Rasterizer:
		stb_destroy(&raster)
	}
	shaper_destroy(&s.shaper)
	s^ = {}
}

// Starts one window's frame. The system is shared by every window, so it
// counts frames itself: s.frame += 1. Resets the raster and picture budgets,
// and acts on how the previous frame left each atlas's glyphs and pictures out
// (atlas_settle). Eviction
// happens only here, never mid-frame, so instances already
// emitted this frame never point at a reset page. A page evicted while another
// window still shows its glyphs is harmless: that window's next frame misses,
// re-rasterizes, and its new UVs change its hash, so it presents.
begin_frame :: proc(s: ^System) {
	s.frame += 1
	s.raster_spent = 0
	s.picture_spent = 0
	for atlas in ([2]^Atlas{&s.mono, &s.color}) {
		if atlas_settle(atlas, s.frame - 1) {s.generation += 1}
	}
}

// Ends one window's frame: frees the previous shape-cache generation and swaps.
// With several windows a string can leave the cache sooner than two of its own
// window's frames; the cost is a reshape, never a wrong result, because no run
// pointer outlives the frame that asked for it.
end_frame :: proc(s: ^System) {
	shape_cache_swap(&s.shapes)
}

// The metrics of `font`'s primary face at size_px: line_height is ascent plus
// descent plus the face's line gap. A font with no face (Icons before the
// application adds one) measures zero.
line_metrics :: proc(s: ^System, font: Font, size_px: f32) -> Line_Metrics {
	if s.fonts.stack_len[font] == 0 {return {}}
	face := &s.fonts.faces[s.fonts.stacks[font][0]]
	px_per_unit := size_px / face.units_per_em
	return {
		ascent = face.ascent * px_per_unit,
		descent = face.descent * px_per_unit,
		line_height = (face.ascent + face.descent + face.line_gap) * px_per_unit,
	}
}

