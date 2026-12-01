// Run from odgx/:  odin test examples/workbench_test -collection:odgx=.
//
// Drives the workbench from workbench.odin with synthetic input: no window, no
// GPU, no OS. The harness feeds events into the same `ui.frame` the host calls,
// measures text with the real fonts and the portable rasterizer, and exposes
// each frame's box tree (role, name, text, rect, focus) for assertions. Time
// moves only when a test moves it, so every run is identical.
package workbench_test

import "core:math"
import "core:strings"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"
import wb "../workbench"

Fixture :: struct {
	km:  ui.Keymap,
	h:   uitest.Harness,
	app: wb.Workbench,
}

fixture_init :: proc(f: ^Fixture, symbols := 2_000) {
	ui.keymap_init(&f.km)
	wb.keymap_build(&f.km)
	// The keymap follows this OS, so the harness reads "mod" the same way.
	fixtures.init(&f.h, {size = {1280, 800}, keymap = &f.km, icon_font = wb.ICON_FONT, os = ui.DEFAULT_OS})
	wb.workbench_init(&f.app, symbol_count = symbols)
}

fixture_destroy :: proc(f: ^Fixture) {
	wb.workbench_destroy(&f.app)
	uitest.destroy(&f.h)
	ui.keymap_destroy(&f.km)
}

// Runs frames until every queued event is consumed (one frame per discrete
// event, as the host would) and returns the last frame's result.
step :: proc(f: ^Fixture) -> ui.Frame_Result {
	return uitest.run(&f.h, &f.app, wb.workbench_build)
}

@(test)
palette_runs_a_command_from_the_keyboard :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	wb.open_symbol(&f.app, 3)
	wb.open_symbol(&f.app, 7)
	tabs_before := len(f.app.docs)

	step(&f) // the first frame: now there is a layout for input to land on
	testing.expect(t, !ui.popup_is_open(f.app.palette.popup))

	uitest.key(&f.h, "mod-shift-p")
	step(&f)
	testing.expect(t, ui.popup_is_open(f.app.palette.popup), "the binding opens the palette")
	query, found := uitest.find(&f.h, {role = .Text_Field, name = "Execute a command…"})
	testing.expect(t, found && query.focused, "a modal focuses its first field when it opens")

	// Typed ahead in one burst with the shortcut above, these characters would
	// still land in the palette: each frame consumes input only up to the first
	// event that can move focus.
	uitest.type_text(&f.h, "close tab")
	step(&f)
	rows := uitest.find_all(&f.h, {role = .List_Item, within = .Dialog})
	testing.expect_value(t, len(rows), 1)
	testing.expect(t, len(rows) == 1 && strings.contains(rows[0].text, "Close Tab"))

	uitest.key(&f.h, "enter")
	step(&f)
	testing.expect(t, !ui.popup_is_open(f.app.palette.popup), "running a command closes the palette")
	testing.expect_value(t, len(f.app.docs), tabs_before - 1)
}

@(test)
right_click_menu_copies_the_symbol_name :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	step(&f)

	rows := uitest.find_all(&f.h, {role = .List_Item, within = .List})
	if !testing.expect(t, len(rows) > 3, "the list builds its visible rows") {return}

	uitest.click(&f.h, rows[2], .Right)
	step(&f)
	testing.expect(t, ui.popup_is_open(f.app.symbol_menu))
	testing.expect_value(t, f.app.list.selected, 2)

	item, found := uitest.find(&f.h, {role = .Menu_Item, contains = "Copy Name"})
	if !testing.expect(t, found) {return}
	uitest.click(&f.h, item)
	step(&f)
	testing.expect(t, !ui.popup_is_open(f.app.symbol_menu), "choosing an item closes its menu")
	testing.expect_value(t, uitest.clipboard(&f.h), f.app.symbols[f.app.filtered[2]].name)
}

@(test)
filter_narrows_the_list_and_arrows_move_the_selection :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	step(&f)

	uitest.key(&f.h, "mod-p") // focus the filter
	uitest.type_text(&f.h, "walk_tree")
	step(&f)
	testing.expect_value(t, len(f.app.filtered), 250) // one name in eight, of 2,000

	uitest.key(&f.h, "tab") // the list is the next tab stop after the filter
	uitest.key(&f.h, "down")
	uitest.key(&f.h, "down")
	step(&f)
	testing.expect_value(t, f.app.list.selected, 2)
	list, _ := uitest.find(&f.h, {role = .List})
	testing.expect(t, list.focused)
}

