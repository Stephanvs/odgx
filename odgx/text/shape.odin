package text

import "base:runtime"
import "core:c"
import "core:hash/xxhash"
import "core:mem"
import "core:mem/virtual"
import "core:unicode"
import "core:unicode/utf8"
import kbts "vendor:kb_text_shape"
import stbtt "vendor:stb/truetype"

// What Shaper.kb points at. kbts keeps a pointer to the Odin allocator it calls
// back into, so the allocator lives here, at an address that never moves, and
// not in the Shaper, which is returned by value.
//
// One kbts context per logical font, each holding that font's whole stack. A
// stack is pushed once, on the font's first shape, and never popped: the
// Font_Set does not change once it is shared, and kbts_ShapePopFont in the
// bundled kb_text_shape corrupts the context (it reads the font block list's
// sentinel field address as a block).
@(private)
Kb_State :: struct {
	allocator: runtime.Allocator,
	contexts:  [Font]^kbts.shape_context,
	fonts:     [MAX_FACES]kbts.font, // Shaper.kb_faces[i] points here once face i parsed
	tried:     [MAX_FACES]bool, // parsing face i was attempted: a face that fails is not retried
}

shaper_create :: proc(fonts: ^Font_Set, allocator := context.allocator) -> Shaper {
	s := Shaper {
		fonts     = fonts,
		scratch   = make([dynamic]Glyph, allocator),
		allocator = allocator,
	}
	state := new(Kb_State, allocator)
	if state == nil {return s}
	state.allocator = allocator
	s.kb = state
	return s
}

shaper_destroy :: proc(s: ^Shaper) {
	if state := (^Kb_State)(s.kb); state != nil {
		for font, i in s.kb_faces {
			if font != nil {kbts.FreeFont(&state.fonts[i])}
		}
		for ctx in state.contexts {
			if ctx != nil {kbts.DestroyShapeContext(ctx)}
		}
		free(state, s.allocator)
	}
	delete(s.scratch)
	s^ = {}
}

shaped_run_destroy :: proc(r: ^Shaped_Run) {
	delete(r.glyphs, r.allocator)
	delete(r.breaks, r.allocator)
	r^ = {}
}

// How a logical font turns codepoints into glyphs.
@(private = "file")
Shaping :: enum u8 {
	// kbts: GSUB, GPOS, bidi, fallback per cluster. For text.
	Open_Type,
	// One glyph per codepoint from the cmap, at its hmtx advance, from the first
	// face that maps it. Icon fonts promise one codepoint per icon, so they need
	// nothing more, and the bundled kbts crashes building its tables for Lucide's
	// GSUB (one ligature lookup that spells out every icon name).
	Codepoint_Map,
}

@(private = "file", rodata)
FONT_SHAPING := [Font]Shaping {
	.Ui          = .Open_Type,
	.Ui_Semibold = .Open_Type,
	.Mono        = .Open_Type,
	.Icons       = .Codepoint_Map,
}

// Shapes `str` with `font`'s face stack. The result owns its memory (allocator)
// and does not reference `str`, so a stack buffer is a fine input. A stack with
// no usable face gives a run with no glyphs.
shape :: proc(s: ^Shaper, str: string, font: Font, allocator := context.allocator) -> Shaped_Run {
	run := Shaped_Run {
		byte_len  = len(str),
		allocator = allocator,
	}
	run.breaks = line_breaks(str, allocator)
	if len(str) == 0 || s.fonts.stack_len[font] == 0 {return run}

	clear(&s.scratch)
	switch FONT_SHAPING[font] {
	case .Open_Type:
		shape_open_type(s, str, font)
	case .Codepoint_Map:
		shape_codepoint_map(s, str, font)
	}

	run.glyphs = make([]Glyph, len(s.scratch), allocator)
	copy(run.glyphs, s.scratch[:])
	used: bit_set[0 ..< MAX_FACES]
	for g in run.glyphs {
		run.width_em += g.advance_em
		used += {int(g.face)}
	}
	for i in used {
		face := &s.fonts.faces[i]
		run.ascent_em = max(run.ascent_em, face.ascent / face.units_per_em)
		run.descent_em = max(run.descent_em, face.descent / face.units_per_em)
	}
	return run
}

