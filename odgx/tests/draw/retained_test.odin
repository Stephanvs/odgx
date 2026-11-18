package draw_test

import "base:runtime"
import "core:mem"
import "core:testing"
import "trellis:draw"

NODE_A :: draw.Instance{kind = .Rect, rect = {0, 0, 10, 10}, color = {1, 2, 3, 255}}
NODE_B :: draw.Instance{kind = .Rect, rect = {20, 0, 30, 10}, color = {4, 5, 6, 255}}
EDGE :: draw.Instance{kind = .Line, rect = {5, 5, 25, 5}, color = {7, 8, 9, 255}, param = {1, 0}}

@(test)
create_gives_an_empty_clean_layer_with_a_generation_handle :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)

	first, first_err := draw.retained_create(&store, 8)
	second, second_err := draw.retained_create(&store, 3)
	testing.expect_value(t, first_err, draw.Error.None)
	testing.expect_value(t, second_err, draw.Error.None)
	testing.expect_value(t, first, draw.Retained(0x0001_0000)) // slot 0, generation 1
	testing.expect_value(t, second, draw.Retained(0x0001_0001)) // slot 1, generation 1

	l := draw.retained_layer(&store, first)
	if !testing.expect(t, l != nil) {return}
	testing.expect_value(t, len(l.instances), 8)
	testing.expect_value(t, l.count, 0)
	testing.expect_value(t, l.version, u64(0))
	testing.expect_value(t, l.dirty_lo, 0)
	testing.expect_value(t, l.dirty_hi, 0)
	testing.expect_value(t, draw.retained_layer(&store, 0), (^draw.Retained_Layer)(nil))
}

@(test)
writes_widen_the_dirty_range_and_bump_the_version :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 8)
	l := draw.retained_layer(&store, layer)

	draw.retained_write(&store, layer, 0, {NODE_A, NODE_B, EDGE})
	testing.expect_value(t, l.count, 3)
	testing.expect_value(t, l.dirty_lo, 0)
	testing.expect_value(t, l.dirty_hi, 3)
	testing.expect_value(t, l.version, u64(1))
	testing.expect_value(t, l.instances[1], NODE_B)

	draw.retained_mark_synced(l)
	draw.retained_write(&store, layer, 1, {EDGE}) // overwrite
	testing.expect_value(t, l.count, 3)
	testing.expect_value(t, l.dirty_lo, 1)
	testing.expect_value(t, l.dirty_hi, 2)
	testing.expect_value(t, l.version, u64(2))
	testing.expect_value(t, l.instances[1], EDGE)

	draw.retained_write(&store, layer, 3, {NODE_A, NODE_A}) // append while still dirty
	testing.expect_value(t, l.count, 5)
	testing.expect_value(t, l.dirty_lo, 1)
	testing.expect_value(t, l.dirty_hi, 5)
	testing.expect_value(t, l.version, u64(3))

	draw.retained_write(&store, layer, 5, {}) // nothing written
	testing.expect_value(t, l.count, 5)
	testing.expect_value(t, l.version, u64(3))
}

@(test)
mark_synced_cleans_the_layer_and_keeps_what_it_draws :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 8)
	l := draw.retained_layer(&store, layer)
	draw.retained_write(&store, layer, 0, {NODE_A, NODE_B, EDGE})

	draw.retained_mark_synced(l)
	testing.expect_value(t, [2]int{l.dirty_lo, l.dirty_hi}, [2]int{0, 0})
	testing.expect_value(t, l.count, 3)
	testing.expect_value(t, l.version, u64(1))
	testing.expect_value(t, l.instances[2], EDGE)

	draw.retained_mark_synced(l) // a second sync with nothing written
	testing.expect_value(t, [2]int{l.dirty_lo, l.dirty_hi}, [2]int{0, 0})

	// Only what was written after the sync is dirty again.
	draw.retained_write(&store, layer, 2, {NODE_A, NODE_A})
	testing.expect_value(t, [2]int{l.dirty_lo, l.dirty_hi}, [2]int{2, 4})
	testing.expect_value(t, l.version, u64(2))
}