// The colors of the glyphs drawn inside `rect`, in paint order.
glyph_colors_in :: proc(r: ui.Frame_Result, rect: ui.Rect) -> []ui.Color {
	colors := make([dynamic]ui.Color, context.temp_allocator)
	for inst in r.draw.instances {
		center := ui.Logical{(inst.rect[0] + inst.rect[2]) / 2, (inst.rect[1] + inst.rect[3]) / 2}
		if inst.kind == .Glyph && center.x >= rect.min.x && center.x < rect.max.x && center.y >= rect.min.y && center.y < rect.max.y {
			append(&colors, inst.color)
		}
	}
	return colors[:]
}

// One Dark's text color and its accent color.
TEXT :: ui.Color{0xdc, 0xe0, 0xe5, 0xff}
ACCENT :: ui.Color{0x74, 0xad, 0xe8, 0xff}

// The filter "tree_1" first matches walk_tree_13, from its sixth byte: of the
// name's twelve glyphs, "walk_" and "3" keep the text color and "tree_1" takes
// the accent color. With the filter emptied, the first row, parse_file_0, is
// in the text color alone, as before the filter: eleven glyphs, since its
// "fi" is one.
@(test)
a_row_shows_the_part_of_its_name_that_the_filter_matched :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	step(&f)
	uitest.key(&f.h, "mod-p")
	uitest.type_text(&f.h, "tree_1")
	r := step(&f)
	name, found := uitest.find(&f.h, {role = .Label, name = "walk_tree_13", within = .List})
	if !testing.expect(t, found, "the first row is walk_tree_13") {return}
	testing.expect_value(t, f.app.filtered[0], 13)
	expect_glyph_colors(t, glyph_colors_in(r, name.rect), {TEXT, TEXT, TEXT, TEXT, TEXT, ACCENT, ACCENT, ACCENT, ACCENT, ACCENT, ACCENT, TEXT})

	for _ in 0 ..< 6 {uitest.key(&f.h, "backspace")}
	r = step(&f)
	name, found = uitest.find(&f.h, {role = .Label, name = "parse_file_0", within = .List})
	if !testing.expect(t, found, "the first row is parse_file_0") {return}
	expect_glyph_colors(t, glyph_colors_in(r, name.rect), {TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT})
}

expect_glyph_colors :: proc(t: ^testing.T, got, want: []ui.Color, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "%d glyphs, want %d: %v", len(got), len(want), got, loc = loc) {return}
	for color, i in got {testing.expectf(t, color == want[i], "glyph %d is %v, want %v", i, color, want[i], loc = loc)}
}

