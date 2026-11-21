// Run from odgx/:  odin test examples/graph_view_test -collection:odgx=. -out:build/test-graph_view_test.exe
//
// Drives the build procedure of graph_view.odin with synthetic input and its
// real loader thread: no window, no GPU, no OS. The graph streams in over the
// example's channel exactly as it does in the window.
package graph_view_test

import "core:mem"
import "core:strings"
import "core:sync/chan"
import "core:testing"
import "core:thread"
import "core:time"
import "odgx:draw"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"
import graph "../graph_view"

SIZE :: ui.Logical{800, 500}

// Long enough for a debug build on a loaded machine; a healthy load takes a
// fraction of it.
LOAD_TIMEOUT :: 120 * time.Second

// Points into itself once started: keep it where it is until stop.
Fixture :: struct {
	store:  draw.Retained_Store,
	h:      uitest.Harness,
	view:   graph.View,
	loader: graph.Loader,
	worker: ^thread.Thread,
}

start :: proc(t: ^testing.T, f: ^Fixture) {
	draw.retained_store_init(&f.store)
	fixtures.init(&f.h, {size = SIZE, store = &f.store})
	ensure(graph.view_init(&f.view, &f.store), "graph_view_test: the graph layers do not allocate")
	// No window to wake: the test runs frames until the graph is in.
	f.loader = graph.loader_for(&f.view, &f.h.fonts, &f.h.theme, {})
	f.worker = thread.create_and_start_with_poly_data(&f.loader, graph.loader_main)
}

stop :: proc(f: ^Fixture) {
	chan.close(f.view.inbox)
	thread.join(f.worker)
	thread.destroy(f.worker)
	graph.view_destroy(&f.view)
	uitest.destroy(&f.h)
	draw.retained_store_destroy(&f.store)
}

step :: proc(f: ^Fixture) -> ui.Frame_Result {
	return uitest.run(&f.h, &f.view, graph.graph_build)
}

// Runs frames until every batch has merged. False when the loader has not
// delivered the whole graph within LOAD_TIMEOUT.
load :: proc(f: ^Fixture) -> bool {
	started := time.tick_now()
	for len(f.view.graph.nodes) < graph.NODE_COUNT {
		if time.tick_since(started) > LOAD_TIMEOUT {return false}
		step(f)
		if chan.len(f.view.inbox) == 0 {time.sleep(time.Millisecond)}
	}
	step(f) // the frame after the last merge, which no longer says "indexing…"
	return true
}

@(test)
the_node_under_the_pointer_is_hovered_while_a_drag_pans_and_a_scroll_zooms_about_it :: proc(t: ^testing.T) {
	f: Fixture
	start(t, &f)
	defer stop(&f)
	if !testing.expect(t, load(&f), "the loader delivers the whole graph") {return}

	testing.expect_value(t, f.view.graph.edge_count, 150_000)
	_, counted := uitest.find(&f.h, {role = .Label, name = "50000 nodes  150000 edges"})
	testing.expect(t, counted, "the canvas's child row shows the counts")
	_, indexing := uitest.find(&f.h, {role = .Label, name = "indexing…"})
	testing.expect(t, !indexing, "nothing is left to index")

	// The canvas fills the window and the camera starts at the identity, so a
	// window point is a world point. Node 251 is column 1 of row 1: (220, 90)
	// to (400, 134).
	uitest.pointer_move(&f.h, {310, 112})
	step(&f)
	testing.expect_value(t, f.view.hovered, 251)

	// The node moves with the camera and stays under the pointer.
	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {310, 112}})
	uitest.pointer_move(&f.h, {360, 137})
	uitest.pointer_move(&f.h, {410, 162})
	uitest.send(&f.h, ui.Pointer_Event{kind = .Up, pos = {410, 162}})
	step(&f)
	testing.expect_value(t, f.view.camera, draw.Camera{offset = {100, 50}})
	testing.expect_value(t, f.view.hovered, 251)
	testing.expect_value(t, f.view.selected, -1) // a drag is no click

	// 400 px of wheel toward the user doubles the zoom. World (310, 112) stays
	// at the pointer: offset = (410, 162) - 2 * (310, 112).
	uitest.scroll(&f.h, {410, 162}, {0, -400})
	step(&f)
	testing.expect_value(t, f.view.camera, draw.Camera{offset = {-210, -62}, zoom_log2 = 1})
	testing.expect_value(t, f.view.hovered, 251)

	// Edges, then nodes: one command each, under the camera composed with the
	// window. The layers hold the whole graph.
	dump := uitest.dump_draw(&f.h, context.temp_allocator)
	testing.expectf(t, strings.contains(dump, "Xform 1 scale 2 offset -210 -62\n"), "the camera's transform:\n%s", dump)
	testing.expectf(
		t,
		strings.contains(dump, "Retained layer 10001 count 150000 xform 1 clip 0\nRetained layer 10000 count 50000 xform 1 clip 0\n"),
		"both layers, edges first:\n%s",
		dump,
	)

	uitest.click_at(&f.h, {410, 162})
	step(&f)
	testing.expect_value(t, f.view.selected, 251)
}

@(test)
a_warm_frame_allocates_nothing_outside_the_frame_arena :: proc(t: ^testing.T) {
	f: Fixture
	start(t, &f)
	defer stop(&f)
	if !testing.expect(t, load(&f), "the loader delivers the whole graph") {return}

	gestures :: proc(f: ^Fixture) {
		uitest.pointer_move(&f.h, {310, 112})
		step(f)
		uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {310, 112}})
		for x in 0 ..< 8 {
			uitest.pointer_move(&f.h, {310 + 20 * f32(x + 1), 112 + 5 * f32(x + 1)})
			step(f)
		}
		uitest.send(&f.h, ui.Pointer_Event{kind = .Up, pos = {470, 152}})
		step(f)
		for _ in 0 ..< 4 {
			uitest.scroll(&f.h, {470, 152}, {0, -100})
			step(f)
		}
		uitest.scroll(&f.h, {470, 152}, {0, 400})
		step(f)
	}
	gestures(&f) // the first frame of each kind sizes the arena's lists and rasterizes glyphs

	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	{
		context.allocator = mem.tracking_allocator(&tracker)
		context.temp_allocator = mem.tracking_allocator(&tracker)
		gestures(&f)
	}
	testing.expect_value(t, tracker.total_allocation_count, 0)
	shown := 0
	for _, entry in tracker.allocation_map {
		if shown == 5 {break}
		testing.expectf(t, false, "allocated %d bytes at %v", entry.size, entry.location)
		shown += 1
	}
}
