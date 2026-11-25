// Run from odgx/:  odin run examples/graph_view -collection:odgx=. -o:speed
//
// The main canvas: pan and zoom over 50,000 nodes and 150,000 edges with text
// labels, hit-testing of the node under the cursor, and graph data streaming in
// from a background thread while the window stays responsive.
//
// Division of labor:
//   - The application owns the graph, the camera, the spatial index, and the
//     loader thread. Node positions and labels never enter the UI's box tree.
//   - The framework provides a canvas box (input, clipping, a place in paint
//     order), GPU-retained instance buffers drawn under a camera transform, text
//     shaping that can run on any thread, and a waker for background threads.
package graph_view

import "core:fmt"
import "core:math"
import "core:mem"
import "core:sync/chan"
import "core:thread"
import "odgx:draw"
import "odgx:host"
import "odgx:text"
import "odgx:ui"
import example_style "odgx:examples"

NODE_COUNT :: 50_000
EDGES_PER_NODE :: 3 // 150,000 edges
BATCH_NODES :: 2_000 // the loader streams the graph in batches
MAX_MERGES_PER_FRAME :: 4 // a bound on main-thread work per frame
COLUMNS :: 250 // stand-in layout: a grid of nodes
NODE_SIZE :: [2]f32{180, 44}
NODE_STRIDE :: [2]f32{220, 90}
LABEL_SIZE :: 13 // world units, so labels scale with zoom
LABEL_MIN_ZOOM_LOG2 :: -0.7 // labels 8 logical px tall; smaller distance-field text is too soft to read: skip labels
MAX_LABELS :: 1_500 // and never draw more than this many in a frame
ZOOM_PER_SCROLL_PX :: 1.0 / 400.0 // log2 zoom per pixel of scroll
CELL :: 512.0 // spatial grid cell size, world units
// The printable ASCII characters but the space. Those of the names come first,
// because the frame that merges the first batch already shows names. The rest
// take turns, a small letter, a capital, and a sign, so that the costly glyphs
// (g, $, %, &, @, {) do not fall in one frame.
LABEL_CHARACTERS :: "symbol_0123456789" + "aA!cB\"dC#eD$fE%gF&hG'iH(jI)kJ*nK+pL,qM-rN.tO/uP:vQ;wR<xS=zT>U?V@W[X\\Y]Z^`{|}~"
// Distance-field glyphs made ahead in each frame. A glyph takes 0.03 to 1.5 ms,
// so two in a frame that merges a batch keep it under 4 ms. A frame before the
// first batch draws next to nothing and makes more, so that the glyphs of the
// names are ready when the first batch is shown. The window's first frame makes
// none: work added to it made the rest of it take up to 6 ms instead of 0.6.
GLYPHS_PER_FRAME :: 2
GLYPHS_PER_EMPTY_FRAME :: 4

Node :: struct {
	pos:   [2]f32, // world units, top-left corner
	size:  [2]f32,
	label: text.Shaped_Run, // shaped once on the loader thread; independent of size and zoom
}

// One batch of nodes and edges, built entirely on the loader thread.
Batch :: struct {
	first:          u32,
	nodes:          []Node,
	node_instances: []draw.Instance, // world-space rounded rectangles
	edge_instances: []draw.Instance, // world-space lines, width in screen pixels
}

// A uniform grid over world space: the application's own hit-test index.
Grid :: struct {
	cells: map[[2]i32][dynamic]u32,
}

Graph :: struct {
	nodes:      [dynamic]Node,
	edge_count: int,
	grid:       Grid,
	node_layer: draw.Retained, // GPU-resident; frames reference them, never rebuild them
	edge_layer: draw.Retained,
}

View :: struct {
	graph:     Graph,
	camera:    draw.Camera, // the zero camera is the identity: no offset, zoom 1
	hovered:   int, // node index, -1 when none
	selected:  int,
	unmade:    int, // label glyphs not made ahead yet, -1 before the first call
	inbox:     chan.Chan(Batch),
	store:     ^draw.Retained_Store,
	allocator: mem.Allocator, // the graph's, and every batch's: the loader allocates, the main thread frees
}

