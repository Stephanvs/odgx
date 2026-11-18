// Package text turns strings into positioned glyphs and glyphs into atlas pixels.
//
//   Shaping      vendor:kb_text_shape on every OS: OpenType GSUB/GPOS, bidi,
//                line-break opportunities, and fallback through each logical
//                font's stack of faces. One shaper everywhere means identical
//                layout on every OS and in headless tests.
//   Rasterizing  behind the Rasterizer port. stb_truetype everywhere: coverage
//                masks with quarter-pixel horizontal phases, and signed distance
//                fields for world-space text. DirectWrite (Windows) and Core Text
//                (macOS) are later implementations of the same port, adopted per
//                OS only if a side-by-side capture shows crisper text.
//   Atlas        R8 pages (coverage and SDF) and RGBA8 pages (color), packed with
//                a skyline packer, evicted a whole page at a time, least recently
//                used first. Each page keeps a CPU copy, so a lost GPU device
//                re-uploads instead of re-rasterizing.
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
//   shape.odin                  Shaper over kb_text_shape, break opportunities, shape cache
//   lines.odin                  wrap, measure, caret and hit positions (pure)
//   glyph_cache.odin            Glyph_Key table, per-frame raster budget
//   atlas.odin                  pages, skyline packer, eviction, uploads
//   raster_stb.odin             portable rasterizer: coverage and SDF
//   raster_dwrite_windows.odin  later: IDWriteGlyphRunAnalysis over in-memory font files
//   raster_coretext_darwin.odin later: CTFontDrawGlyphs into a CGBitmapContext
//   fonts/                      IBM Plex Sans (UI), Lilex (code), and their licenses
package text

import "core:mem"
import "trellis:draw"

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
	ascent:       f32, // font units
	descent:      f32,
	line_gap:     f32,
	source:       string, // file name, for diagnostics
}

MAX_FACES :: 32
MAX_STACK :: 8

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

// Loads the embedded fonts and memory-maps the OS fallback faces (CJK, symbols,
// emoji outlines) up front. Mapping costs no reads; pages load when a glyph is
// first shaped. Afterwards the set never changes, which is what makes sharing it
// across threads safe without a lock. Fails only when an embedded font is corrupt.
font_set_load_default :: proc(fs: ^Font_Set, allocator := context.allocator) -> Error {
	// for each embedded font (#load("fonts/...")): add_face, append to its stack
	// for each path in system_fallback_paths(ODIN_OS): virtual.map_file_from_path
	//     ok  -> add_face, append to the Ui and Mono stacks
	//     err -> append(&fs.missing, path)
	unimplemented()
}

// Adds an application font in front of the fallbacks of `font`. Call before the
// set is shared with any thread.
font_set_add_face :: proc(fs: ^Font_Set, font: Font, data: []u8, index := 0) -> Error {
	unimplemented()
}

font_set_destroy :: proc(fs: ^Font_Set) {
	unimplemented()
}

// ---------------------------------------------------------------------------
// Shaping. Positions are in em units (font size 1): a run is shaped once and
// drawn at any size, scale, or zoom without reshaping.
// ---------------------------------------------------------------------------

Glyph :: struct {
	id:         u32, // glyph index within `face`
	face:       Face_Index,
	cluster:    u32, // byte offset in the source string where this glyph's cluster starts
	x_em:       f32, // pen position from the start of the run
	y_em:       f32, // vertical offset (marks)
	advance_em: f32,
}

Shaped_Run :: struct {
	glyphs:     []Glyph,
	breaks:     []u32, // byte offsets where a line may break (UAX #14), ascending
	byte_len:   int, // length of the source string
	width_em:   f32,
	ascent_em:  f32, // maximum over the faces used
	descent_em: f32,
	allocator:  mem.Allocator,
}

shaped_run_destroy :: proc(r: ^Shaped_Run) {
	unimplemented()
}

// Per-thread shaping state. kb_text_shape parses each face once per shaper from
// the shared, immutable bytes; nothing here is shared between threads.
Shaper :: struct {
	fonts:    ^Font_Set,
	kb:       rawptr, // ^kbts.Shape_Context
	kb_faces: [MAX_FACES]rawptr, // ^kbts.Font, parsed lazily from fonts.faces[i].data
	scratch:  [dynamic]Glyph,
	allocator: mem.Allocator,
}

shaper_create :: proc(fonts: ^Font_Set, allocator := context.allocator) -> Shaper {
	unimplemented()
}

shaper_destroy :: proc(s: ^Shaper) {
	unimplemented()
}

