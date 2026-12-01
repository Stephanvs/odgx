package text

import "core:mem"
import "core:slice"

// Positions come from pens, the sum of the advances before a glyph, and never
// from x_em, which adds a glyph's own offset: a combining mark is drawn over
// its base but takes no room of its own.
//
// Direction. shape puts the glyphs of a right to left paragraph in visual
// order, so their clusters fall, also when fallback faces split it into
// several runs. Wrap reads each line between newlines in logical order:
// forward when its clusters rise, and backward when they fall. caret_x and
// hit_byte do the same for a whole run. Text that mixes directions in one line
// is not supported.

// Greedy wrap at break opportunities. A single word wider than max_width gets
// its own line and overflows; the caller clips or truncates it. Whitespace at
// the end of a line hangs: it counts toward neither the fit nor Line.width. A
// glyph flagged Line_Break ends its line. Appends one Line per line, and at
// least one for any run, so an empty string is one empty line.
wrap :: proc(run: ^Shaped_Run, size_px, max_width: f32, lines: ^[dynamic]Line) {
	appended := len(lines)
	for start := 0; start < len(run.glyphs); {
		end := hard_line_end(run.glyphs, start)
		wrap_hard_line(run, Logical{start, end, falls(run.glyphs[start:end])}, size_px, max_width, lines)
		start = end
	}
	if len(lines) == appended {append(lines, Line{})}
	// Lines are appended in logical order and cover the string without gaps,
	// so each one ends where the next begins.
	added := lines[appended:]
	added[0].start_byte = 0
	for &line, i in added {line.end_byte = added[i + 1].start_byte if i + 1 < len(added) else run.byte_len}
}

// Glyphs first ..< end of a run, visited in logical order: glyph k of the
// range is glyphs[first + k], or glyphs[end - 1 - k] when the clusters fall.
@(private = "file")
Logical :: struct {
	first, end: int,
	backward:   bool,
}

@(private = "file")
logical_index :: proc(range: Logical, k: int) -> int {
	return range.end - 1 - k if range.backward else range.first + k
}

@(private = "file")
falls :: proc(glyphs: []Glyph) -> bool {
	return len(glyphs) > 1 && glyphs[0].cluster > glyphs[len(glyphs) - 1].cluster
}

// The end of the paragraph whose glyphs start at `start`: the first glyph after
// its newline whose cluster lies beyond that newline. The newline ends a left
// to right paragraph's glyphs and leads a right to left one's. A CR LF pair
// shares one cluster, so it is one newline.
@(private = "file")
hard_line_end :: proc(glyphs: []Glyph, start: int) -> int {
	newline := -1
	for g, i in glyphs[start:] {
		if newline >= 0 && int(g.cluster) > newline {return start + i}
		if .Line_Break in g.flags && newline < 0 {newline = int(g.cluster)}
	}
	return len(glyphs)
}

@(private = "file")
wrap_hard_line :: proc(run: ^Shaped_Run, range: Logical, size_px, max_width: f32, lines: ^[dynamic]Line) {
	glyphs := run.glyphs
	count := range.end - range.first
	cluster :: proc(glyphs: []Glyph, range: Logical, k: int) -> u32 {return glyphs[logical_index(range, k)].cluster}
	start := 0 // first logical glyph of the open line
	fits := 0 // the open line holds logical glyphs start ..< fits so far
	for fits < count {
		segment_end := count
		for k in fits + 1 ..< count {
			c := cluster(glyphs, range, k)
			if c == cluster(glyphs, range, k - 1) {continue}
			if _, found := slice.binary_search(run.breaks, c); found {
				segment_end = k
				break
			}
		}
		if fits > start && line_width(glyphs, range, start, segment_end, size_px) > max_width {
			line_append(run, range, start, fits, size_px, lines)
			start = fits
		}
		fits = segment_end
	}
	line_append(run, range, start, count, size_px, lines)
}

// The advances of logical glyphs from ..< to, up to the last that is not
// whitespace.
@(private = "file")
line_width :: proc(glyphs: []Glyph, range: Logical, from, to: int, size_px: f32) -> f32 {
	last := to - 1
	for last >= from && (.Whitespace in glyphs[logical_index(range, last)].flags) {last -= 1}
	width: f32
	for k in from ..= last {width += glyphs[logical_index(range, k)].advance_em}
	return width * size_px
}

// Appends logical glyphs from ..< to as a line. Its end_byte is set by wrap.
@(private = "file")
line_append :: proc(run: ^Shaped_Run, range: Logical, from, to: int, size_px: f32, lines: ^[dynamic]Line) {
	first, end := range.first + from, range.first + to
	if range.backward {first, end = range.end - to, range.end - from}
	start_byte := run.byte_len
	if from < to {start_byte = int(run.glyphs[logical_index(range, from)].cluster)}
	append(lines, Line{first_glyph = first, end_glyph = end, start_byte = start_byte, width = line_width(run.glyphs, range, from, to, size_px)})
}

// The run's advance width and the height of its tallest face, in pixels.
measure :: proc(run: ^Shaped_Run, size_px: f32) -> [2]f32 {
	return {run.width_em * size_px, (run.ascent_em + run.descent_em) * size_px}
}