Loader :: struct {
	out:       chan.Chan(Batch, .Send),
	waker:     ui.Waker, // rings the window's doorbell; carries no data
	fonts:     ^text.Font_Set, // immutable after loading, so threads may share it
	allocator: mem.Allocator, // View.allocator: thread-safe, because two threads use it
}

main :: proc() {
	// The application owns the shared services and hands them to the host, so
	// that its own threads can use the same fonts and colors.
	fonts: text.Font_Set
	if err := text.font_set_load_default(&fonts); err != .None {
		fmt.eprintln("graph: cannot load fonts:", err)
		return
	}
	defer text.font_set_destroy(&fonts)

	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)

	theme := example_style.one_dark()

	h: host.Host
	if err := host.init(&h, {app_name = "graph", fonts = &fonts, store = &store, theme = &theme}); err != nil {
		fmt.eprintln("graph: cannot start:", err)
		return
	}
	defer host.destroy(&h)

	view: View
	if !view_init(&view, &store) {
		fmt.eprintln("graph: cannot allocate the graph layers")
		return
	}
	defer view_destroy(&view)

	window, open_err := host.open_window(&h, {title = "Graph", size = {1400, 900}}, &view, graph_build)
	if open_err != nil {
		fmt.eprintln("graph: cannot open a window:", open_err)
		return
	}

	loader := loader_for(&view, &fonts, host.waker(&h, window))
	worker := thread.create_and_start_with_poly_data(&loader, loader_main)

	if err := host.run(&h); err != nil {
		fmt.eprintln("graph: stopped:", err)
	}

	chan.close(view.inbox) // a loader blocked on a full inbox gets a failed send and stops
	thread.join(worker)
	thread.destroy(worker)
}

// ---------------------------------------------------------------------------
// The frame.
// ---------------------------------------------------------------------------

