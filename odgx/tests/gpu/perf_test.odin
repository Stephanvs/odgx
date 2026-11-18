package gpu_test

import "core:log"
import "core:slice"
import "core:testing"
import "core:time"
import "trellis:draw"
import "trellis:gpu"

PERF_COLUMNS :: 250
PERF_ROWS :: 200 // 50,000 nodes and 150,000 edges, three per node
PERF_NODE_SIZE :: [2]f32{180, 44}
PERF_NODE_STRIDE :: [2]f32{220, 90}
PERF_TARGET :: [2]i32{1920, 1080}
PERF_FRAMES :: 120
PERF_ROUNDS :: 3

// The graph_view example's graph: a grid of rounded nodes, each with an edge
// to its right, lower, and lower-right neighbors (wrapping at the grid's edge).
@(private = "file")
perf_graph :: proc(t: ^testing.T, store: ^draw.Retained_Store) -> (nodes, edges: draw.Retained) {
	node_instances := make([]draw.Instance, PERF_COLUMNS * PERF_ROWS)
	defer delete(node_instances)
	edge_instances := make([]draw.Instance, 3 * PERF_COLUMNS * PERF_ROWS)
	defer delete(edge_instances)
	center := PERF_NODE_SIZE / 2
	at :: proc(column, row: int) -> [2]f32 {return {f32(column % PERF_COLUMNS), f32(row % PERF_ROWS)} * PERF_NODE_STRIDE}
	for row in 0 ..< PERF_ROWS {
		for column in 0 ..< PERF_COLUMNS {
			i := row * PERF_COLUMNS + column
			p := at(column, row)
			node_instances[i] = draw.rect_instance({p, p + PERF_NODE_SIZE}, draw.hex(0xFFFFFFFF), radius = 8, border = draw.hex(0x57606AFF), border_w = 1.5)
			for neighbor, k in ([3][2]int{{column + 1, row}, {column, row + 1}, {column + 1, row + 1}}) {
				edge_instances[3 * i + k] = draw.line_instance(p + center, at(neighbor.x, neighbor.y) + center, 1.5, draw.hex(0x8C959FFF))
			}
		}
	}
	nodes_err, edges_err: draw.Error
	nodes, nodes_err = draw.retained_create(store, len(node_instances))
	edges, edges_err = draw.retained_create(store, len(edge_instances))
	testing.expect_value(t, [2]draw.Error{nodes_err, edges_err}, [2]draw.Error{.None, .None})
	draw.retained_write(store, nodes, 0, node_instances)
	draw.retained_write(store, edges, 0, edge_instances)
	return
}

// The camera that fits the whole graph in the target, every instance on
// screen, moved by `t` in [0, 1]: a pan of 100 px and a zoom in to 1.1 times
// the fit, which keeps nearly every instance on screen.
@(private = "file")
perf_camera :: proc(t: f32) -> draw.Xform {
	extent := [2]f32{PERF_COLUMNS, PERF_ROWS} * PERF_NODE_STRIDE
	fit := min(f32(PERF_TARGET.x) / extent.x, f32(PERF_TARGET.y) / extent.y)
	return {scale = fit * (1 + 0.1 * t), offset = {-100 * t, -40 * t}}
}

// A measurement, not a gate: one frame of the graph_view graph at 1920 x 1080
// on the hardware adapter, with the camera still and moving. render's own time
// is the CPU cost of a frame. The GPU's is the wall time of PERF_FRAMES frames
// ended by a read back, less the time of a read back alone.
@(test)
time_a_frame_of_50_000_rects_and_150_000_lines :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	nodes, edges := perf_graph(t, &store)
	o, ok := offscreen_create(t, PERF_TARGET, .Hardware)
	if !ok {return}
	defer offscreen_destroy(o)

	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	record :: proc(list: ^draw.List, store: ^draw.Retained_Store, nodes, edges: draw.Retained, camera: draw.Xform) {
		draw.list_reset(list, PERF_TARGET, GRAPH_BACKGROUND)
		xform := draw.push_xform(list, camera)
		draw.push_retained(list, store, edges, xform, 0)
		draw.push_retained(list, store, nodes, xform, 0)
	}

	sync_start := time.tick_now()
	testing.expect_value(t, gpu.retained_sync(o.device, &store), gpu.Status.Ok)
	record(&list, &store, nodes, edges, perf_camera(0))
	testing.expect_value(t, gpu.render(o.device, o.surface, &list), gpu.Status.Ok)
	first, _ := gpu.capture(o.device, o.surface)
	delete(first.pixels)
	log.infof("first frame with the sync of 200,000 instances: %v", time.tick_since(sync_start))

	readback_start := time.tick_now()
	idle, _ := gpu.capture(o.device, o.surface)
	delete(idle.pixels)
	readback := time.tick_since(readback_start)

	// Per frame: the wall time, and the CPU time of recording, syncing, and rendering.
	time_frames :: proc(t: ^testing.T, o: Offscreen, list: ^draw.List, store: ^draw.Retained_Store, nodes, edges: draw.Retained, moving: bool, readback: time.Duration) -> (wall, cpu: time.Duration) {
		start := time.tick_now()
		for frame in 0 ..< PERF_FRAMES {
			frame_start := time.tick_now()
			record(list, store, nodes, edges, perf_camera(f32(frame) / PERF_FRAMES if moving else 0))
			testing.expect_value(t, gpu.retained_sync(o.device, store), gpu.Status.Ok)
			testing.expect_value(t, gpu.render(o.device, o.surface, list), gpu.Status.Ok)
			cpu += time.tick_since(frame_start)
		}
		last, _ := gpu.capture(o.device, o.surface)
		delete(last.pixels)
		return (time.tick_since(start) - readback) / PERF_FRAMES, cpu / PERF_FRAMES
	}

	time_frames(t, o, &list, &store, nodes, edges, false, readback)
	for moving in ([2]bool{false, true}) {
		walls, cpus: [PERF_ROUNDS]time.Duration
		for round in 0 ..< PERF_ROUNDS {walls[round], cpus[round] = time_frames(t, o, &list, &store, nodes, edges, moving, readback)}
		slice.sort(walls[:])
		slice.sort(cpus[:])
		log.infof("camera %s: %v per frame of wall time, %v of it on the CPU (medians of %d rounds of %d frames; a read back alone takes %v)", "moving" if moving else "still", walls[PERF_ROUNDS / 2], cpus[PERF_ROUNDS / 2], PERF_ROUNDS, PERF_FRAMES, readback)
	}
}
