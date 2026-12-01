package draw_test

import "core:mem"
import "core:testing"
import "odgx:draw"

DOT :: draw.Instance{kind = .Rect, rect = {1, 1, 2, 2}, color = {255, 255, 255, 255}}

@(test)
reset_puts_the_whole_target_and_identity_at_index_0 :: proc(t: ^testing.T) {
	l: draw.List
	testing.expect_value(t, draw.list_init(&l, 16), mem.Allocator_Error.None)
	defer draw.list_destroy(&l)

	draw.list_reset(&l, {800, 600}, draw.hex(0x202020FF))
	draw.push_clip(&l, {{10, 10}, {20, 20}})
	draw.push_xform(&l, {scale = 2})
	draw.push(&l, DOT)

	draw.list_reset(&l, {1024, 768}, draw.hex(0x101010FF))
	testing.expect_value(t, len(l.cmds), 0)
	testing.expect_value(t, len(l.instances), 0)
	testing.expect_value(t, len(l.clips), 1)
	testing.expect_value(t, l.clips[0], draw.Rect{{0, 0}, {1024, 768}})
	testing.expect_value(t, len(l.xforms), 1)
	testing.expect_value(t, l.xforms[0], draw.Xform{scale = 1})
	testing.expect_value(t, l.size_px, [2]i32{1024, 768})
	testing.expect_value(t, l.clear, draw.Color{0x10, 0x10, 0x10, 0xFF})
}

@(test)
consecutive_equal_clips_share_an_index :: proc(t: ^testing.T) {
	l: draw.List
	draw.list_init(&l, 16)
	defer draw.list_destroy(&l)
	draw.list_reset(&l, {800, 600}, {})

	panel := draw.Rect{{10, 10}, {100, 100}}
	button := draw.Rect{{20, 20}, {50, 40}}
	testing.expect_value(t, draw.push_clip(&l, {{0, 0}, {800, 600}}), draw.Clip_Index(0))
	testing.expect_value(t, draw.push_clip(&l, panel), draw.Clip_Index(1))
	testing.expect_value(t, draw.push_clip(&l, panel), draw.Clip_Index(1))
	testing.expect_value(t, draw.push_clip(&l, button), draw.Clip_Index(2))
	testing.expect_value(t, draw.push_clip(&l, panel), draw.Clip_Index(3))
	testing.expect_value(t, len(l.clips), 4)
	testing.expect_value(t, l.clips[2], button)
	testing.expect_value(t, l.clips[3], panel)
}

@(test)
consecutive_equal_transforms_share_an_index :: proc(t: ^testing.T) {
	l: draw.List
	draw.list_init(&l, 16)
	defer draw.list_destroy(&l)
	draw.list_reset(&l, {800, 600}, {})

	zoomed := draw.Xform{scale = 2, offset = {5, 5}}
	testing.expect_value(t, draw.push_xform(&l, draw.XFORM_IDENTITY), draw.Xform_Index(0))
	testing.expect_value(t, draw.push_xform(&l, zoomed), draw.Xform_Index(1))
	testing.expect_value(t, draw.push_xform(&l, zoomed), draw.Xform_Index(1))
	testing.expect_value(t, draw.push_xform(&l, {scale = 0.5}), draw.Xform_Index(2))
	testing.expect_value(t, draw.push_xform(&l, zoomed), draw.Xform_Index(3))
	testing.expect_value(t, len(l.xforms), 4)
	testing.expect_value(t, l.xforms[2], draw.Xform{scale = 0.5})
}

@(test)
push_refuses_instances_past_max_instances :: proc(t: ^testing.T) {
	l: draw.List
	draw.list_init(&l, 2)
	defer draw.list_destroy(&l)
	draw.list_reset(&l, {800, 600}, {})

	testing.expect_value(t, draw.push(&l, DOT), true)
	testing.expect_value(t, draw.push(&l, DOT), true)
	testing.expect_value(t, draw.push(&l, DOT), false)
	testing.expect_value(t, len(l.instances), 2)
	testing.expect_value(t, len(l.cmds), 1)
	testing.expect_value(t, l.cmds[0], draw.Cmd(draw.Cmd_Instances{first = 0, count = 2}))
}

