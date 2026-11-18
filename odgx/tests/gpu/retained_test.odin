package gpu_test

import "core:testing"
import "trellis:draw"
import "trellis:gpu"

GREEN :: draw.Color{0, 255, 0, 255}

// A new layer of the store holding `instances`, written and not yet synced.
retained_layer_of :: proc(t: ^testing.T, store: ^draw.Retained_Store, instances: ..draw.Instance) -> draw.Retained {
	layer, err := draw.retained_create(store, max(len(instances), 1))
	testing.expect_value(t, err, draw.Error.None)
	draw.retained_write(store, layer, 0, instances)
	return layer
}

// A device and an offscreen surface that live across frames, as a host's do.
Offscreen :: struct {
	device:  ^gpu.Device,
	surface: gpu.Surface,
}

offscreen_create :: proc(t: ^testing.T, size: [2]i32, adapter := gpu.Adapter.Software) -> (o: Offscreen, ok: bool) {
	err: gpu.Error
	o.device, err = gpu.device_create({adapter = adapter})
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	o.surface, err = gpu.surface_create(o.device, gpu.Offscreen_Target{size}, size)
	if !testing.expect_value(t, err, gpu.Error.None) {
		gpu.device_destroy(o.device)
		return
	}
	return o, true
}

offscreen_destroy :: proc(o: Offscreen) {
	gpu.device_destroy(o.device)
}

// One frame the way the host draws it: atlas uploads, the retained sync, the
// draw, then a read back. The caller deletes the pixels.
offscreen_frame :: proc(t: ^testing.T, o: Offscreen, list: ^draw.List, store: ^draw.Retained_Store, loc := #caller_location) -> Picture {
	testing.expect_value(t, gpu.upload(o.device, list), gpu.Status.Ok, loc = loc)
	testing.expect_value(t, gpu.retained_sync(o.device, store), gpu.Status.Ok, loc = loc)
	testing.expect_value(t, gpu.render(o.device, o.surface, list), gpu.Status.Ok, loc = loc)
	img, err := gpu.capture(o.device, o.surface)
	testing.expect_value(t, err, gpu.Error.None, loc = loc)
	return {.Capture_List, img}
}

// A 64 x 64 list cleared to blue that draws `layer` whole.
@(private = "file")
retained_scene :: proc(store: ^draw.Retained_Store, layer: draw.Retained) -> draw.List {
	list: draw.List
	draw.list_init(&list, 16)
	draw.list_reset(&list, {64, 64}, BLUE)
	draw.push_retained(&list, store, layer, 0, 0)
	return list
}

// The layer's first rectangle lands on (10, 6) to (26, 14) under the command's
// transform, and the command's clip cuts it at x = 20. The second names clip 9,
// which this list does not hold: the command's clip replaces it. An immediate
// instance after the retained draw keeps its own indices.
@(test)
retained_layer_draws_under_its_command_transform_and_clip :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	second := draw.rect_instance({{0, 8}, {4, 12}}, GREEN)
	second.clip = 9
	layer := retained_layer_of(t, &store, draw.rect_instance({{0, 0}, {8, 4}}, RED), second)

	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {64, 64}, BLUE)
	zoom := draw.push_xform(&list, {scale = 2, offset = {10, 6}})
	cut := draw.push_clip(&list, {{0, 0}, {20, 64}})
	testing.expect(t, draw.push_retained(&list, &store, layer, zoom, cut))
	draw.push(&list, draw.rect_instance({{40, 40}, {50, 50}}, WHITE))

	for renderer in Renderer {
		p := render(t, renderer, &list, &store)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 10, 6, {255, 0, 0, 255})
		expect_pixel(t, p, 19, 13, {255, 0, 0, 255})
		expect_pixel(t, p, 20, 10, {0, 0, 255, 255})
		expect_pixel(t, p, 9, 10, {0, 0, 255, 255})
		expect_pixel(t, p, 10, 22, {0, 255, 0, 255})
		expect_pixel(t, p, 17, 29, {0, 255, 0, 255})
		expect_pixel(t, p, 18, 25, {0, 0, 255, 255})
		expect_pixel(t, p, 40, 40, {255, 255, 255, 255})
		expect_pixel(t, p, 49, 49, {255, 255, 255, 255})
		expect_pixel(t, p, 50, 45, {0, 0, 255, 255})
	}
}

