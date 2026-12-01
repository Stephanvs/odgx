package text_test

import "core:testing"
import "odgx:text"

expect_cells :: proc(t: ^testing.T, got, want: []text.Cluster_Cell, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "got %v, expected %v", got, want, loc = loc) {return}
	for cell, i in got {
		w := want[i]
		testing.expectf(t, cell.bytes == w.bytes && abs(cell.x0 - w.x0) < 1e-3 && abs(cell.x1 - w.x1) < 1e-3, "cell %d: got %v, expected %v", i, cell, w, loc = loc)
	}
}

// Cells come in the order the clusters are drawn, each as wide as its
// advance at the size given, measured from the line's first pen. "fi" in
// "office" is one glyph and one cell holding bytes 2 and 3. The two Hebrew
// letters read right to left, so the cell of bet, bytes 2 and 3, comes before
// that of aleph, bytes 0 and 1.
@(test)
a_cell_is_a_whole_cluster_in_the_order_it_is_drawn :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	office := text.shape(&shaper, "office", .Ui)
	defer text.shaped_run_destroy(&office)
	cells, err := text.cluster_cells(&office, {end_glyph = len(office.glyphs), end_byte = 6}, 10, context.temp_allocator)
	testing.expect_value(t, err, nil)
	expect_cells(t, cells, {{{0, 1}, 0, 5.54}, {{1, 2}, 5.54, 8.78}, {{2, 4}, 8.78, 14.45}, {{4, 5}, 14.45, 19.42}, {{5, 6}, 19.42, 24.91}})

	hebrew := text.shape(&shaper, "אב", .Mono)
	defer text.shaped_run_destroy(&hebrew)
	cells, err = text.cluster_cells(&hebrew, {end_glyph = len(hebrew.glyphs), end_byte = 4}, 10, context.temp_allocator)
	testing.expect_value(t, err, nil)
	expect_cells(t, cells, {{{2, 4}, 0, 6}, {{0, 2}, 6, 12}})
}

// "aa aa\naa" in Mono at 10 px wrapped at 20 px: the first line is "aa " with
// its space hanging, which keeps its cell, and the second "aa" and the
// newline, which ends the bytes of the letter before it and has no cell. The
// third line's cells are measured from its own first pen.
@(test)
the_cells_of_a_wrapped_line_keep_its_hanging_space_and_leave_out_its_newline :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)
	run := text.shape(&shaper, "aa aa\naa", .Mono)
	defer text.shaped_run_destroy(&run)
	lines: [dynamic]text.Line
	defer delete(lines)
	text.wrap(&run, 10, 20, &lines)
	if !testing.expect_value(t, len(lines), 3) {return}

	want := [3][]text.Cluster_Cell {
		{{{0, 1}, 0, 6}, {{1, 2}, 6, 12}, {{2, 3}, 12, 18}},
		{{{3, 4}, 0, 6}, {{4, 5}, 6, 12}},
		{{{6, 7}, 0, 6}, {{7, 8}, 6, 12}},
	}
	for line, i in lines {
		cells, err := text.cluster_cells(&run, line, 10, context.temp_allocator)
		testing.expect_value(t, err, nil)
		expect_cells(t, cells, want[i])
	}
}