@(test)
writing_the_same_batch_twice_leaves_the_same_layer :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 4)
	l := draw.retained_layer(&store, layer)

	draw.retained_write(&store, layer, 0, {NODE_A, EDGE})
	draw.retained_write(&store, layer, 0, {NODE_A, EDGE})
	testing.expect_value(t, l.count, 2)
	testing.expect_value(t, l.instances[0], NODE_A)
	testing.expect_value(t, l.instances[1], EDGE)
	testing.expect_value(t, l.dirty_lo, 0)
	testing.expect_value(t, l.dirty_hi, 2)
}

@(test)
truncate_shrinks_the_count_and_the_dirty_range :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 8)
	l := draw.retained_layer(&store, layer)

	draw.retained_write(&store, layer, 0, {NODE_A, NODE_A, NODE_A, NODE_A, NODE_A})
	draw.retained_mark_synced(l)
	draw.retained_write(&store, layer, 1, {NODE_B, NODE_B, NODE_B, NODE_B})
	draw.retained_truncate(&store, layer, 3)
	testing.expect_value(t, l.count, 3)
	testing.expect_value(t, l.dirty_lo, 1)
	testing.expect_value(t, l.dirty_hi, 3)
	testing.expect_value(t, l.version, u64(3))

	draw.retained_mark_synced(l)
	draw.retained_write(&store, layer, 3, {EDGE})
	draw.retained_truncate(&store, layer, 2)
	testing.expect_value(t, l.count, 2)
	testing.expect_value(t, l.dirty_lo, 0) // the only dirty instance is gone: clean
	testing.expect_value(t, l.dirty_hi, 0)

	draw.retained_truncate(&store, layer, 2)
	testing.expect_value(t, l.version, u64(5))
}

@(test)
destroy_makes_the_handle_stale_and_frees_the_slot :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)

	first, _ := draw.retained_create(&store, 4)
	draw.retained_write(&store, first, 0, {NODE_A})
	draw.retained_destroy(&store, first)
	testing.expect_value(t, draw.retained_layer(&store, first), (^draw.Retained_Layer)(nil))

	second, err := draw.retained_create(&store, 2)
	testing.expect_value(t, err, draw.Error.None)
	testing.expect_value(t, second, draw.Retained(0x0002_0000)) // slot 0 again, next generation
	testing.expect_value(t, draw.retained_layer(&store, first), (^draw.Retained_Layer)(nil))
	l := draw.retained_layer(&store, second)
	if !testing.expect(t, l != nil) {return}
	testing.expect_value(t, l.count, 0)
	testing.expect_value(t, len(l.instances), 2)

	draw.retained_destroy(&store, 0)
	testing.expect_value(t, draw.retained_layer(&store, second), l)
}

// A generation that came around again would revive every stale handle to the
// slot, and a frame drawing the new layer could hash equal to one drawing the old.
@(test)
a_slot_is_retired_when_its_generations_run_out :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)

	first, _ := draw.retained_create(&store, 1)
	testing.expect_value(t, first, draw.Retained(0x0001_0000))
	draw.retained_destroy(&store, first)
	last: draw.Retained
	for _ in 0 ..< 65_534 {
		last, _ = draw.retained_create(&store, 1)
		draw.retained_destroy(&store, last)
	}
	testing.expect_value(t, last, draw.Retained(0xFFFF_0000)) // slot 0, its last generation

	next, err := draw.retained_create(&store, 1)
	testing.expect_value(t, err, draw.Error.None)
	testing.expect_value(t, next, draw.Retained(0x0001_0001)) // slot 1: slot 0 is retired
	testing.expect_value(t, draw.retained_layer(&store, first), (^draw.Retained_Layer)(nil))
}

