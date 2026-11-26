package ui_test

import "core:mem"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

@(test)
dump_draw_lists_the_clips_and_one_instance_per_line :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.div(cx, {w = ui.px(20), h = ui.px(10), bg = {255, 0, 0, 255}, border_w = 1, radius = 2}) {}
		if ui.div(cx, {w = ui.px(10), h = ui.px(10), border = {0, 0, 255, 255}, border_w = 1, sides = {.Bottom}}) {}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}, scale = 1.5})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, build)
	testing.expect_value(
		t,
		uitest.dump_draw(&h, context.temp_allocator),
		"List 150x75 clear #3b414dff\n" +
		"Clip 0 [0 0 150 75]\n" +
		"Rect [0 0 30 15] #ff0000ff border #464b57ff 1 radius 3 clip 0\n" +
		"Rect [0 15 15 15] #00000000 border #0000ffff 1 Instance_Flags{Border_Bottom} clip 0\n",
	)
}

@(test)
find_matches_by_role_name_text_and_ancestor :: proc(t: ^testing.T) {
	build :: proc(cx: ^ui.Context, _: ^Nothing) {
		if ui.v_flex(cx, {gap = 2}) {
			ui.label(cx, "One", MONO_10)
			if ui.div(cx) {
				ui.label(cx, "Two", MONO_10)
				ui.label(cx, "Three", MONO_10)
			}
		}
	}
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, build)

	two, found := uitest.find(&h, {role = .Label, name = "Two"})
	testing.expect(t, found)
	testing.expect_value(t, two.rect, ui.Rect{min = {0, 15}, max = {18, 28}})

	// The first match in paint order is the outermost box that contains it.
	column, _ := uitest.find(&h, {role = .Group, contains = "Two"})
	testing.expect_value(t, column.text, "One Two Three")
	row, _ := uitest.find(&h, {role = .Group, contains = "Two", within = .Group})
	testing.expect_value(t, row.text, "Two Three")
	testing.expect_value(t, row.rect, ui.Rect{min = {0, 15}, max = {48, 28}})

	testing.expect_value(t, len(uitest.find_all(&h, {role = .Label, within = .Group})), 3)
	_, missing := uitest.find(&h, {role = .Label, name = "Four"})
	testing.expect(t, !missing)
}

@(test)
advance_moves_the_clock_the_next_frame_sees :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {200, 100}, frame_ms = 10})
	defer uitest.destroy(&h)
	s := Caption{text = "Later", wake_ms = 150}
	uitest.run(&h, &s, caption_build)
	uitest.advance(&h, 1000)
	r := uitest.run(&h, &s, caption_build)
	// 10 ms for the first frame, 1000 ms advanced, then 150 ms ahead.
	testing.expect_value(t, r.next.deadline_ns, i64(1_160_000_000))
}

// Overwrites what it frees before freeing it, so a read of freed memory shows.
scribble_on_free :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	if mode == .Free && old_memory != nil {mem.set(old_memory, 0xdd, old_size)}
	backing := (^mem.Allocator)(data)
	return backing.procedure(backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Paste asks for the clipboard; the Copy that follows replaces it before the
// answer arrives. The answer is what the clipboard held when it was read.
@(test)
a_clipboard_read_answers_with_the_text_it_read_though_a_write_follows :: proc(t: ^testing.T) {
	backing := context.allocator
	context.allocator = {scribble_on_free, &backing}
	h: uitest.Harness
	fixtures.init(&h, {size = {300, 100}})
	defer uitest.destroy(&h)
	s: Field_App
	ui.text_field_set(&s.field, "after!")
	uitest.set_clipboard(&h, "before")
	uitest.run(&h, &s, field_build)

	uitest.key(&h, "tab")
	uitest.key(&h, "ctrl-a")
	uitest.key(&h, "ctrl-v")
	uitest.key(&h, "ctrl-c")
	uitest.run(&h, &s, field_build)
	testing.expect_value(t, uitest.clipboard(&h), "after!")
	testing.expect_value(t, ui.text_field_string(&s.field), "before")
}