// In a window 152 px tall the document view is 60 px tall: it spans y = 66 to
// 126, under the 34 px title bar and the 32 px tab bar and above the 26 px
// status bar, right of the 300 px symbol panel. A document's page has 16 px of
// padding, so its title starts at (316, 82), and its three labels are taller
// than the view.
@(test)
a_document_scrolls_and_each_document_keeps_its_own_place :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	wb.open_symbol(&f.app, 3) // the document Symbol_Table_3
	wb.open_symbol(&f.app, 7) // the document load_blob_7, which is the active one
	uitest.resize(&f.h, {1280, 152})
	step(&f)
	view, found := uitest.find(&f.h, {role = .Scroll_View})
	if !testing.expect(t, found, "a document is shown in a scroll view") {return}
	spans := [4]f32{300, 66, 1280, 126} // left, top, right, bottom
	for edge, i in ([4]f32{view.rect.min.x, view.rect.min.y, view.rect.max.x, view.rect.max.y}) {
		testing.expectf(t, abs(edge - spans[i]) < 0.01, "the view spans %v, expected %v", view.rect, spans)
	}
	title, _ := uitest.find(&f.h, {role = .Label, name = "load_blob_7", within = .Scroll_View})
	testing.expect_value(t, title.rect.min, ui.Logical{316, 82})

	uitest.scroll(&f.h, {700, 100}, {0, 30})
	step(&f)
	testing.expect_value(t, f.app.docs[1].scroll.offset, ui.Logical{0, 30})
	title, _ = uitest.find(&f.h, {role = .Label, name = "load_blob_7", within = .Scroll_View})
	testing.expect_value(t, title.rect.min, ui.Logical{316, 52})

	// The other document was never scrolled.
	tab, _ := uitest.find(&f.h, {role = .Tab, name = "Symbol_Table_3"})
	uitest.click(&f.h, tab)
	step(&f)
	testing.expect_value(t, f.app.active_doc, 0)
	testing.expect_value(t, f.app.docs[0].scroll.offset, ui.Logical{0, 0})
	title, _ = uitest.find(&f.h, {role = .Label, name = "Symbol_Table_3", within = .Scroll_View})
	testing.expect_value(t, title.rect.min, ui.Logical{316, 82})

	// The first one is where it was left.
	tab, _ = uitest.find(&f.h, {role = .Tab, name = "load_blob_7"})
	uitest.click(&f.h, tab)
	step(&f)
	testing.expect_value(t, f.app.docs[1].scroll.offset, ui.Logical{0, 30})
	title, _ = uitest.find(&f.h, {role = .Label, name = "load_blob_7", within = .Scroll_View})
	testing.expect_value(t, title.rect.min, ui.Logical{316, 52})

	// Far past the end, the page's bottom padding ends at the view's bottom
	// edge: the last label ends 16 px above it, at y = 110. The thumb is 6 px
	// wide, 2 px inside the view's right edge, and its track ends where the
	// view does.
	uitest.scroll(&f.h, {700, 100}, {0, 10_000})
	r := step(&f)
	doc := f.app.docs[1]
	testing.expect(t, doc.scroll.max_offset.y > 30, "the page is taller than the view")
	testing.expect_value(t, doc.scroll.offset, doc.scroll.max_offset)
	about, _ := uitest.find(&f.h, {role = .Label, contains = "tree-sitter", within = .Scroll_View})
	testing.expectf(t, abs(about.rect.max.y - 110) < 0.01, "the last label ends at %v", about.rect.max.y)
	thumbs := 0
	for inst in r.draw.instances {
		if inst.kind != .Rect || inst.color != {0xc8, 0xcc, 0xd4, 0x4c} || inst.rect[0] != 1272 {continue}
		thumbs += 1
		testing.expect_value(t, inst.rect[2], f32(1278))
		testing.expect_value(t, inst.rect[3], f32(126))
	}
	testing.expect_value(t, thumbs, 1)
}

// A document's page holds no control, so its view is a tab stop itself: the
// third one after the filter, behind the list and the tabs. It is named after
// its document. The window is the one of the test above, where the view is
// 60 px tall and the title starts at (316, 82). With focus, Down scrolls the
// document by a line of 40 px, End to where the last label ends 16 px above
// the view's bottom edge, at y = 110, and Home back to the start.
@(test)
the_keyboard_reaches_a_document_and_scrolls_it :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	wb.open_symbol(&f.app, 3) // the document Symbol_Table_3
	wb.open_symbol(&f.app, 7) // the document load_blob_7, which is the active one
	uitest.resize(&f.h, {1280, 152})
	step(&f)

	uitest.key(&f.h, "mod-p") // focus the filter
	for _ in 0 ..< 3 {uitest.key(&f.h, "tab")}
	step(&f)
	view, _ := uitest.find(&f.h, {role = .Scroll_View})
	testing.expect(t, view.focused, "Tab reaches the document's view")
	testing.expect_value(t, view.name, "load_blob_7")

	uitest.key(&f.h, "down")
	step(&f)
	testing.expect_value(t, f.app.docs[1].scroll.offset, ui.Logical{0, 40})
	title, _ := uitest.find(&f.h, {role = .Label, name = "load_blob_7", within = .Scroll_View})
	testing.expect_value(t, title.rect.min, ui.Logical{316, 42})

	uitest.key(&f.h, "end")
	step(&f)
	about, _ := uitest.find(&f.h, {role = .Label, contains = "tree-sitter", within = .Scroll_View})
	testing.expectf(t, abs(about.rect.max.y - 110) < 0.01, "the last label ends at %v", about.rect.max.y)

	uitest.key(&f.h, "home")
	step(&f)
	testing.expect_value(t, f.app.docs[1].scroll.offset, ui.Logical{0, 0})
	title, _ = uitest.find(&f.h, {role = .Label, name = "load_blob_7", within = .Scroll_View})
	testing.expect_value(t, title.rect.min, ui.Logical{316, 82})
}