// One cluster as drawn: the bytes it starts at and the pen span of its glyphs.
@(private = "file")
Cluster_Span :: struct {
	byte:   int,
	x0, x1: f32, // em
}

// Calls `visit` once per cluster, in glyph order. The glyphs of one cluster
// are adjacent.
@(private = "file")
for_each_cluster :: proc(run: ^Shaped_Run, data: rawptr, visit: proc(data: rawptr, span: Cluster_Span)) {
	pen: f32
	span := Cluster_Span{byte = -1}
	for g in run.glyphs {
		if int(g.cluster) != span.byte {
			if span.byte >= 0 {visit(data, span)}
			span = {int(g.cluster), pen, pen}
		}
		pen += g.advance_em
		span.x1 = pen
	}
	if span.byte >= 0 {visit(data, span)}
}

// The x of a caret before byte_offset, from the start of the run. Inside a
// cluster of several codepoints (a ligature), the caret moves through the
// cluster's advance in proportion to the bytes before it. When the run's
// clusters fall, the run reads right to left: its first byte is at the right.
caret_x :: proc(run: ^Shaped_Run, size_px: f32, byte_offset: int) -> f32 {
	if len(run.glyphs) == 0 {return 0}
	Search :: struct {
		offset:  int,
		holding: Cluster_Span, // the cluster that holds offset
		next:    int, // the byte after it: the next cluster's, or the end
	}
	search := Search{clamp(byte_offset, 0, run.byte_len), {byte = -1}, run.byte_len}
	for_each_cluster(run, &search, proc(data: rawptr, span: Cluster_Span) {
		s := (^Search)(data)
		if span.byte <= s.offset && span.byte > s.holding.byte {s.holding = span}
		if span.byte > s.offset && span.byte < s.next {s.next = span.byte}
	})
	backward := falls(run.glyphs)
	span := search.holding
	if span.byte < 0 {return (run.width_em if backward else 0) * size_px}
	t := f32(search.offset - span.byte) / f32(max(search.next - span.byte, 1))
	x := span.x1 - t * (span.x1 - span.x0) if backward else span.x0 + t * (span.x1 - span.x0)
	return x * size_px
}

// The nearest cluster boundary to x, as a byte offset. A tie goes to the
// earlier boundary.
hit_byte :: proc(run: ^Shaped_Run, size_px: f32, x: f32) -> int {
	Search :: struct {
		x, size_px: f32,
		backward:   bool,
		byte:       int,
		distance:   f32,
	}
	backward := falls(run.glyphs)
	// The end of the string: the right end of a left to right run, the left end
	// of a right to left one.
	end_x := 0 if backward else run.width_em * size_px
	search := Search{x, size_px, backward, run.byte_len, abs(x - end_x)}
	for_each_cluster(run, &search, proc(data: rawptr, span: Cluster_Span) {
		s := (^Search)(data)
		boundary := (span.x1 if s.backward else span.x0) * s.size_px
		distance := abs(s.x - boundary)
		if distance < s.distance || (distance == s.distance && span.byte < s.byte) {
			s.byte, s.distance = span.byte, distance
		}
	})
	return search.byte
}

// The clusters of `line`, a line of `run` as wrap appends it, one cell each in
// the order they are drawn, at size_px. The glyphs of one cluster are
// adjacent and share a cell, so a ligature is one cell however many bytes it
// holds. A cell's bytes run from its cluster to the next larger cluster of the
// line, or to line.end_byte, whichever way the line reads. A newline ends the
// bytes of the cell before it and has no cell of its own. The whitespace that
// hangs at the end of a wrapped line keeps its cells: Line.width says where
// the advance the line shows ends.
//
// The cells are in `allocator`, and so is a scratch list of the line's
// cluster boundaries; the caller frees both with it. An allocation that fails
// returns its error and no cells.
cluster_cells :: proc(run: ^Shaped_Run, line: Line, size_px: f32, allocator: mem.Allocator) -> (cells: []Cluster_Cell, err: mem.Allocator_Error) {
	glyphs := run.glyphs[line.first_glyph:line.end_glyph]
	clusters := 0
	for g, i in glyphs {
		if i == 0 || g.cluster != glyphs[i - 1].cluster {clusters += 1}
	}
	cells = make([]Cluster_Cell, clusters, allocator) or_return
	// Every cluster where bytes start, newlines included, and the line's end.
	bounds := make([]u32, clusters + 1, allocator) or_return
	count, bound := 0, 0
	pen: f32
	for g, i in glyphs {
		if i == 0 || g.cluster != glyphs[i - 1].cluster {
			bounds[bound] = g.cluster
			bound += 1
			if .Line_Break not_in g.flags {
				cells[count] = {bytes = {first = Byte_Offset(g.cluster)}, x0 = pen * size_px}
				count += 1
			}
		}
		pen += g.advance_em
		if count > 0 && cells[count - 1].bytes.first == Byte_Offset(g.cluster) {cells[count - 1].x1 = pen * size_px}
	}
	bounds[bound] = u32(line.end_byte)
	slice.sort(bounds)
	for &cell in cells[:count] {
		next, _ := slice.binary_search(bounds, u32(cell.bytes.first) + 1)
		cell.bytes.end = Byte_Offset(bounds[next] if next < len(bounds) else u32(run.byte_len))
	}
	return cells[:count], nil
}
