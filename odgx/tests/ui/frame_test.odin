package ui_test

import "core:math"
import "core:mem"
import "core:testing"
import "trellis:ui"
import "trellis:uitest"

Caption :: struct {
	text:     string,
	wake_ms:  i64, // 0 = no request_frame_at
	asap:     bool, // call request_frame
}

caption_build :: proc(cx: ^ui.Context, s: ^Caption) {
	if ui.v_flex(cx, {pad = ui.pad_all(8), bg = ui.theme(cx).colors.panel_background}) {
		ui.label(cx, s.text)
	}
	if s.wake_ms > 0 {ui.request_frame_at(cx, ui.now_ns(cx) + s.wake_ms * 1_000_000)}
	if s.asap {ui.request_frame(cx)}
}

@(test)
an_unchanged_frame_is_not_presented_and_a_changed_label_is :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s := Caption{text = "Hello"}

	first := uitest.run(&h, &s, caption_build)
	testing.expect(t, first.present, "the first frame changes the screen")
	second := uitest.run(&h, &s, caption_build)
	testing.expect(t, !second.present, "the same build again draws the same pixels")
	testing.expect_value(t, second.hash, first.hash)

	s.text = "Hello!"
	third := uitest.run(&h, &s, caption_build)
	testing.expect(t, third.present, "a changed label changes the screen")
	testing.expect(t, third.hash != first.hash)
	fourth := uitest.run(&h, &s, caption_build)
	testing.expect(t, !fourth.present)
}

@(test)
an_idle_frame_asks_for_nothing_and_a_request_asks_for_its_time :: proc(t: ^testing.T) {
	h: uitest.Harness
	uitest.init(&h, {size = {200, 100}, frame_ms = 10})
	defer uitest.destroy(&h)
	s := Caption{text = "Idle"}

	idle := uitest.run(&h, &s, caption_build)
	testing.expect_value(t, idle.next, ui.Next_Frame{})

	// The second frame runs at 10 ms on the harness clock.
	s.wake_ms = 150
	timed := uitest.run(&h, &s, caption_build)
	testing.expect_value(t, timed.next, ui.Next_Frame{deadline_ns = 160_000_000})

	s.wake_ms = 0
	s.asap = true
	asap := uitest.run(&h, &s, caption_build)
	testing.expect_value(t, asap.next, ui.Next_Frame{asap = true})
}

// The harness runs with checks on, so layout and paint already run under the
// panic allocator. This also counts what the build side of the core (opening
// boxes, copying labels) and the text system take from the heap once warm.
@(test)
a_warm_frame_allocates_nothing_outside_the_frame_arena_and_the_fixed_pools :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	h: uitest.Harness
	uitest.init(&h, {size = {352, 300}})
	defer uitest.destroy(&h)
	nothing: Nothing
	for _ in 0 ..< 3 {uitest.run(&h, &nothing, panel_build)}
	before := track.total_allocation_count
	for _ in 0 ..< 5 {uitest.run(&h, &nothing, panel_build)}
	testing.expect_value(t, track.total_allocation_count - before, 0)
}

clicky_build :: proc(cx: ^ui.Context, s: ^Counter) {
	if ui.v_flex(cx, {gap = 4, pad = ui.pad_all(4), hover = {bg = {40, 40, 40, 255}}}) {
		ui.interact(cx, {.Scroll})
		ui.label(cx, "Static text")
		if ui.button(cx, "Add").clicked {s.count += 1}
	}
}

@(test)
a_warm_frame_with_input_allocates_nothing_outside_the_frame_arena_and_the_fixed_pools :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	h: uitest.Harness
	uitest.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Counter
	uitest.run(&h, &s, clicky_build)
	add, _ := uitest.find(&h, {role = .Button, name = "Add"})
	interact :: proc(h: ^uitest.Harness, s: ^Counter, at: ui.Logical) {
		uitest.click_at(h, at)
		uitest.scroll(h, at, {0, 3})
		uitest.pointer_move(h, {150, 80})
		uitest.run(h, s, clicky_build)
	}
	for _ in 0 ..< 3 {interact(&h, &s, center(add))}
	before := track.total_allocation_count
	for _ in 0 ..< 5 {interact(&h, &s, center(add))}
	testing.expect_value(t, track.total_allocation_count - before, 0)
	testing.expect_value(t, s.count, 8)
}

scale_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	c := ui.theme(cx).colors
	if ui.v_flex(cx, {pad = ui.pad_all(3), gap = 1.5, bg = c.panel_background, border_w = 1, radius = 4}) {
		ui.label(cx, "Scale")
		ui.divider(cx)
		if ui.div(cx, {w = ui.px(10.5), h = ui.px(7), bg = c.text_accent}) {}
	}
}

@(test)
the_same_build_at_150_percent_has_equal_logical_rects_and_snapped_pixels :: proc(t: ^testing.T) {
	outlines: [2]string
	for scale, i in ([2]f32{1, 1.5}) {
		h: uitest.Harness
		uitest.init(&h, {size = {200, 100}, scale = scale})
		defer uitest.destroy(&h)
		nothing: Nothing
		r := uitest.run(&h, &nothing, scale_build)
		outlines[i] = uitest.dump_tree(&h, context.temp_allocator)

		unsnapped, borders := 0, 0
		for inst in r.draw.instances {
			for v in inst.rect {
				if v != math.round(v) {unsnapped += 1}
			}
			if inst.kind == .Rect && inst.param[0] > 0 {
				borders += 1
				testing.expectf(t, inst.param[0] == 1, "a 1 px border is %v px at scale %v", inst.param[0], scale)
			}
		}
		testing.expect_value(t, unsnapped, 0)
		testing.expect_value(t, borders, 2) // the panel's border and the divider
		if scale == 1.5 {
			// Logical [3, 25.2, 13.5, 32.2] is [4.5, 37.8, 20.25, 48.3] in target px.
			accent := r.draw.instances[len(r.draw.instances) - 1]
			testing.expect_value(t, accent.rect, [4]f32{5, 38, 20, 48})
		}
	}
	testing.expect_value(t, outlines[1], outlines[0])
}