// Shapes `str` with `font`'s face stack. The result owns its memory (allocator)
// and does not reference `str`, so a stack buffer is a fine input.
shape :: proc(s: ^Shaper, str: string, font: Font, allocator := context.allocator) -> Shaped_Run {
	// kbts.ShapeBegin(ctx, .DONT_KNOW, .DONT_KNOW); push the stack's faces in order
	// kbts.ShapeUtf8(ctx, str, .CODEPOINT_INDEX); kbts.ShapeEnd(ctx)
	// for each run, for each glyph: record id, face, cluster, pen x in em
	// segmentation pass: record break opportunities into `breaks`
	unimplemented()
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

// Greedy wrap at break opportunities. A single word wider than max_width gets
// its own line and overflows; the caller clips or truncates it.
wrap :: proc(run: ^Shaped_Run, size_px, max_width: f32, lines: ^[dynamic]Line) {
	unimplemented()
}

measure :: proc(run: ^Shaped_Run, size_px: f32) -> [2]f32 {
	unimplemented()
}

caret_x :: proc(run: ^Shaped_Run, size_px: f32, byte_offset: int) -> f32 {
	unimplemented()
}

// The nearest cluster boundary to x, as a byte offset.
hit_byte :: proc(run: ^Shaped_Run, size_px: f32, x: f32) -> int {
	unimplemented()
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
	page:   u16,
	uv:     [4]f32, // normalized u0, v0, u1, v1
	size:   [2]f32, // bitmap size: physical px (Coverage, Color) or em (Sdf)
	offset: [2]f32, // bearing from the pen position, same units as size
}

Glyph_Status :: enum u8 {
	Ready,
	Empty, // nothing to draw (spaces)
	// Not drawn this frame, and will be on the next: either this frame's raster
	// budget is spent, or the atlas is full and a page this frame has not used
	// will be evicted before the next one. The frame asks for another frame.
	Deferred,
	// Cannot be drawn: every atlas page is already in use by this very frame, so
	// one frame's text needs more than the whole atlas. Not retried, so a window
	// never spins on it; the frame trace names the limit to raise.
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
	color_page_size: i32, // 0 = 1024
	color_pages_max: int, // 0 = 2
	raster_budget:   int, // new rasterizations per frame; 0 = 256
	shape_cache_max: int, // cached runs per generation; 0 = 16_384
	sdf_ref_px:      int, // SDF rasterization size; 0 = 48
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

// Fixed-capacity open-addressing table. An entry is valid only while its
// page's generation matches, so a page reset invalidates its glyphs lazily.
Glyph_Cache :: struct {
	keys:    []Glyph_Key,
	slots:   []Atlas_Slot,
	gens:    []u32,
	used:    []bool,
	count:   int,
}

// The rasterizer port. A tagged union, dispatched with a switch: no vtables.
// Later variants: Dwrite_Rasterizer (raster_dwrite_windows.odin) and
// Core_Text_Rasterizer (raster_coretext_darwin.odin).
Rasterizer :: union {
	Stb_Rasterizer,
}

Stb_Rasterizer :: struct {
	infos: [MAX_FACES]rawptr, // ^stbtt.fontinfo, initialized lazily per face
}

// What a rasterizer returns for one glyph. Pixels live in scratch memory until
// the atlas copies them.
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
	glyphs:       Glyph_Cache,
	mono:         Atlas,
	color:        Atlas,
	raster:       Rasterizer,
	frame:        u64,
	raster_spent: int,
	generation:   u64, // bumps when any page resets
}

system_init :: proc(s: ^System, fonts: ^Font_Set, desc := System_Desc{}, allocator := context.allocator) -> Error {
	unimplemented()
}

system_destroy :: proc(s: ^System) {
	unimplemented()
}

// Starts one window's frame. The system is shared by every window, so it
// counts frames itself: s.frame += 1. Resets the raster budget and, if an
// earlier frame ran out of atlas space, evicts the least recently used page not
// touched by the previous frame. Eviction happens only here, never mid-frame, so instances
// already emitted this frame never point at a reset page. A page evicted while
// another window still shows its glyphs is harmless: that window's next frame
// misses, re-rasterizes, and its new UVs change its hash, so it presents.
begin_frame :: proc(s: ^System) {
	unimplemented()
}

// Ends one window's frame: frees the previous shape-cache generation and swaps.
// With several windows a string can leave the cache sooner than two of its own
// window's frames; the cost is a reshape, never a wrong result, because no run
// pointer outlives the frame that asked for it.
end_frame :: proc(s: ^System) {
	unimplemented()
}

// The cached run for (str, font), shaped on a miss with the main-thread shaper.
// Valid until this frame's end_frame; do not keep it.
shape_cached :: proc(s: ^System, str: string, font: Font) -> ^Shaped_Run {
	unimplemented()
}

line_metrics :: proc(s: ^System, font: Font, size_px: f32) -> Line_Metrics {
	unimplemented()
}

// Quantizes a glyph placement into a cache key and the pen x to draw at.
// Coverage: size to 1/4 px, pen x floored to a pixel plus one of four phases.
glyph_key_for :: proc(g: Glyph, physical_size, pen_x: f32, mode: Raster_Mode) -> (key: Glyph_Key, draw_x: f32) {
	unimplemented()
}

// The atlas slot for `key`, rasterizing and packing it on a miss.
glyph :: proc(s: ^System, key: Glyph_Key) -> (Atlas_Slot, Glyph_Status) {
	// if hit and gens[i] == page generation: touch page.last_used = s.frame; return Ready
	// if s.raster_spent == s.desc.raster_budget: return Deferred
	// bitmap := rasterize(&s.raster, key)   (switch on the union)
	// page, origin, ok := atlas_alloc(atlas_for(key.mode), bitmap.size + 1 px padding)
	// !ok -> if some page has last_used < s.frame: atlas.pressure = true (begin_frame
	//        evicts it before the next frame) and return Deferred.
	//        Otherwise this frame alone fills the atlas: return Failed.
	// copy bitmap into page.pixels, widen page.dirty, insert entry, return Ready
	unimplemented()
}

// Appends one Texture_Upload per dirty page rectangle, then marks pages clean.
flush_uploads :: proc(s: ^System, list: ^draw.List) {
	unimplemented()
}

// Device loss: every page becomes fully dirty and re-uploads from its CPU copy.
atlas_mark_all_dirty :: proc(s: ^System) {
	unimplemented()
}
