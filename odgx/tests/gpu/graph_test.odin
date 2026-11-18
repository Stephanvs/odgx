package gpu_test

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:testing"
import "trellis:draw"
import "trellis:gpu"
import "trellis:text"

CAPTURE_DIR :: "build/captures"

GRAPH_COLUMNS :: 4
GRAPH_ROWS :: 3
GRAPH_NODE_SIZE :: [2]f32{110, 40}
GRAPH_NODE_STRIDE :: [2]f32{150, 90}
GRAPH_LABEL_SIZE :: 13 // world units, so labels zoom with the camera
GRAPH_SIZE :: [2]i32{640, 320}
GRAPH_BACKGROUND :: draw.Color{246, 248, 250, 255}

// A small graph drawn the way the canvas draws one: edges and nodes in two
// retained layers, and node labels as immediate distance-field glyphs under
// the same camera transform.
Graph :: struct {
	store:        draw.Retained_Store,
	nodes, edges: draw.Retained,
	fonts:        text.Font_Set,
	sys:          text.System,
}

graph_node_at :: proc(column, row: int) -> [2]f32 {
	return {f32(column), f32(row)} * GRAPH_NODE_STRIDE
}

graph_init :: proc(t: ^testing.T, g: ^Graph) -> bool {
	testing.expect_value(t, text.font_set_load_default(&g.fonts, false), text.Error.None) or_return
	testing.expect_value(t, text.system_init(&g.sys, &g.fonts), text.Error.None) or_return
	draw.retained_store_init(&g.store)

	nodes: [GRAPH_COLUMNS * GRAPH_ROWS]draw.Instance
	edges: [dynamic]draw.Instance
	defer delete(edges)
	center := GRAPH_NODE_SIZE / 2
	for row in 0 ..< GRAPH_ROWS {
		for column in 0 ..< GRAPH_COLUMNS {
			at := graph_node_at(column, row)
			fill := draw.hex(0xFFFFFFFF) if (row + column) % 2 == 0 else draw.hex(0xDDF4FFFF)
			nodes[row * GRAPH_COLUMNS + column] = draw.rect_instance({at, at + GRAPH_NODE_SIZE}, fill, radius = 8, border = draw.hex(0x57606AFF), border_w = 1.5)
			edge_color := draw.hex(0x8C959FFF)
			if column + 1 < GRAPH_COLUMNS {append(&edges, draw.line_instance(at + center, graph_node_at(column + 1, row) + center, 1.5, edge_color))}
			if row + 1 < GRAPH_ROWS {append(&edges, draw.line_instance(at + center, graph_node_at(column, row + 1) + center, 1.5, edge_color))}
			if column + 1 < GRAPH_COLUMNS && row + 1 < GRAPH_ROWS {
				append(&edges, draw.line_instance(at + center, graph_node_at(column + 1, row + 1) + center, 2, draw.hex(0xCF222EFF)))
			}
			if column + 2 < GRAPH_COLUMNS && row + 1 < GRAPH_ROWS {
				append(&edges, draw.line_instance(at + center, graph_node_at(column + 2, row + 1) + center, 1, draw.hex(0x1A7F37FF)))
			}
		}
	}
	err: draw.Error
	g.nodes, err = draw.retained_create(&g.store, len(nodes))
	testing.expect_value(t, err, draw.Error.None) or_return
	g.edges, err = draw.retained_create(&g.store, len(edges))
	testing.expect_value(t, err, draw.Error.None) or_return
	draw.retained_write(&g.store, g.nodes, 0, nodes[:])
	draw.retained_write(&g.store, g.edges, 0, edges[:])
	return true
}

graph_destroy :: proc(g: ^Graph) {
	draw.retained_store_destroy(&g.store)
	text.system_destroy(&g.sys)
	text.font_set_destroy(&g.fonts)
}

// One frame of the graph under the camera `camera`: edges, then nodes, then
// the labels. The list carries every atlas page it samples.
graph_list :: proc(t: ^testing.T, g: ^Graph, camera: draw.Xform) -> draw.List {
	list: draw.List
	draw.list_init(&list, 1024)
	draw.list_reset(&list, GRAPH_SIZE, GRAPH_BACKGROUND)
	xform := draw.push_xform(&list, camera)
	testing.expect(t, draw.push_retained(&list, &g.store, g.edges, xform, 0))
	testing.expect(t, draw.push_retained(&list, &g.store, g.nodes, xform, 0))
	text.begin_frame(&g.sys)
	for row in 0 ..< GRAPH_ROWS {
		for column in 0 ..< GRAPH_COLUMNS {
			label := fmt.tprintf("Node %d", row * GRAPH_COLUMNS + column)
			run := text.shape_cached(&g.sys, label, .Ui)
			pen := graph_node_at(column, row) + {12, 25}
			testing.expect_value(t, push_sdf_run(&list, &g.sys, run, GRAPH_LABEL_SIZE, pen, draw.hex(0x1F2328FF), xform), 0)
		}
	}
	text.atlas_mark_all_dirty(&g.sys)
	text.flush_uploads(&g.sys, &list)
	text.end_frame(&g.sys)
	return list
}

// Zoom 1 shows the whole graph. Zoom 4 centers node 5, at column 1 and row 1.
@(rodata)
GRAPH_CAMERAS := [2]struct {
	zoom:   int,
	camera: draw.Xform,
}{{1, {scale = 1, offset = {20, 20}}}, {4, {scale = 4, offset = {320 - 205 * 4, 160 - 110 * 4}}}}

// Writes build/captures/retained-zoom-1.png and retained-zoom-4.png from the
// Direct3D backend for a person to look at.
@(test)
renderers_agree_on_a_retained_graph_at_zoom_1_and_4 :: proc(t: ^testing.T) {
	g: Graph
	defer graph_destroy(&g)
	if !graph_init(t, &g) {return}
	os.make_directory_all(CAPTURE_DIR)
	for view in GRAPH_CAMERAS {
		list := graph_list(t, &g, view.camera)
		defer draw.list_destroy(&list)
		expect_renderers_agree(t, fmt.tprintf("retained graph at zoom %d", view.zoom), &list, &g.store)

		img, err := gpu.capture_list(&list, &g.store)
		if !testing.expect_value(t, err, gpu.Error.None) {continue}
		defer delete(img.pixels)
		path := fmt.tprintf("%s/retained-zoom-%d.png", CAPTURE_DIR, view.zoom)
		testing.expectf(t, png.save_to_file(path, &img) == nil, "cannot write %s", path)
	}
}
