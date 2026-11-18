package text

import "base:runtime"
import "core:c"
import "core:hash/xxhash"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:unicode"
import "core:unicode/utf8"
import kbts "vendor:kb_text_shape"
import stbtt "vendor:stb/truetype"

// What Shaper.kb points at. It is allocated once and never moves, because kbts
// keeps pointers to the Odin allocators it calls back into.
//
// One kbts context per logical font that shapes with OpenType, each holding that
// font's whole stack. Every context is placed, and its stack pushed, when the
// shaper is created, and never popped: the Font_Set does not change once it is
// shared, and kbts_ShapePopFont in the bundled kb_text_shape corrupts the
// context (it reads the font block list's sentinel field address as a block).
@(private)
Kb_State :: struct {
	allocator: runtime.Allocator, // the faces kbts parses, freed by shaper_destroy
	contexts:  [Font]^kbts.shape_context, // nil when the font shapes another way or no face parses
	pools:     [Font]Kb_Pool,
	fonts:     [MAX_FACES]kbts.font, // Shaper.kb_faces[i] points here once face i parsed
}

// The memory one context shapes in: an address range reserved when the shaper
// is created and committed as kbts asks for it. kbts frees nothing until its
// context is destroyed and reuses its own blocks, so the pool only grows to the
// most one string has needed. A string that needs more than the pool fails, and
// the context is placed again from the start of the pool.
@(private)
Kb_Pool :: struct {
	arena:     virtual.Arena,
	allocator: runtime.Allocator,
}

// The address range reserved for each context's pool. One string of 20,000
// bytes needs about 5 MiB of kbts memory.
@(private)
SHAPER_POOL_RESERVE :: 256 << 20

// Creates the shaping state for `fonts`, which must hold every face it will
// ever have: each stack's faces are parsed and pushed here, and shaping
// allocates nothing from `allocator` afterwards. When memory runs out the
// shaper has kb == nil, shape reports .Out_Of_Memory for every string, and
// shaper_destroy is still safe.
shaper_create :: proc(fonts: ^Font_Set, allocator := context.allocator) -> Shaper {
	s := Shaper {
		fonts     = fonts,
		allocator = allocator,
	}
	state := new(Kb_State, allocator)
	if state == nil {return s}
	state.allocator = allocator
	s.kb = state
	for font in Font {
		if FONT_SHAPING[font] != .Open_Type || fonts.stack_len[font] == 0 {continue}
		parsed := true
		for face in fonts.stacks[font][:fonts.stack_len[font]] {parsed &&= shaper_parse_face(&s, face)}
		pool := &state.pools[font]
		if !parsed || virtual.arena_init_static(&pool.arena, SHAPER_POOL_RESERVE, 64 << 10) != nil || !shaper_place_context(&s, font) {
			shaper_destroy(&s)
			return s
		}
	}
	return s
}

shaper_destroy :: proc(s: ^Shaper) {
	if state := (^Kb_State)(s.kb); state != nil {
		for font, i in s.kb_faces {
			if font != nil {kbts.FreeFont(&state.fonts[i])}
		}
		for &pool in state.pools {
			if pool.arena.curr_block != nil {virtual.arena_destroy(&pool.arena)}
		}
		free(state, s.allocator)
	}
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
// and does not reference `str`, so a stack buffer is a fine input. The glyphs
// of a right to left paragraph come in visual order, so their clusters fall. A
// stack with no usable face gives a run with no glyphs. The error is
// .Out_Of_Memory when `allocator` fails, the string needs more than the
// shaper's pool, or the shaper ran out of memory when it was created; the run
// is then empty.
shape :: proc(s: ^Shaper, str: string, font: Font, allocator := context.allocator) -> (run: Shaped_Run, err: mem.Allocator_Error) #optional_allocator_error {
	run = Shaped_Run {
		byte_len  = len(str),
		allocator = allocator,
	}
	if s.kb == nil {return run, .Out_Of_Memory}
	run.breaks = line_breaks(str, allocator) or_return
	if len(str) == 0 || s.fonts.stack_len[font] == 0 {return run, nil}

	glyphs := make([dynamic]Glyph, allocator)
	switch FONT_SHAPING[font] {
	case .Open_Type:
		err = shape_open_type(s, str, font, &glyphs)
	case .Codepoint_Map:
		err = shape_codepoint_map(s, str, font, &glyphs)
	}
	if err != nil {
		delete(glyphs)
		delete(run.breaks, allocator)
		return {byte_len = len(str), allocator = allocator}, err
	}

	run.glyphs = glyphs[:]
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
	return run, nil
}