@(test)
a_layer_written_synced_and_written_again_draws_its_newest_content :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer := retained_layer_of(t, &store, draw.rect_instance({{8, 8}, {24, 24}}, RED), draw.rect_instance({{32, 8}, {48, 24}}, RED))
	o, ok := offscreen_create(t, {64, 64})
	if !ok {return}
	defer offscreen_destroy(o)

	list := retained_scene(&store, layer)
	first := offscreen_frame(t, o, &list, &store)
	expect_pixel(t, first, 16, 16, {255, 0, 0, 255})
	expect_pixel(t, first, 40, 16, {255, 0, 0, 255})
	delete(first.img.pixels)
	draw.list_destroy(&list)

	draw.retained_write(&store, layer, 1, {draw.rect_instance({{32, 8}, {48, 24}}, GREEN)})
	list = retained_scene(&store, layer)
	defer draw.list_destroy(&list)
	second := offscreen_frame(t, o, &list, &store)
	expect_pixel(t, second, 16, 16, {255, 0, 0, 255})
	expect_pixel(t, second, 40, 16, {0, 255, 0, 255})
	delete(second.img.pixels)

	// With nothing written since, a sync uploads nothing, so an edit made behind
	// the store's back never reaches the GPU.
	draw.retained_layer(&store, layer).instances[0].color = WHITE
	testing.expect_value(t, gpu.retained_sync(o.device, &store), gpu.Status.Ok)
	third := offscreen_frame(t, o, &list, &store)
	expect_pixel(t, third, 16, 16, {255, 0, 0, 255})
	expect_pixel(t, third, 40, 16, {0, 255, 0, 255})
	delete(third.img.pixels)
}

// capture_list draws on a device of its own, so the write it drew has still
// not reached the live device.
@(test)
a_capture_between_a_write_and_the_next_sync_leaves_the_write_to_the_live_device :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer := retained_layer_of(t, &store, draw.rect_instance({{8, 8}, {24, 24}}, RED))
	o, ok := offscreen_create(t, {64, 64})
	if !ok {return}
	defer offscreen_destroy(o)
	list := retained_scene(&store, layer)
	defer draw.list_destroy(&list)

	before := offscreen_frame(t, o, &list, &store)
	expect_pixel(t, before, 16, 16, {255, 0, 0, 255})
	delete(before.img.pixels)

	draw.retained_write(&store, layer, 0, {draw.rect_instance({{8, 8}, {24, 24}}, GREEN)})
	captured := render(t, .Capture_List, &list, &store)
	expect_pixel(t, captured, 16, 16, {0, 255, 0, 255})
	delete(captured.img.pixels)
	live := offscreen_frame(t, o, &list, &store)
	expect_pixel(t, live, 16, 16, {0, 255, 0, 255})
	delete(live.img.pixels)
}

@(test)
a_destroyed_layer_is_no_longer_drawn_and_its_buffer_is_gone :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer := retained_layer_of(t, &store, draw.rect_instance({{8, 8}, {24, 24}}, RED))
	o, ok := offscreen_create(t, {64, 64})
	if !ok {return}
	defer offscreen_destroy(o)

	list := retained_scene(&store, layer)
	defer draw.list_destroy(&list)
	before := offscreen_frame(t, o, &list, &store)
	expect_pixel(t, before, 16, 16, {255, 0, 0, 255})
	delete(before.img.pixels)
	testing.expect_value(t, o.device.layers[0].generation, u16(1))
	testing.expect_value(t, o.device.layers[0].capacity, 1)
	testing.expect(t, o.device.layers[0].backend != nil)

	// The list was recorded while the layer lived, and still names it.
	draw.retained_destroy(&store, layer)
	testing.expect_value(t, gpu.retained_sync(o.device, &store), gpu.Status.Ok)
	testing.expect_value(t, o.device.layers[0], gpu.Layer_State{})
	after := offscreen_frame(t, o, &list, &store)
	expect_pixel(t, after, 16, 16, {0, 0, 255, 255})
	delete(after.img.pixels)
	reference := render(t, .Reference_Render, &list, &store)
	expect_pixel(t, reference, 16, 16, {0, 0, 255, 255})
	delete(reference.img.pixels)
}