@(private = "file")
shape_open_type :: proc(s: ^Shaper, str: string, font: Font) {
	ctx := shaper_context(s, font)
	if ctx == nil {return}
	kbts.ShapeBegin(ctx, .DONT_KNOW, .DONT_KNOW)
	kbts.ShapeUtf8WithUserId(ctx, str, 0, .SOURCE_INDEX)
	kbts.ShapeEnd(ctx)

	primary := s.fonts.stacks[font][0]
	pen_em: f32
	for {
		kb_run := kbts.ShapeRun(ctx) or_break
		face := shaper_face_of(s, kb_run.Font, primary)
		units := s.fonts.faces[face].units_per_em
		for {
			g := kbts.GlyphIteratorNext(&kb_run.Glyphs) or_break
			source: kbts.shape_codepoint
			_ = kbts.ShapeGetShapeCodepoint(ctx, g.UserIdOrCodepointIndex, &source)
			flags := glyph_flags(source.Codepoint)
			// A line break is drawn as nothing, so it takes no room either.
			advance := 0 if .Line_Break in flags else f32(g.AdvanceX) / units
			append(
				&s.scratch,
				Glyph {
					id = u32(g.Id),
					face = face,
					flags = flags,
					cluster = u32(source.UserId),
					x_em = pen_em + f32(g.OffsetX) / units,
					y_em = f32(-g.OffsetY) / units,
					advance_em = advance,
				},
			)
			pen_em += advance
		}
	}
}

@(private = "file")
shape_codepoint_map :: proc(s: ^Shaper, str: string, font: Font) {
	stack := s.fonts.stacks[font][:s.fonts.stack_len[font]]
	infos: [MAX_STACK]stbtt.fontinfo
	for face, i in stack {
		data := s.fonts.faces[face].data
		stbtt.InitFont(&infos[i], raw_data(data), stbtt.GetFontOffsetForIndex(raw_data(data), c.int(s.fonts.faces[face].index)))
	}
	pen_em: f32
	for codepoint, offset in str {
		chosen, id := 0, c.int(0)
		for i in 0 ..< len(stack) {
			if id = stbtt.FindGlyphIndex(&infos[i], codepoint); id != 0 {
				chosen = i
				break
			}
		}
		advance, bearing: c.int
		stbtt.GetGlyphHMetrics(&infos[chosen], id, &advance, &bearing)
		flags := glyph_flags(codepoint)
		advance_em := 0 if .Line_Break in flags else f32(advance) / s.fonts.faces[stack[chosen]].units_per_em
		append(
			&s.scratch,
			Glyph{id = u32(id), face = stack[chosen], flags = flags, cluster = u32(offset), x_em = pen_em, advance_em = advance_em},
		)
		pen_em += advance_em
	}
}

// The context that shapes with `font`'s stack, created on the font's first
// shape. Nil when no face of the stack parses, or memory runs out.
@(private = "file")
shaper_context :: proc(s: ^Shaper, font: Font) -> ^kbts.shape_context {
	state := (^Kb_State)(s.kb)
	if state == nil {return nil}
	if state.contexts[font] != nil {return state.contexts[font]}
	ctx := kbts.CreateShapeContext(kbts.AllocatorFromOdinAllocator(&state.allocator))
	if ctx == nil {return nil}
	// kbts tries the font pushed last first, so the stack goes in back to front.
	pushed := 0
	stack := s.fonts.stacks[font][:s.fonts.stack_len[font]]
	#reverse for face in stack {
		if kb_font := shaper_kb_font(s, face); kb_font != nil && kbts.ShapePushFont(ctx, kb_font) != nil {
			pushed += 1
		}
	}
	if pushed == 0 {
		kbts.DestroyShapeContext(ctx)
		return nil
	}
	state.contexts[font] = ctx
	return ctx
}

// Parses face `index` for this shaper the first time a stack needs it. Nil when
// the face cannot be parsed or memory runs out; the stack then skips it.
@(private = "file")
shaper_kb_font :: proc(s: ^Shaper, index: Face_Index) -> ^kbts.font {
	state := (^Kb_State)(s.kb)
	if s.kb_faces[index] != nil || state.tried[index] {return (^kbts.font)(s.kb_faces[index])}
	state.tried[index] = true
	face := &s.fonts.faces[index]
	font := kbts.FontFromMemory(face.data, c.int(face.index), kbts.AllocatorFromOdinAllocator(&state.allocator))
	if !kbts.FontIsValid(&font) {
		kbts.FreeFont(&font)
		return nil
	}
	state.fonts[index] = font
	s.kb_faces[index] = &state.fonts[index]
	return &state.fonts[index]
}

// The face kbts shaped a run with. A run no face covers reports no font; its
// glyphs are the primary face's .notdef.
@(private = "file")
shaper_face_of :: proc(s: ^Shaper, font: ^kbts.font, primary: Face_Index) -> Face_Index {
	for kb_font, i in s.kb_faces {
		if kb_font != nil && kb_font == font {return Face_Index(i)}
	}
	return primary
}

@(private = "file")
glyph_flags :: proc(codepoint: rune) -> Glyph_Flags {
	switch codepoint {
	case '\n', '\v', '\f', '\r', 0x85, 0x2028, 0x2029:
		return {.Whitespace, .Line_Break}
	}
	return {.Whitespace} if unicode.is_white_space(codepoint) else {}
}

