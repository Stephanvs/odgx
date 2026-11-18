package text

// Greedy wrap at break opportunities. A single word wider than max_width gets
// its own line and overflows; the caller clips or truncates it. Whitespace at
// the end of a line hangs: it counts toward neither the fit nor Line.width. A
// glyph flagged Line_Break ends its line. Appends one Line per line, and at
// least one for any run, so an empty string is one empty line.
wrap :: proc(run: ^Shaped_Run, size_px, max_width: f32, lines: ^[dynamic]Line) {
	glyphs := run.glyphs
	appended := len(lines)
	start := 0 // first glyph of the open line
	fits := 0 // the open line holds glyphs start ..< fits so far
	next_break := 0
	for fits < len(glyphs) {
		segment_end := len(glyphs)
		for i in fits + 1 ..< len(glyphs) {
			cluster := glyphs[i].cluster
			if cluster == glyphs[i - 1].cluster {continue}
			for next_break < len(run.breaks) && run.breaks[next_break] < cluster {next_break += 1}
			if next_break < len(run.breaks) && run.breaks[next_break] == cluster {
				segment_end = i
				break
			}
		}
		if fits > start && line_width(glyphs[start:segment_end], size_px) > max_width {
			line_append(run, lines, start, fits, size_px)
			start = fits
		}
		fits = segment_end
		if .Line_Break in glyphs[fits - 1].flags {
			line_append(run, lines, start, fits, size_px)
			start = fits
		}
	}
	if start < len(glyphs) || len(lines) == appended {line_append(run, lines, start, len(glyphs), size_px)}
}

// The width of glyphs laid out on one line, up to the end of the last glyph
// that is not whitespace.
@(private = "file")
line_width :: proc(glyphs: []Glyph, size_px: f32) -> f32 {
	#reverse for g in glyphs {
		if .Whitespace not_in g.flags {return (g.x_em + g.advance_em - glyphs[0].x_em) * size_px}
	}
	return 0
}

@(private = "file")
line_append :: proc(run: ^Shaped_Run, lines: ^[dynamic]Line, first, end: int, size_px: f32) {
	glyphs := run.glyphs
	append(
		lines,
		Line {
			first_glyph = first,
			end_glyph = end,
			start_byte = 0 if first == 0 else int(glyphs[first].cluster),
			end_byte = run.byte_len if end == len(glyphs) else int(glyphs[end].cluster),
			width = line_width(glyphs[first:end], size_px),
		},
	)
}

// The run's advance width and the height of its tallest face, in pixels.
measure :: proc(run: ^Shaped_Run, size_px: f32) -> [2]f32 {
	return {run.width_em * size_px, (run.ascent_em + run.descent_em) * size_px}
}

// The x of a caret before byte_offset, from the start of the run. Inside a
// cluster of several codepoints (a ligature), the caret moves through the
// cluster's advance in proportion to the bytes before it.
caret_x :: proc(run: ^Shaped_Run, size_px: f32, byte_offset: int) -> f32 {
	if byte_offset <= 0 || len(run.glyphs) == 0 {return 0}
	if byte_offset >= run.byte_len {return run.width_em * size_px}
	start_x, start_byte: f32 = 0, 0
	for g, i in run.glyphs {
		if i > 0 && g.cluster == run.glyphs[i - 1].cluster {continue}
		if int(g.cluster) > byte_offset {
			return caret_lerp(start_x, g.x_em, start_byte, f32(g.cluster), byte_offset) * size_px
		}
		start_x, start_byte = 0 if i == 0 else g.x_em, f32(g.cluster)
	}
	return caret_lerp(start_x, run.width_em, start_byte, f32(run.byte_len), byte_offset) * size_px
}

@(private = "file")
caret_lerp :: proc(x0, x1, byte0, byte1: f32, byte_offset: int) -> f32 {
	return x0 + (x1 - x0) * (f32(byte_offset) - byte0) / (byte1 - byte0)
}

// The nearest cluster boundary to x, as a byte offset. A tie goes to the
// earlier boundary.
hit_byte :: proc(run: ^Shaped_Run, size_px: f32, x: f32) -> int {
	best_byte, best_distance := 0, abs(x)
	for g, i in run.glyphs {
		if i == 0 || g.cluster == run.glyphs[i - 1].cluster {continue}
		if distance := abs(x - g.x_em * size_px); distance < best_distance {
			best_byte, best_distance = int(g.cluster), distance
		}
	}
	if abs(x - run.width_em * size_px) < best_distance {best_byte = run.byte_len}
	return best_byte
}