graph_build :: proc(cx: ^ui.Context, v: ^View) {
	th := &example_style.palette

	// 1. Merge what the loader produced, a bounded amount per frame, so input is
	//    never stuck behind a large merge. This is work, not a reaction to input,
	//    so it is skipped when a frame is being built a second time.
	//    The glyphs of the labels are made the same way, a few in each frame
	//    that runs anyway, before a label needs them. A frame that draws a
	//    glyph not made yet makes it then, so no label waits for this.
	if !ui.settling(cx) {
		if v.unmade != 0 && cx.frame > 1 {
			count := GLYPHS_PER_EMPTY_FRAME if len(v.graph.nodes) == 0 else GLYPHS_PER_FRAME
			v.unmade = text.prepare_sdf_glyphs(cx.desc.text_system, LABEL_CHARACTERS, .Mono, count)
		}
		for _ in 0 ..< MAX_MERGES_PER_FRAME {
			b, ok := chan.try_recv(v.inbox)
			if !ok {break}
			graph_merge(v, b)
		}
	}
	if chan.len(v.inbox) > 0 {
		ui.request_frame(cx) // more is queued: come back next frame, not after the next input
	}

	if ui.canvas(cx, {w = ui.grow(), h = ui.grow(), bg = th.colors.editor_background}) {
		s := ui.interact(cx, {.Hover, .Click, .Drag, .Scroll})
		local := s.pointer - s.rect.min // pointer in canvas space, logical pixels

		// 2. Pan and zoom. The camera is application state; the canvas only
		//    reports what the pointer did. drag_delta is zero until a press
		//    becomes a drag, and it includes the moves just before the release.
		v.camera.offset += s.drag_delta
		// Wheel up zooms in (scroll.y is positive for wheel down). A touchpad
		// pinch zooms too: macOS reports it as s.pinch, Windows as Ctrl+scroll,
		// which lands in the same sum.
		if zoom := s.pinch - s.scroll.y * ZOOM_PER_SCROLL_PX; zoom != 0 {
			draw.camera_zoom_at(&v.camera, local, zoom, min_log2 = -6, max_log2 = 3)
		}

		// 3. Hit-test nodes under the cursor with the application's own index.
		v.hovered = -1
		if s.hovered {
			if n, ok := grid_pick(&v.graph, draw.camera_to_world(v.camera, local)); ok {
				v.hovered = n
			}
		}
		if s.clicked {v.selected = v.hovered}

		// 4. Nodes and edges: two retained layers under one camera transform.
		//    Panning and zooming change one transform; no per-node CPU work.
		xf := draw.camera_xform(v.camera)
		ui.draw_retained(cx, v.graph.edge_layer, xf)
		ui.draw_retained(cx, v.graph.node_layer, xf)

		// 5. Labels: only when legible, only for visible nodes, and at most
		//    MAX_LABELS per frame. They are distance-field glyphs in world space,
		//    so a continuous zoom never rasterizes a new glyph size.
		//    The zoom gate also bounds the walk over the grid: at the smallest
		//    zoom that still shows labels, a 1400 x 900 canvas covers about two
		//    dozen cells, however large the graph is.
		if v.camera.zoom_log2 >= LABEL_MIN_ZOOM_LOG2 {
			visible := draw.camera_visible(v.camera, draw.rect_size(s.rect))
			drawn := 0
			it := grid_iter(&v.graph, visible)
			for id in grid_next(&it) {
				if drawn == MAX_LABELS {break}
				n := &v.graph.nodes[id]
				// A cell reaches past the canvas; its nodes outside it get no label.
				shown := draw.rect_intersect(draw.Rect{n.pos, n.pos + n.size}, visible)
				if shown.min.x >= shown.max.x || shown.min.y >= shown.max.y {continue}
				ui.draw_text_run(cx, &n.label, n.pos + [2]f32{10, 28}, LABEL_SIZE, th.colors.text, xf = xf)
				drawn += 1
			}
		}

		// 6. Hover and selection outlines: a handful of immediate primitives.
		if v.hovered >= 0 {outline(cx, &v.graph.nodes[v.hovered], th.colors.border_focused, xf)}
		if v.selected >= 0 {outline(cx, &v.graph.nodes[v.selected], th.colors.text_accent, xf)}

		// Children of a canvas are ordinary boxes, laid out and painted above it.
		// The fill keeps the counts readable over whatever node lies beneath.
		if ui.h_flex(cx, {pad = ui.pad_all(8), gap = 12, bg = th.colors.editor_background}) {
			// ui.label copies the text into the frame arena, so a stack buffer will do.
			counts: [64]u8
			ui.label(cx, fmt.bprintf(counts[:], "%d nodes  %d edges", len(v.graph.nodes), v.graph.edge_count), {text_size = th.metrics.text_sm, text_color = th.colors.text_muted})
			if len(v.graph.nodes) < NODE_COUNT {
				ui.label(cx, "indexing…", {text_size = th.metrics.text_sm, text_color = th.colors.text_accent})
			}
		}
	}
}

outline :: proc(cx: ^ui.Context, n: ^Node, color: ui.Color, xf: draw.Xform) {
	ui.draw_rect(cx, {n.pos - 3, n.pos + n.size + 3}, {}, radius = 8, border = color, border_w = 2, xf = xf)
}

// Main thread only: copies a batch into the graph and into the retained layers.
// The store keeps a CPU copy and uploads only the written range before the next
// draw, so this is a memcpy, not GPU work.
graph_merge :: proc(v: ^View, b: Batch) {
	g := &v.graph
	assert(int(b.first) == len(g.nodes), "batches arrive in order")
	draw.retained_write(v.store, g.node_layer, len(g.nodes), b.node_instances)
	draw.retained_write(v.store, g.edge_layer, g.edge_count, b.edge_instances)
	for n in b.nodes {
		append(&g.nodes, n)
		grid_insert(&g.grid, n.pos, n.size, u32(len(g.nodes) - 1), v.allocator)
	}
	g.edge_count += len(b.edge_instances)
	// The nodes, and the labels they own, now belong to the graph. Only the
	// batch's arrays are freed here.
	delete(b.nodes, v.allocator)
	delete(b.node_instances, v.allocator)
	delete(b.edge_instances, v.allocator)
}