@(private = "file")
shape_open_type :: proc(s: ^Shaper, str: string, font: Font, glyphs: ^[dynamic]Glyph) -> mem.Allocator_Error {
	ctx := (^Kb_State)(s.kb).contexts[font]
	if ctx == nil {return nil}
	kbts.ShapeBegin(ctx, .DONT_KNOW, .DONT_KNOW)
	kbts.ShapeUtf8WithUserId(ctx, str, 0, .SOURCE_INDEX)
	kbts.ShapeEnd(ctx)

	primary := s.fonts.stacks[font][0]
	// kbts returns a paragraph's runs in logical order, and the glyphs of each
	// right to left run in visual order. A right to left paragraph that
	// fallback faces split into several runs goes in visual order as a whole:
	// each run is reversed into logical order as it arrives, and the paragraph
	// is reversed when it ends. Pens are added once the order is final.
	//
	// A paragraph ends after every hard line break. kbts flags the direction of
	// a paragraph only where it resolves one, which an empty or blank paragraph
	// never does, so such a paragraph would otherwise join the reversal of the
	// one before it. kbts never ends a run between a CR and its LF, so the pair
	// ends one paragraph, as it ends one line in wrap.
	paragraph := 0 // the first glyph of the paragraph being shaped
	right_to_left := false
	for {
		kb_run := kbts.ShapeRun(ctx) or_break
		broken := len(glyphs) > paragraph && .Line_Break in glyphs[len(glyphs) - 1].flags
		if broken || .PARAGRAPH_DIRECTION in kb_run.Flags {
			if right_to_left {slice.reverse(glyphs[paragraph:])}
			paragraph = len(glyphs)
			right_to_left = kb_run.ParagraphDirection == .KBTS_DIRECTION_RTL
		}
		face := shaper_face_of(s, kb_run.Font, primary)
		units := s.fonts.faces[face].units_per_em
		first := len(glyphs)
		for {
			g := kbts.GlyphIteratorNext(&kb_run.Glyphs) or_break
			source: kbts.shape_codepoint
			_ = kbts.ShapeGetShapeCodepoint(ctx, g.UserIdOrCodepointIndex, &source)
			flags := glyph_flags(source.Codepoint)
			// A line break is drawn as nothing, so it takes no room either.
			advance := 0 if .Line_Break in flags else f32(g.AdvanceX) / units
			glyph := Glyph {
				id         = u32(g.Id),
				face       = face,
				flags      = flags,
				cluster    = cluster_at(str, int(source.UserId)),
				x_em       = f32(g.OffsetX) / units,
				y_em       = f32(-g.OffsetY) / units,
				advance_em = advance,
			}
			append(glyphs, glyph) or_return
		}
		if right_to_left {slice.reverse(glyphs[first:])}
	}
	if right_to_left {slice.reverse(glyphs[paragraph:])}
	pen_em: f32
	for &glyph in glyphs {
		glyph.x_em += pen_em
		pen_em += glyph.advance_em
	}
	// kbts stops shaping for good once its context errs, so the context starts
	// over from an empty pool.
	if kbts.ShapeError(ctx) != .NONE {
		shaper_place_context(s, font)
		return .Out_Of_Memory
	}
	return nil
}

@(private = "file")
shape_codepoint_map :: proc(s: ^Shaper, str: string, font: Font, glyphs: ^[dynamic]Glyph) -> mem.Allocator_Error {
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
		append(glyphs, Glyph{id = u32(id), face = stack[chosen], flags = flags, cluster = cluster_at(str, offset), x_em = pen_em, advance_em = advance_em}) or_return
		pen_em += advance_em
	}
	return nil
}

// Places `font`'s context at the start of its pool, which it empties, and
// pushes the font's stack. False when the pool cannot hold the context. A
// stack none of whose faces parsed leaves the context nil: the font shapes to
// no glyphs.
@(private = "file")
shaper_place_context :: proc(s: ^Shaper, font: Font) -> bool {
	state := (^Kb_State)(s.kb)
	pool := &state.pools[font]
	pool.allocator = virtual.arena_allocator(&pool.arena)
	free_all(pool.allocator)
	state.contexts[font] = nil
	memory, err := mem.alloc(int(kbts.SizeOfShapeContext()), 16, pool.allocator)
	if err != nil {return false}
	allocate, data := kbts.AllocatorFromOdinAllocator(&pool.allocator)
	ctx := kbts.PlaceShapeContext(allocate, data, memory)
	// kbts tries the font pushed last first, so the stack goes in back to front.
	pushed := 0
	#reverse for face in s.fonts.stacks[font][:s.fonts.stack_len[font]] {
		if kb_font := (^kbts.font)(s.kb_faces[face]); kb_font != nil && kbts.ShapePushFont(ctx, kb_font) != nil {
			pushed += 1
		}
	}
	if kbts.ShapeError(ctx) != .NONE {return false}
	if pushed > 0 {state.contexts[font] = ctx}
	return true
}