// The UAX #14 line-break opportunities strictly inside `str`, as byte offsets.
// A run always ends a line at its end, so that offset is not listed. The
// segmentation runs twice, once to count and once to fill, so nothing but the
// result is allocated.
@(private = "file")
line_breaks :: proc(str: string, allocator: mem.Allocator) -> []u32 {
	breaks := make([]u32, line_breaks_scan(str, nil), allocator)
	line_breaks_scan(str, breaks)
	return breaks
}

// Writes the opportunities into `out` when it is not nil, and counts them.
@(private = "file")
line_breaks_scan :: proc(str: string, out: []u32) -> (count: int) {
	state: kbts.break_state
	kbts.BreakBegin(&state, .DONT_KNOW, .NORMAL, {})
	last: u32
	offset := 0
	for offset < len(str) {
		codepoint, size := utf8.decode_rune_in_string(str[offset:])
		offset += size
		kbts.BreakAddCodepoint(&state, codepoint, c.int(size), b32(offset == len(str)))
		for {
			found := kbts.Break(&state) or_break
			position := u32(found.Position)
			if found.Flags & kbts.BREAK_FLAG_LINE == {} || position == 0 || int(position) >= len(str) || position <= last {continue}
			if out != nil {out[count] = position}
			count += 1
			last = position
		}
	}
	return count
}

// ---------------------------------------------------------------------------
// The shape cache: two generations, each in its own arena.
// ---------------------------------------------------------------------------

@(private)
shape_cache_init :: proc(cache: ^Shape_Cache, max: int, allocator: mem.Allocator) -> Error {
	cache.max = max
	for &arena_allocator in cache.arenas {
		arena := new(virtual.Arena, allocator)
		if arena == nil || virtual.arena_init_growing(arena) != nil {return .Out_Of_Memory}
		arena_allocator = virtual.arena_allocator(arena)
	}
	if make_map_err(&cache.current, max, allocator) != nil {return .Out_Of_Memory}
	if make_map_err(&cache.previous, max, allocator) != nil {return .Out_Of_Memory}
	return .None
}

@(private = "file")
make_map_err :: proc(m: ^map[Shape_Key]^Shape_Entry, capacity: int, allocator: mem.Allocator) -> mem.Allocator_Error {
	err: mem.Allocator_Error
	m^, err = make(map[Shape_Key]^Shape_Entry, capacity, allocator)
	return err
}

@(private)
shape_cache_destroy :: proc(cache: ^Shape_Cache, allocator: mem.Allocator) {
	for arena_allocator in cache.arenas {
		if arena := (^virtual.Arena)(arena_allocator.data); arena != nil {
			virtual.arena_destroy(arena)
			free(arena, allocator)
		}
	}
	delete(cache.current)
	delete(cache.previous)
	cache^ = {}
}

// Frees the previous generation whole and makes the current one previous.
@(private)
shape_cache_swap :: proc(cache: ^Shape_Cache) {
	free_all(cache.arenas[1])
	clear(&cache.previous)
	cache.current, cache.previous = cache.previous, cache.current
	cache.arenas[0], cache.arenas[1] = cache.arenas[1], cache.arenas[0]
}

// The cached run for (str, font), shaped on a miss with the main-thread shaper.
// Valid until this frame's end_frame; do not keep it. Nil only when the
// system is out of memory.
shape_cached :: proc(s: ^System, str: string, font: Font) -> ^Shaped_Run {
	cache := &s.shapes
	// xxhash asserts on the nil data pointer of an empty string.
	hash := xxhash.XXH3_64_default(transmute([]u8)str) if len(str) > 0 else 0
	key := Shape_Key{hash, u32(len(str)), font}
	if entry, hit := cache.current[key]; hit && entry.text == str {
		return &entry.run
	}

	arena := cache.arenas[0]
	entry := new(Shape_Entry, arena)
	if entry == nil {return nil}
	if previous, hit := cache.previous[key]; hit && previous.text == str {
		entry^ = {
			text = clone_string(previous.text, arena),
			run = previous.run,
		}
		entry.run.glyphs = clone_slice(previous.run.glyphs, arena)
		entry.run.breaks = clone_slice(previous.run.breaks, arena)
		entry.run.allocator = arena
	} else {
		entry^ = {
			text = clone_string(str, arena),
			run = shape(&s.shaper, str, font, arena),
		}
	}
	// At the limit the run is still returned, and it lives as long as a cached
	// one; it is only not found again.
	if key in cache.current || len(cache.current) < cache.max {cache.current[key] = entry}
	return &entry.run
}

@(private = "file")
clone_string :: proc(str: string, allocator: mem.Allocator) -> string {
	bytes := make([]u8, len(str), allocator)
	copy(bytes, str)
	return string(bytes)
}

@(private = "file")
clone_slice :: proc(items: []$T, allocator: mem.Allocator) -> []T {
	out := make([]T, len(items), allocator)
	copy(out, items)
	return out
}