// Frees a batch the graph never took: its labels are still the batch's to free.
// Safe on any thread, because a shaped run frees with the allocator it was made with.
batch_discard :: proc(b: ^Batch, allocator: mem.Allocator) {
	for &n in b.nodes {text.shaped_run_destroy(&n.label)}
	delete(b.nodes, allocator)
	delete(b.node_instances, allocator)
	delete(b.edge_instances, allocator)
}

// ---------------------------------------------------------------------------
// The loader thread. It stands in for tree-sitter parsing: it produces node
// positions, shapes labels, and builds GPU instances, all off the main thread.
// ---------------------------------------------------------------------------

// The loader of `v`'s graph. Start loader_main with it once the window is open.
loader_for :: proc(v: ^View, fonts: ^text.Font_Set, waker: ui.Waker) -> Loader {
	return {out = chan.as_send(v.inbox), waker = waker, fonts = fonts, allocator = v.allocator}
}

loader_main :: proc(l: ^Loader) {
	shaper := text.shaper_create(l.fonts, l.allocator) // shaping state is per thread; font bytes are shared
	defer text.shaper_destroy(&shaper)

	for first := 0; first < NODE_COUNT; first += BATCH_NODES {
		b := make_batch(l, &shaper, u32(first), min(BATCH_NODES, NODE_COUNT - first))
		if !chan.send(l.out, b) {
			batch_discard(&b, l.allocator)
			return // the window closed
		}
		ui.wake(l.waker) // a doorbell, not a mailbox: the batch travels in the channel
	}
}

make_batch :: proc(l: ^Loader, shaper: ^text.Shaper, first: u32, count: int) -> Batch {
	colors := &example_style.palette.colors
	b := Batch{first = first}
	b.nodes = make([]Node, count, l.allocator)
	b.node_instances = make([]draw.Instance, count, l.allocator)
	b.edge_instances = make([]draw.Instance, count * EDGES_PER_NODE, l.allocator)

	name_buf: [32]u8
	for i in 0 ..< count {
		id := first + u32(i)
		n := &b.nodes[i]
		n.pos = [2]f32{f32(id % COLUMNS), f32(id / COLUMNS)} * NODE_STRIDE
		n.size = NODE_SIZE
		n.label = text.shape(shaper, fmt.bprintf(name_buf[:], "symbol_%d", id), .Mono, l.allocator)
		b.node_instances[i] = draw.rect_instance({n.pos, n.pos + n.size}, colors.element_background, radius = 6, border = colors.border, border_w = 1)

		// Each node links to up to three earlier nodes in the three rows above
		// it (a stand-in for calls, which mostly stay near their caller).
		for e in 0 ..< EDGES_PER_NODE {
			target := id
			if id > 0 {target = id - 1 - scramble(id * EDGES_PER_NODE + u32(e)) % min(id, 3 * COLUMNS)}
			from := n.pos + NODE_SIZE * 0.5
			to := [2]f32{f32(target % COLUMNS), f32(target / COLUMNS)} * NODE_STRIDE + NODE_SIZE * 0.5
			b.edge_instances[i * EDGES_PER_NODE + e] = draw.line_instance(from, to, width_px = 1, color = colors.border_variant)
		}
	}
	return b
}

// A fixed, well-mixed permutation of u32 (Chris Wellons' lowbias32), so the
// stand-in edges look scattered and come out the same on every run.
scramble :: proc(v: u32) -> u32 {
	x := v
	x ~= x >> 16
	x *= 0x7feb352d
	x ~= x >> 15
	x *= 0x846ca68b
	x ~= x >> 16
	return x
}

// ---------------------------------------------------------------------------
// Setup, and the spatial grid. Plain application code.
// ---------------------------------------------------------------------------