// Parses face `index` for this shaper unless an earlier stack did. A face kbts
// cannot parse stays nil and its stacks skip it. False only when memory runs
// out, which says nothing about the face.
//
// kbts_FontFromMemory would hide that difference: it places the font with
// whatever its two allocations returned, so a failed one reads as an invalid
// font, and it leaks the second when only the first fails. The same steps are
// taken here with each allocation checked.
@(private = "file")
shaper_parse_face :: proc(s: ^Shaper, index: Face_Index) -> bool {
	state := (^Kb_State)(s.kb)
	if s.kb_faces[index] != nil {return true}
	face := &s.fonts.faces[index]
	font: kbts.font
	load: kbts.load_font_state
	scratch_size, output_size, load_err := kbts.LoadFont(&font, &load, face.data, c.int(face.index))
	#partial switch load_err {
	case .NONE:
	// The data is a kbts blob already, and the font reads it in place.
	case .NEED_TO_CREATE_BLOB:
		scratch, scratch_err := mem.alloc(int(scratch_size), allocator = state.allocator)
		if scratch_err != nil {return false}
		defer free(scratch, state.allocator)
		output, output_err := mem.alloc(int(output_size), allocator = state.allocator)
		if output_err != nil {return false}
		// The font frees its blob, which starts at `output`, with this allocator.
		font.Allocator, font.AllocatorData = kbts.AllocatorFromOdinAllocator(&state.allocator)
		if kbts.PlaceBlob(&font, &load, scratch, output) != .NONE {
			free(output, state.allocator)
			return true
		}
	case:
		return true
	}
	if !kbts.FontIsValid(&font) {
		kbts.FreeFont(&font)
		return true
	}
	state.fonts[index] = font
	s.kb_faces[index] = &state.fonts[index]
	return true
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

// The cluster of the codepoint at byte `offset`: that offset, except that an LF
// directly after a CR joins the CR's cluster. A CR LF pair is one grapheme
// cluster (UAX #29) and one hard break (UAX #14), so wrap ends one line at it
// and no caret stop falls between the two.
@(private = "file")
cluster_at :: proc(str: string, offset: int) -> u32 {
	if offset > 0 && str[offset] == '\n' && str[offset - 1] == '\r' {return u32(offset - 1)}
	return u32(offset)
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
line_breaks :: proc(str: string, allocator: mem.Allocator) -> (breaks: []u32, err: mem.Allocator_Error) {
	breaks = make([]u32, line_breaks_scan(str, nil), allocator) or_return
	line_breaks_scan(str, breaks)
	return breaks, nil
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
shape_cache_init :: proc(cache: ^Shape_Cache, max: int, generation_bytes: uint, allocator: mem.Allocator) -> Error {
	cache.max = max
	for &arena_allocator in cache.arenas {
		arena := new(virtual.Arena, allocator)
		if arena == nil {return .Out_Of_Memory}
		arena_allocator = virtual.arena_allocator(arena)
		if virtual.arena_init_static(arena, generation_bytes, 64 << 10) != nil {return .Out_Of_Memory}
	}
	// A map grows at three quarters full, and growing allocates: twice the
	// limit keeps every insertion inside the memory made here.
	if make_map_err(&cache.current, 2 * max, allocator) != nil {return .Out_Of_Memory}
	if make_map_err(&cache.previous, 2 * max, allocator) != nil {return .Out_Of_Memory}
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
			if arena.curr_block != nil {virtual.arena_destroy(arena)}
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
// Valid until this frame's end_frame; do not keep it. Nil when this
// generation's storage (System_Desc.shape_cache_mib) is spent, or the string
// needs more than the shaper's pool.
//
// A string asked for again in the same frame is found again, even when the
// generation already holds shape_cache_max entries: the newcomer takes the
// place of another entry in the map. The run it replaces stays valid until
// end_frame, because the arena frees nothing before then.
shape_cached :: proc(s: ^System, str: string, font: Font) -> ^Shaped_Run {
	cache := &s.shapes
	// xxhash asserts on the nil data pointer of an empty string.
	hash := xxhash.XXH3_64_default(transmute([]u8)str) if len(str) > 0 else 0
	key := Shape_Key{hash, u32(len(str)), font}
	if entry, hit := cache.current[key]; hit && entry.text == str {
		return &entry.run
	}

	arena := cache.arenas[0]
	entry, entry_err := new(Shape_Entry, arena)
	if entry_err != nil {return nil}
	text, text_err := clone_slice(transmute([]u8)str, arena)
	if text_err != nil {return nil}
	entry.text = string(text)
	if previous, hit := cache.previous[key]; hit && previous.text == str {
		entry.run = previous.run
		entry.run.allocator = arena
		glyphs_err, breaks_err: mem.Allocator_Error
		entry.run.glyphs, glyphs_err = clone_slice(previous.run.glyphs, arena)
		entry.run.breaks, breaks_err = clone_slice(previous.run.breaks, arena)
		if glyphs_err != nil || breaks_err != nil {return nil}
	} else {
		run, shape_err := shape(&s.shaper, str, font, arena)
		if shape_err != nil {return nil}
		entry.run = run
	}
	if key not_in cache.current && len(cache.current) >= cache.max {
		for evicted in cache.current {
			delete_key(&cache.current, evicted)
			break
		}
	}
	cache.current[key] = entry
	return &entry.run
}

@(private = "file")
clone_slice :: proc(items: []$T, allocator: mem.Allocator) -> (out: []T, err: mem.Allocator_Error) {
	out = make([]T, len(items), allocator) or_return
	copy(out, items)
	return out, nil
}