@(test)
a_retained_draw_splits_the_immediate_runs_in_paint_order :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 4)
	draw.retained_write(&store, layer, 0, {NODE_A, NODE_B, EDGE})

	l: draw.List
	draw.list_init(&l, 16)
	defer draw.list_destroy(&l)
	draw.list_reset(&l, {800, 600}, {})
	clip := draw.push_clip(&l, {{0, 0}, {400, 300}})
	xform := draw.push_xform(&l, {scale = 2, offset = {10, 0}})

	draw.push(&l, DOT)
	draw.push(&l, DOT)
	draw.push_retained(&l, &store, layer, xform, clip)
	draw.push(&l, DOT)

	testing.expect_value(t, len(l.cmds), 3)
	testing.expect_value(t, l.cmds[0], draw.Cmd(draw.Cmd_Instances{first = 0, count = 2}))
	testing.expect_value(
		t,
		l.cmds[1],
		draw.Cmd(draw.Cmd_Retained{layer = layer, first = 0, count = 3, xform = 1, clip = 1, opacity = 1, version = 1}),
	)
	testing.expect_value(t, l.cmds[2], draw.Cmd(draw.Cmd_Instances{first = 2, count = 1}))
}

@(test)
building_a_frame_allocates_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 1)

	l: draw.List
	draw.list_init(&l, 1_000, mem.tracking_allocator(&track))
	defer draw.list_destroy(&l)
	draw.list_reset(&l, {800, 600}, {})

	allocations_after_init := track.total_allocation_count
	for _ in 0 ..< 500 {
		draw.push_retained(&l, &store, layer, 0, 0)
		draw.push(&l, DOT)
		draw.push(&l, DOT)
	}
	testing.expect_value(t, track.total_allocation_count, allocations_after_init)
	testing.expect_value(t, len(l.cmds), 1_000)
	testing.expect_value(t, len(l.instances), 1_000)
}

@(test)
push_retained_refuses_draws_past_the_command_limit :: proc(t: ^testing.T) {
	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, _ := draw.retained_create(&store, 1)

	l: draw.List
	draw.list_init(&l, 8)
	defer draw.list_destroy(&l)
	draw.list_reset(&l, {800, 600}, {})

	accepted := 0
	for _ in 0 ..< 5_000 {
		if draw.push_retained(&l, &store, layer, 0, 0) {accepted += 1}
	}
	// 4,096 commands, less the slot kept spare for the run of an instance pushed next.
	testing.expect_value(t, accepted, 4_095)
	testing.expect_value(t, len(l.cmds), 4_095)
	testing.expect(t, draw.push(&l, DOT), "an instance still fits after the last retained draw")
	testing.expect_value(t, len(l.cmds), 4_096)
	testing.expect(t, !draw.push_retained(&l, &store, layer, 0, 0), "a full table refuses another retained draw")
}

// One frame described as data, so a hash test can change one input at a time.
Frame_Spec :: struct {
	size:     [2]i32,
	clear:    draw.Color,
	clip:     draw.Rect,
	xform:    draw.Xform,
	instance: draw.Instance, // pushed before and after the retained draw
	layer:    draw.Retained,
}

build_frame :: proc(l: ^draw.List, store: ^draw.Retained_Store, f: Frame_Spec) {
	draw.list_reset(l, f.size, f.clear)
	clip := draw.push_clip(l, f.clip)
	xform := draw.push_xform(l, f.xform)
	draw.push(l, f.instance)
	draw.push_retained(l, store, f.layer, xform, clip)
	draw.push(l, f.instance)
}

Hash_Fixture :: struct {
	store:       draw.Retained_Store,
	layer, twin: draw.Retained, // identical content and version, different handles
	list:        draw.List,
	base:        Frame_Spec,
}

hash_fixture_init :: proc(f: ^Hash_Fixture) {
	draw.retained_store_init(&f.store)
	f.layer, _ = draw.retained_create(&f.store, 4)
	f.twin, _ = draw.retained_create(&f.store, 4)
	draw.retained_write(&f.store, f.layer, 0, {NODE_A, EDGE})
	draw.retained_write(&f.store, f.twin, 0, {NODE_A, EDGE})
	draw.list_init(&f.list, 16)
	f.base = {
		size = {800, 600},
		clear = {16, 16, 16, 255},
		clip = {{10, 10}, {400, 300}},
		xform = {scale = 2, offset = {5, 7}},
		instance = {
			kind = .Rect,
			rect = {1, 2, 3, 4},
			data = {1, 1, 1, 1},
			color = {200, 100, 50, 255},
			color2 = {10, 20, 30, 255},
			param = {1, 0},
			clip = 1,
			xform = 1,
			page = 0,
			flags = {.Pixel_Snap},
		},
		layer = f.layer,
	}
}

hash_fixture_destroy :: proc(f: ^Hash_Fixture) {
	draw.list_destroy(&f.list)
	draw.retained_store_destroy(&f.store)
}