// The allocator must be thread-safe: the loader thread allocates each batch
// from it, and the main thread frees it.
view_init :: proc(v: ^View, store: ^draw.Retained_Store, allocator := context.allocator) -> bool {
	v.store = store
	v.allocator = allocator
	v.hovered, v.selected = -1, -1
	v.unmade = -1
	err: draw.Error
	v.graph.node_layer, err = draw.retained_create(store, NODE_COUNT)
	if err != .None {return false}
	v.graph.edge_layer, err = draw.retained_create(store, NODE_COUNT * EDGES_PER_NODE)
	if err != .None {return false}
	inbox, cerr := chan.create(chan.Chan(Batch), 8, allocator)
	if cerr != .None {return false}
	v.inbox = inbox
	// Room for the whole graph up front: a frame's ^Node, and the label it
	// hands the canvas, stays where it is while batches merge.
	nodes, nerr := make([dynamic]Node, 0, NODE_COUNT, allocator)
	if nerr != nil {return false}
	v.graph.nodes = nodes
	v.graph.grid.cells = make(map[[2]i32][dynamic]u32, allocator)
	return true
}

view_destroy :: proc(v: ^View) {
	for {
		b, ok := chan.try_recv(v.inbox)
		if !ok {break}
		batch_discard(&b, v.allocator)
	}
	chan.destroy(v.inbox)
	draw.retained_destroy(v.store, v.graph.node_layer)
	draw.retained_destroy(v.store, v.graph.edge_layer)
	for _, cell in v.graph.grid.cells {delete(cell)}
	delete(v.graph.grid.cells)
	for &n in v.graph.nodes {text.shaped_run_destroy(&n.label)}
	delete(v.graph.nodes)
}

// Floor, not truncation, so cell 0 does not stretch across both sides of 0.
cell_of :: proc(p: [2]f32) -> [2]i32 {
	return {i32(math.floor(p.x / CELL)), i32(math.floor(p.y / CELL))}
}

grid_insert :: proc(g: ^Grid, pos, size: [2]f32, id: u32, allocator: mem.Allocator) {
	lo, hi := cell_of(pos), cell_of(pos + size)
	for y in lo.y ..= hi.y {
		for x in lo.x ..= hi.x {
			key := [2]i32{x, y}
			cell, found := g.cells[key]
			if !found {cell = make([dynamic]u32, 0, 16, allocator)}
			append(&cell, id)
			g.cells[key] = cell
		}
	}
}

grid_pick :: proc(graph: ^Graph, p: [2]f32) -> (id: int, ok: bool) {
	cell, found := graph.grid.cells[cell_of(p)]
	if !found {return -1, false}
	#reverse for n in cell { // later nodes are drawn on top, so test them first
		node := &graph.nodes[n]
		if p.x >= node.pos.x && p.y >= node.pos.y && p.x < node.pos.x + node.size.x && p.y < node.pos.y + node.size.y {
			return int(n), true
		}
	}
	return -1, false
}

// Walks the cells that overlap a world rectangle. A node that spans several of
// them is reported once, from the first of its cells inside the walk, so the
// walk needs no memory of what it has visited.
Grid_Iter :: struct {
	graph:  ^Graph,
	lo, hi: [2]i32,
	at:     [2]i32,
	cell:   []u32,
	index:  int,
}

grid_iter :: proc(graph: ^Graph, world: draw.Rect) -> Grid_Iter {
	lo, hi := cell_of(world.min), cell_of(world.max)
	return {graph = graph, lo = lo, hi = hi, at = lo, cell = grid_cell(&graph.grid, lo)}
}

// The node ids in one cell; empty when nothing was inserted there.
grid_cell :: proc(g: ^Grid, at: [2]i32) -> []u32 {
	cell := g.cells[at] // a missing key yields a nil dynamic array
	return cell[:]
}

grid_next :: proc(it: ^Grid_Iter) -> (id: u32, ok: bool) {
	for {
		for it.index < len(it.cell) {
			n := it.cell[it.index]
			it.index += 1
			node := &it.graph.nodes[n]
			first := cell_of(node.pos)
			first_in_walk := [2]i32{max(first.x, it.lo.x), max(first.y, it.lo.y)}
			if first_in_walk != it.at {continue}
			return n, true
		}
		it.at.x += 1
		if it.at.x > it.hi.x {
			it.at.x = it.lo.x
			it.at.y += 1
			if it.at.y > it.hi.y {return 0, false}
		}
		it.cell = grid_cell(&it.graph.grid, it.at)
		it.index = 0
	}
}