@(test)
create_reports_full_store_and_failed_allocation :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layers: [draw.RETAINED_MAX_LAYERS]draw.Retained
	for &layer in layers {
		err: draw.Error
		layer, err = draw.retained_create(&store, 1)
		testing.expect_value(t, err, draw.Error.None)
	}
	extra, full := draw.retained_create(&store, 1)
	testing.expect_value(t, full, draw.Error.Too_Many_Layers)
	testing.expect_value(t, extra, draw.Retained(0))

	draw.retained_destroy(&store, layers[5])
	reused, err := draw.retained_create(&store, 1)
	testing.expect_value(t, err, draw.Error.None)
	testing.expect_value(t, reused, draw.Retained(0x0002_0005))

	backing: [256]u8
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])
	small: draw.Retained_Store
	draw.retained_store_init(&small, mem.arena_allocator(&arena))
	none, oom := draw.retained_create(&small, 100)
	testing.expect_value(t, oom, draw.Error.Out_Of_Memory)
	testing.expect_value(t, none, draw.Retained(0))
}

@(test)
mark_all_dirty_covers_every_live_layer :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	full, _ := draw.retained_create(&store, 8)
	empty, _ := draw.retained_create(&store, 8)
	draw.retained_write(&store, full, 0, {NODE_A, NODE_B, EDGE, EDGE})
	draw.retained_mark_synced(draw.retained_layer(&store, full))

	draw.retained_mark_all_dirty(&store)
	testing.expect_value(t, draw.retained_layer(&store, full).dirty_lo, 0)
	testing.expect_value(t, draw.retained_layer(&store, full).dirty_hi, 4)
	testing.expect_value(t, draw.retained_layer(&store, empty).dirty_lo, 0)
	testing.expect_value(t, draw.retained_layer(&store, empty).dirty_hi, 0)
}

@(test)
extent_is_the_largest_coordinate_ever_written :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 4)
	l := draw.retained_layer(&store, layer)

	draw.retained_write(&store, layer, 0, {draw.rect_instance({{-300, 5}, {10, 20}}, {})})
	testing.expect_value(t, l.extent, f32(300))
	draw.retained_write(&store, layer, 0, {draw.line_instance({1, 1}, {2, 400}, 1, {})})
	testing.expect_value(t, l.extent, f32(400))
	draw.retained_write(&store, layer, 0, {NODE_A})
	draw.retained_truncate(&store, layer, 0)
	testing.expect_value(t, l.extent, f32(400))
}

@(test)
a_layer_at_the_coordinate_limit_draws :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)

	layer, _ := draw.retained_create(&store, 1)
	draw.retained_write(&store, layer, 0, {draw.rect_instance({{-1 << 20, 0}, {0, 10}}, {})})
	draw.list_reset(&list, {800, 600}, {})
	xform := draw.push_xform(&list, {scale = 2}) // 2^20 * 2 = RETAINED_COORD_LIMIT
	draw.push_retained(&list, &store, layer, xform, 0)
	testing.expect_value(t, len(list.cmds), 1)
}

// The tests below end in an assertion, so their deferred frees never run. They
// allocate from the heap directly to keep the per-test leak check out of it.

@(test)
a_layer_past_the_coordinate_limit_asserts :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store, runtime.heap_allocator())
	list: draw.List
	draw.list_init(&list, 16, runtime.heap_allocator())

	layer, _ := draw.retained_create(&store, 1)
	draw.retained_write(&store, layer, 0, {draw.rect_instance({{-1 << 20, 0}, {0, 10}}, {})})
	draw.list_reset(&list, {800, 600}, {})
	xform := draw.push_xform(&list, {scale = 4})
	testing.expect_assert(t, "retained layer too far from the world origin for this zoom: see retained.odin")
	draw.push_retained(&list, &store, layer, xform, 0)
}

@(test)
writing_through_a_stale_handle_asserts :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store, runtime.heap_allocator())
	layer, _ := draw.retained_create(&store, 1)
	draw.retained_destroy(&store, layer)
	testing.expect_assert(t, "stale retained handle")
	draw.retained_write(&store, layer, 0, {NODE_A})
}
