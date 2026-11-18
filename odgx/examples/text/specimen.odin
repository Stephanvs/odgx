package specimen

import "core:math"
import "trellis:draw"
import "trellis:text"

// The specimen's size in logical pixels. Every scale the example accepts turns
// it into whole target pixels.
SPECIMEN_SIZE :: draw.Logical{640, 440}

// Zed's One Dark (ui/theme.odin): the editor background and the text color.
// The light block swaps them, so it uses no color the theme does not name.
EDITOR :: draw.Color{0x28, 0x2C, 0x33, 0xFF}
TEXT :: draw.Color{0xDC, 0xE0, 0xE5, 0xFF}

MARGIN :: 16 // logical px around the page and inside a panel
BLOCK_GAP :: 12 // logical px between blocks

PANGRAM :: "The quick brown fox jumps over the lazy dog. 0123456789"
CODE :: "fn shape(s: ^Shaper) -> Run { return x != y && a >= b }"

// Lucide icons from the workbench example's icon font: tree-deciduous, command,
// git-branch, square-function, box, braces, variable.
ICONS :: ""

// One line of the specimen, or one paragraph when `wrap` is set.
Row :: struct {
	str:     string,
	font:    text.Font,
	size:    f32, // logical px
	wrap:    f32, // logical px the paragraph wraps at; 0 draws one line
	spacing: f32, // em added after each glyph, for icons that would touch
}

// Rows stacked by their fonts' line heights. A block with a panel color draws
// a panel behind its rows with MARGIN inside it.
Block :: struct {
	ink:          draw.Color,
	panel:        draw.Color, // zero = the page shows through
	rows:         []Row,
	system_fonts: bool, // drawn only when the OS fallback faces are loaded
}

@(rodata)
UI_ROWS := [?]Row {
	{PANGRAM, .Ui, 12, 0, 0},
	{PANGRAM, .Ui, 14, 0, 0},
	{PANGRAM, .Ui, 16, 0, 0},
	{PANGRAM, .Ui, 20, 0, 0},
	{PANGRAM, .Ui_Semibold, 14, 0, 0},
}

@(rodata)
CODE_ROWS := [?]Row {
	{CODE, .Mono, 13, 0, 0},
	{"a -> b => c != d == e <= f >= g && h || i :: j // k", .Mono, 13, 0, 0},
}

@(rodata)
PARAGRAPH_ROWS := [?]Row {
	{
		"Trellis shapes each string once, in em units, and draws it at any size. Lines break where UAX #14 allows, after spaces and hyphens and never inside a word, so a name like shape_cached_with_fallback overflows its line rather than splitting.",
		.Ui,
		14,
		400,
		0,
	},
}

@(rodata)
ICON_ROWS := [?]Row{{ICONS, .Icons, 16, 0, 0.5}}

@(rodata)
CJK_ROWS := [?]Row {
	{"中文：敏捷的棕色狐狸跳过了那只懒狗。", .Ui, 14, 0, 0},
	{"日本語：素早い茶色の狐がのろまな犬を飛び越える。", .Ui, 14, 0, 0},
}

@(rodata)
LIGHT_ROWS := [?]Row{{PANGRAM, .Ui, 14, 0, 0}, {CODE, .Mono, 13, 0, 0}}

// The specimen, top to bottom.
BLOCKS := [?]Block {
	{ink = TEXT, rows = UI_ROWS[:]},
	{ink = TEXT, rows = CODE_ROWS[:]},
	{ink = TEXT, rows = PARAGRAPH_ROWS[:]},
	{ink = TEXT, rows = ICON_ROWS[:]},
	{ink = TEXT, rows = CJK_ROWS[:], system_fonts = true},
	{ink = EDITOR, panel = TEXT, rows = LIGHT_ROWS[:]},
}

// What happened to the glyphs of a frame. A glyph that is deferred is drawn by
// a later frame; one that failed, or that falls outside the target, never is.
Tally :: struct {
	drawn:    int,
	deferred: int,
	failed:   int, // the atlas cannot hold it, or the list is full
	outside:  int, // its quad leaves the target: the specimen would clip it
}