// The titles of the tabs, in the order they are drawn.
tab_titles :: proc(f: ^Fixture) -> string {
	titles: [dynamic]string
	titles.allocator = context.temp_allocator
	for tab in uitest.find_all(&f.h, {role = .Tab}) {append(&titles, tab.name)}
	return strings.join(titles[:], " ", context.temp_allocator)
}

// The fill and the border color of the Rect that `tab` paints, or zero.
tab_paint :: proc(r: ui.Frame_Result, tab: uitest.Node) -> (fill, border: ui.Color) {
	at := [4]f32{math.round(tab.rect.min.x), math.round(tab.rect.min.y), math.round(tab.rect.max.x), math.round(tab.rect.max.y)}
	for inst in r.draw.instances {
		if inst.kind == .Rect && inst.rect == at {return inst.color, inst.color2}
	}
	return
}

// The labels that show the name Symbol_Table_3, in the order they are drawn:
// the symbol's row in the list, the tab of its document, and, while that tab
// is dragged, the preview, which is drawn last.
dragged_titles :: proc(f: ^Fixture) -> []uitest.Node {
	return uitest.find_all(&f.h, {role = .Label, name = "Symbol_Table_3"})
}

// The tab bar starts at (300, 34): right of the 300 px symbol panel and under
// the 34 px title bar. It is 32 px tall, so a tab spans y = 34 to 66. Three
// documents are open, with the ids 0, 1, and 2, and the third is the active
// one. The first tab is pressed 10 px in from its corner and dragged onto the
// right half of the third.
@(test)
a_tab_dragged_onto_another_moves_there_and_the_active_document_stays_active :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	wb.open_symbol(&f.app, 3) // Symbol_Table_3, the document 0
	wb.open_symbol(&f.app, 7) // load_blob_7, the document 1
	wb.open_symbol(&f.app, 12) // emit_edges_12, the document 2, which is the active one
	step(&f)
	testing.expect_value(t, tab_titles(&f), "Symbol_Table_3 load_blob_7 emit_edges_12")
	first, _ := uitest.find(&f.h, {role = .Tab, name = "Symbol_Table_3"})
	third, _ := uitest.find(&f.h, {role = .Tab, name = "emit_edges_12"})
	testing.expect_value(t, first.rect.min, ui.Logical{300, 34})
	testing.expect_value(t, third.rect.max.y, 66)

	// The accent color of the mark a tab shows while another is dragged over it.
	marks :: proc(r: ui.Frame_Result) -> (count: int, rect: [4]f32) {
		for inst in r.draw.instances {
			if inst.kind != .Rect || inst.color != {0x74, 0xad, 0xe8, 0xff} {continue}
			count += 1
			rect = inst.rect
		}
		return
	}

	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {310, 44}})
	r := step(&f)
	count, _ := marks(r)
	testing.expect_value(t, count, 0)
	testing.expect_value(t, len(dragged_titles(&f)), 2) // a press shows no preview

	// 8 px inside the third tab's right edge: its right half.
	pointer := ui.Logical{third.rect.max.x - 8, 50}
	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = pointer})
	r = step(&f)
	// The dragged tab's title is drawn once more, in the preview. The
	// preview's corner is the pointer less the (10, 10) of the grab, and the
	// preview hangs 32 px under it, one tab bar lower, so it covers no tab.
	// The title sits inside its padding of 12 and 6 px.
	titles := dragged_titles(&f)
	if !testing.expect_value(t, len(titles), 3) {return}
	testing.expect_value(t, titles[2].rect.min, pointer - {10, 10} + {0, 32} + {12, 6})
	testing.expect_value(t, titles[2].rect.min.y, 78) // under the tab bar, which ends at y = 66
	// The third tab marks its right edge, where the dragged tab will go: 2 px
	// wide, and as tall as the tab. Paint puts its edges on whole pixels.
	rect: [4]f32
	count, rect = marks(r)
	testing.expect_value(t, count, 1)
	edge := math.round(third.rect.max.x)
	testing.expect_value(t, rect, [4]f32{edge - 2, 34, edge, 66})
	// Nothing has moved yet.
	testing.expect_value(t, tab_titles(&f), "Symbol_Table_3 load_blob_7 emit_edges_12")

	// Once the hover look of the tab the pointer left has faded, a drag that
	// rests runs no frames.
	uitest.advance(&f.h, 1000)
	step(&f)
	r = step(&f)
	testing.expect(t, !r.next.asap, "a drag that rests asks for no frame")
	testing.expect_value(t, len(dragged_titles(&f)), 3)
	// The dragged tab keeps its place at half opacity: its fill, the inactive
	// tab color #2f343e, and its right border, #464b57, at alpha
	// u8(255 * 0.5) = 127.
	fill, border := tab_paint(r, first)
	testing.expect_value(t, fill, ui.Color{0x2f, 0x34, 0x3e, 0x7f})
	testing.expect_value(t, border, ui.Color{0x46, 0x4b, 0x57, 0x7f})

	uitest.send(&f.h, ui.Pointer_Event{kind = .Up, pos = pointer})
	r = step(&f)
	testing.expect_value(t, [3]u32{f.app.docs[0].id, f.app.docs[1].id, f.app.docs[2].id}, [3]u32{1, 2, 0})
	testing.expect_value(t, tab_titles(&f), "load_blob_7 emit_edges_12 Symbol_Table_3")
	testing.expect_value(t, f.app.active_doc, 1) // emit_edges_12, as before
	active, _ := uitest.find(&f.h, {role = .Tab, name = "emit_edges_12"})
	testing.expect(t, active.selected)
	count, _ = marks(r)
	testing.expect_value(t, count, 0)
	testing.expect_value(t, len(dragged_titles(&f)), 2) // the preview went with the drag

	// The window is idle again once the looks under the pointer have settled.
	uitest.advance(&f.h, 1000)
	step(&f)
	r = step(&f)
	testing.expect(t, !r.next.asap)
	testing.expect_value(t, r.next.deadline_ns, i64(0))
	// The drag is over, and its tab, now the third, is opaque again.
	moved, _ := uitest.find(&f.h, {role = .Tab, name = "Symbol_Table_3"})
	fill, border = tab_paint(r, moved)
	testing.expect_value(t, fill.a, 255)
	testing.expect_value(t, border, ui.Color{0x46, 0x4b, 0x57, 0xff})
}