@(test)
equal_frames_hash_equal :: proc(t: ^testing.T) {
	f: Hash_Fixture
	hash_fixture_init(&f)
	defer hash_fixture_destroy(&f)

	build_frame(&f.list, &f.store, f.base)
	first := draw.list_hash(&f.list)

	other: draw.List // a different limit and its own buffers
	draw.list_init(&other, 4_096)
	defer draw.list_destroy(&other)
	build_frame(&other, &f.store, f.base)
	testing.expect_value(t, draw.list_hash(&other), first)

	build_frame(&f.list, &f.store, f.base)
	testing.expect_value(t, draw.list_hash(&f.list), first)
}

// One input of a frame, changed by the smallest amount that draws differently.
Change :: enum {
	Instance_Rect,
	Instance_Data,
	Instance_Color,
	Instance_Color2,
	Instance_Param,
	Instance_Clip,
	Instance_Xform,
	Instance_Page,
	Instance_Kind,
	Instance_Flags,
	Clip,
	Transform,
	Clear_Color,
	Size,
	Retained_Layer,
}

changed :: proc(f: ^Hash_Fixture, change: Change) -> Frame_Spec {
	s := f.base
	switch change {
	case .Instance_Rect:   s.instance.rect.z = 3.5
	case .Instance_Data:   s.instance.data.w = 2
	case .Instance_Color:  s.instance.color.a = 254
	case .Instance_Color2: s.instance.color2.r = 11
	case .Instance_Param:  s.instance.param.y = 0.5
	case .Instance_Clip:   s.instance.clip = 0
	case .Instance_Xform:  s.instance.xform = 0
	case .Instance_Page:   s.instance.page = 1
	case .Instance_Kind:   s.instance.kind = .Shadow
	case .Instance_Flags:  s.instance.flags = {}
	case .Clip:            s.clip.max.x = 401
	case .Transform:       s.xform.offset.y = 8
	case .Clear_Color:     s.clear.g = 17
	case .Size:            s.size = {801, 600}
	case .Retained_Layer:  s.layer = f.twin
	}
	return s
}

@(test)
any_drawn_input_changes_the_hash :: proc(t: ^testing.T) {
	f: Hash_Fixture
	hash_fixture_init(&f)
	defer hash_fixture_destroy(&f)
	build_frame(&f.list, &f.store, f.base)
	base_hash := draw.list_hash(&f.list)

	for change in Change {
		build_frame(&f.list, &f.store, changed(&f, change))
		testing.expectf(t, draw.list_hash(&f.list) != base_hash, "%v left the hash unchanged", change)
	}

	build_frame(&f.list, &f.store, f.base)
	f.list.size_px.y += 1 // the size field alone, without the whole-target clip that list_reset derives from it
	testing.expect(t, draw.list_hash(&f.list) != base_hash, "changing size_px alone left the hash unchanged")

	draw.retained_write(&f.store, f.layer, 0, {NODE_A, EDGE}) // same content, next version
	build_frame(&f.list, &f.store, f.base)
	testing.expect(t, draw.list_hash(&f.list) != base_hash, "a new retained layer version left the hash unchanged")
}

// The atlas generation is part of what a frame draws: the same instances
// sample other texels after a page reset. list_reset clears it.
@(test)
the_atlas_generation_changes_the_hash_and_a_reset_clears_it :: proc(t: ^testing.T) {
	f: Hash_Fixture
	hash_fixture_init(&f)
	defer hash_fixture_destroy(&f)
	build_frame(&f.list, &f.store, f.base)
	base_hash := draw.list_hash(&f.list)
	testing.expect_value(t, f.list.atlas_generation, u64(0))

	f.list.atlas_generation = 1
	testing.expect(t, draw.list_hash(&f.list) != base_hash, "a new atlas generation left the hash unchanged")
	build_frame(&f.list, &f.store, f.base)
	testing.expect_value(t, f.list.atlas_generation, u64(0))
	testing.expect_value(t, draw.list_hash(&f.list), base_hash)
}

@(test)
uploads_do_not_change_the_hash :: proc(t: ^testing.T) {
	f: Hash_Fixture
	hash_fixture_init(&f)
	defer hash_fixture_destroy(&f)
	build_frame(&f.list, &f.store, f.base)
	before := draw.list_hash(&f.list)

	pixels := [4]u8{255, 128, 64, 0}
	append(&f.list.uploads, draw.Texture_Upload{atlas = .Mono, page = 2, rect = {8, 8, 2, 2}, pixels = pixels[:], stride = 2})
	testing.expect_value(t, len(f.list.uploads), 1)
	testing.expect_value(t, draw.list_hash(&f.list), before)
}