// The target size in pixels for drawing the specimen at `scale`.
specimen_size_px :: proc(scale: f32) -> [2]i32 {
	size := draw.to_target(SPECIMEN_SIZE, scale)
	return {i32(math.ceil(size.x)), i32(math.ceil(size.y))}
}

// Resets `list` to size_px and fills it with the specimen at `scale`, anchored
// at the top left. Blocks that need the OS fallback faces are drawn only when
// system_fonts is set. Atlas uploads are not flushed: the caller does that.
specimen :: proc(list: ^draw.List, sys: ^text.System, size_px: [2]i32, scale: f32, system_fonts: bool) -> (tally: Tally) {
	draw.list_reset(list, size_px, EDITOR)
	lines := make([dynamic]text.Line, context.temp_allocator)
	top: f32 = MARGIN
	for block in BLOCKS {
		if block.system_fonts && !system_fonts {continue}
		inset: f32 = MARGIN if block.panel != {} else 0
		height := block_height(sys, block, scale, &lines)
		if block.panel != {} {
			panel := draw.Logical_Rect{{MARGIN, top}, {SPECIMEN_SIZE.x - MARGIN, top + height + 2 * inset}}
			inst := draw.rect_instance(draw.rect_to_target(panel, scale), block.panel)
			inst.flags += {.Pixel_Snap}
			draw.push(list, inst)
		}
		y := top + inset
		for row in block.rows {
			size_px := row.size * scale
			metrics := text.line_metrics(sys, row.font, size_px)
			run := text.shape_cached(sys, row.str, row.font)
			clear(&lines)
			text.wrap(run, size_px, row.wrap * scale if row.wrap > 0 else math.F32_MAX, &lines)
			for line in lines {
				baseline := math.round(y * scale + metrics.ascent)
				origin := [2]f32{(MARGIN + inset) * scale, baseline}
				push_line(list, sys, run.glyphs[line.first_glyph:line.end_glyph], size_px, origin, block.ink, row.spacing, &tally)
				y += metrics.line_height / scale
			}
		}
		top += height + 2 * inset + BLOCK_GAP
	}
	return tally
}

// The height of a block's rows in logical px, as specimen stacks them.
@(private = "file")
block_height :: proc(sys: ^text.System, block: Block, scale: f32, lines: ^[dynamic]text.Line) -> (height: f32) {
	for row in block.rows {
		size_px := row.size * scale
		run := text.shape_cached(sys, row.str, row.font)
		clear(lines)
		text.wrap(run, size_px, row.wrap * scale if row.wrap > 0 else math.F32_MAX, lines)
		height += f32(len(lines)) * text.line_metrics(sys, row.font, size_px).line_height / scale
	}
	return height
}

// Pushes one line of shaped glyphs as Glyph instances. `origin` is the pen at
// the line's start in target pixels, with y on the baseline and a whole pixel.
// The first glyph's x is the line's start. spacing_em widens every advance.
push_line :: proc(list: ^draw.List, sys: ^text.System, glyphs: []text.Glyph, size_px: f32, origin: [2]f32, ink: draw.Color, spacing_em: f32, tally: ^Tally) {
	if len(glyphs) == 0 {return}
	start := glyphs[0].x_em
	for g, i in glyphs {
		if .Line_Break in g.flags {continue}
		pen_x := origin.x + (g.x_em - start + f32(i) * spacing_em) * size_px
		key, draw_x := text.glyph_key_for(g, size_px, pen_x, .Coverage)
		slot, status := text.glyph(sys, key)
		switch status {
		case .Empty:
			continue
		case .Deferred:
			tally.deferred += 1
			continue
		case .Failed:
			tally.failed += 1
			continue
		case .Ready:
		}
		corner := [2]f32{draw_x + slot.offset.x, origin.y + math.round(g.y_em * size_px) + slot.offset.y}
		rect := draw.Rect{corner, corner + slot.size}
		if rect.min.x < 0 || rect.min.y < 0 || rect.max.x > f32(list.size_px.x) || rect.max.y > f32(list.size_px.y) {
			tally.outside += 1
		}
		if !draw.push(list, draw.sprite_instance(rect, slot.uv, slot.page, ink, .Glyph)) {
			tally.failed += 1
			continue
		}
		tally.drawn += 1
	}
}
