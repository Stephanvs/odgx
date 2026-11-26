package ui_test

import "core:fmt"
import "core:math"
import "core:mem"
import "core:testing"
import example_style "odgx:examples"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Caption :: struct {
	text:     string,
	wake_ms:  i64, // 0 = no request_frame_at
	asap:     bool, // call request_frame
}

caption_build :: proc(cx: ^ui.Context, s: ^Caption) {
	if ui.v_flex(cx, {pad = ui.pad_all(8), bg = example_style.palette.colors.panel_background}) {
		ui.label(cx, s.text)
	}
	if s.wake_ms > 0 {ui.request_frame_at(cx, ui.now_ns(cx) + s.wake_ms * 1_000_000)}
	if s.asap {ui.request_frame(cx)}
}

@(test)
an_unchanged_frame_is_not_presented_and_a_changed_label_is :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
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
	fixtures.init(&h, {size = {200, 100}, frame_ms = 10})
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

Refilter_App :: struct {
	due_ns: i64, // when the refilter runs; 0 = none is waiting
	built:  [8]i64, // the time of each frame, in order
	frames: int,
	ran_at: i64,
}

// Refilters once the frame clock reaches due_ns, and asks for that frame.
refilter_build :: proc(cx: ^ui.Context, s: ^Refilter_App) {
	if !ui.settling(cx) && s.frames < len(s.built) {
		s.built[s.frames] = ui.now_ns(cx)
		s.frames += 1
	}
	if s.due_ns == 0 {return}
	if ui.now_ns(cx) >= s.due_ns {
		s.ran_at, s.due_ns = ui.now_ns(cx), 0
	} else {
		ui.request_frame_at(cx, s.due_ns)
	}
}

// The harness plays the host: it runs the next frame at once when asap is
// set, and otherwise moves the clock to the deadline and runs a frame there.
@(test)
a_frame_requested_150_ms_ahead_runs_at_that_time_and_none_runs_before_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}, frame_ms = 10})
	defer uitest.destroy(&h)
	s: Refilter_App
	uitest.run(&h, &s, refilter_build)

	// The second frame runs at 10 ms and asks for one at 160 ms.
	s.due_ns = 160_000_000
	r := uitest.run(&h, &s, refilter_build)
	testing.expect_value(t, r.next, ui.Next_Frame{deadline_ns = 160_000_000})
	for k := 0; (r.next.asap || r.next.deadline_ns != 0) && k < 10; k += 1 {
		if !r.next.asap {uitest.advance(&h, (r.next.deadline_ns - h.time_ns) / 1_000_000)}
		r = uitest.run(&h, &s, refilter_build)
	}
	testing.expect_value(t, s.frames, 3)
	testing.expect_value(t, s.built, [8]i64{0, 10_000_000, 160_000_000, 0, 0, 0, 0, 0})
	testing.expect_value(t, s.ran_at, 160_000_000)
	testing.expect_value(t, r.next, ui.Next_Frame{})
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
	fixtures.init(&h, {size = {352, 300}})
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
		if test_button(cx, "Add").clicked {s.count += 1}
	}
}

@(test)
a_warm_frame_with_input_allocates_nothing_outside_the_frame_arena_and_the_fixed_pools :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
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

// Inits `h` with `track` as the allocator of everything it sets up, so a count
// taken around a frame sees what the Context and the text system take from the
// heap, and not what the harness does for the test.
tracked_init :: proc(h: ^uitest.Harness, track: ^mem.Tracking_Allocator, desc: uitest.Desc) {
	context.allocator = mem.tracking_allocator(track)
	fixtures.init(h, desc)
}

Cold_App :: struct {
	shown: bool,
}

cold_build :: proc(cx: ^ui.Context, s: ^Cold_App) {
	if s.shown {ui.label(cx, "Cold text", {font = .Mono, text_size = 10})}
}

// The first label after a frame with no text shapes, rasterizes, and uploads
// glyphs no frame has drawn yet.
@(test)
the_first_label_after_a_frame_without_text_allocates_nothing_from_the_heap :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	h: uitest.Harness
	tracked_init(&h, &track, {size = {200, 100}})
	defer uitest.destroy(&h)
	s: Cold_App
	uitest.run(&h, &s, cold_build)
	before := track.total_allocation_count
	testing.expect(t, len(track.allocation_map) > 0, "the text system holds memory from the tracked allocator")

	s.shown = true
	r := uitest.run(&h, &s, cold_build)
	for i := 0; r.next.asap && i < 8; i += 1 {r = uitest.run(&h, &s, cold_build)}
	testing.expect(t, !r.next.asap, "every glyph is drawn")
	testing.expect_value(t, track.total_allocation_count - before, 0)
}

Copies_App :: struct {
	copies: int,
}

copies_build :: proc(cx: ^ui.Context, s: ^Copies_App) {
	if test_button(cx, "Copy").clicked {
		for i in 0 ..< s.copies {ui.clipboard_set(cx, fmt.tprint(i))}
	}
}

@(test)
a_click_that_emits_many_window_actions_allocates_nothing_from_the_heap :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	h: uitest.Harness
	tracked_init(&h, &track, {size = {200, 100}})
	defer uitest.destroy(&h)
	s := Copies_App{copies = 1}
	uitest.run(&h, &s, copies_build)
	copy_button, _ := uitest.find(&h, {role = .Button, name = "Copy"})
	uitest.click(&h, copy_button) // the harness's event queue grows to hold a click
	uitest.run(&h, &s, copies_build)
	before := track.total_allocation_count

	s.copies = 65
	uitest.click(&h, copy_button)
	r := uitest.run(&h, &s, copies_build)
	testing.expect_value(t, track.total_allocation_count - before, 0)
	testing.expect_value(t, len(r.actions), 65)
	testing.expect_value(t, uitest.clipboard(&h), "64")
}

Clip_App :: struct {
	width: f32,
}

// A clipping box that draws nothing, around a child that draws nothing.
clip_build :: proc(cx: ^ui.Context, s: ^Clip_App) {
	if ui.div(cx, {w = ui.px(s.width), h = ui.px(20), clip = true}) {
		if ui.div(cx, {w = ui.px(10), h = ui.px(10)}) {}
	}
}

@(test)
a_clip_that_nothing_is_drawn_in_leaves_the_frame_unchanged :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}})
	defer uitest.destroy(&h)
	s := Clip_App{width = 20}
	first := uitest.run(&h, &s, clip_build)
	testing.expect_value(t, len(first.draw.instances), 0)

	s.width = 30
	second := uitest.run(&h, &s, clip_build)
	testing.expect_value(t, len(second.draw.instances), 0)
	testing.expect_value(t, second.hash, first.hash)
	testing.expect(t, !second.present, "nothing on screen changed")
}

scale_build :: proc(cx: ^ui.Context, _: ^Nothing) {
	c := example_style.palette.colors
	if ui.v_flex(cx, {pad = ui.pad_all(3), gap = 1.5, bg = c.panel_background, border_w = 1, radius = 4}) {
		ui.label(cx, "Scale")
		ui.divider(cx, {w = ui.grow(), h = ui.px(1), border = example_style.palette.colors.border_variant, border_w = 1, sides = {.Top}})
		if ui.div(cx, {w = ui.px(10.5), h = ui.px(7), bg = c.text_accent}) {}
	}
}

@(test)
the_same_build_at_150_percent_has_equal_logical_rects_and_snapped_pixels :: proc(t: ^testing.T) {
	outlines: [2]string
	for scale, i in ([2]f32{1, 1.5}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {200, 100}, scale = scale})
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