// A tab refuses its own drag, so it shows no mark while it is dragged over
// itself, and a release there moves nothing. The press is 10 px in from the
// first tab's corner, and the pointer then moves 30 px along the tab.
@(test)
a_tab_dragged_over_itself_shows_no_mark_and_stays_where_it_is :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	wb.open_symbol(&f.app, 3) // Symbol_Table_3, the document 0
	wb.open_symbol(&f.app, 7) // load_blob_7, the document 1, which is the active one
	step(&f)

	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {310, 44}})
	step(&f)
	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {340, 50}})
	r := step(&f)
	// The drag is in progress: its preview shows the title once more.
	testing.expect_value(t, len(dragged_titles(&f)), 3)
	for inst in r.draw.instances {
		testing.expect(t, inst.kind != .Rect || inst.color != {0x74, 0xad, 0xe8, 0xff}, "a tab marks itself as the place its own drag goes to")
	}

	uitest.send(&f.h, ui.Pointer_Event{kind = .Up, pos = {340, 50}})
	step(&f)
	testing.expect_value(t, tab_titles(&f), "Symbol_Table_3 load_blob_7")
	testing.expect_value(t, f.app.active_doc, 1) // a drag is no click: the first tab was not activated
}

@(test)
an_idle_window_asks_for_no_frames :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	step(&f)

	r := step(&f) // nothing happened since the previous frame
	testing.expect(t, !r.next.asap, "no animation is running and no work is pending")
	testing.expect_value(t, r.next.deadline_ns, i64(0)) // no timer is armed
	testing.expect(t, !r.present, "an unchanged frame is not presented again")
}

// The status bar is 1280 px wide with 8 px of padding, and its symbol count
// is the label that takes the rest of it, aligned to its end: the count's last
// glyph ends at x = 1272, give or take the side bearing of its "s".
@(test)
the_symbol_count_ends_at_the_right_edge_of_the_status_bar :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	r := step(&f)
	count, found := uitest.find(&f.h, {role = .Label, name = "2000 of 2000 symbols"})
	testing.expect(t, found, "the status bar shows the count")
	testing.expect_value(t, count.rect.max.x, 1272)
	last := [4]f32{}
	for inst in r.draw.instances {
		if inst.kind == .Glyph && inst.rect[1] >= f32(count.rect.min.y) && inst.rect[3] <= f32(count.rect.max.y) + 2 {last = inst.rect}
	}
	testing.expectf(t, last[2] >= 1270 && last[2] <= 1272, "the count's last glyph ends at %v", last[2])
}
