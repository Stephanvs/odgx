package ui_test

import "base:runtime"
import "core:fmt"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// One 40 x 10 interactive row per item, stacked. A row's signal carries its
// Id and the rect its State_Table slot remembers from the last layout.
Rows :: struct {
	items:    []int,
	with_ids: bool,
	caption:  string,
	signals:  [8]ui.Signal,
	count:    int,
}

// The call site of every row rows_build builds. A debug build asserts at this
// location when two rows share an id.
row_site :: proc() -> runtime.Source_Code_Location {
	return #location()
}

// Signals are recorded in the first pass only: the settle pass reads the rect
// that this frame's first layout has just written.
rows_build :: proc(cx: ^ui.Context, s: ^Rows) {
	if !ui.settling(cx) {s.count = 0}
	if ui.v_flex(cx) {
		for item in s.items {
			id: ui.Id_Source = item if s.with_ids else nil
			if ui.div(cx, {w = ui.px(40), h = ui.px(10)}, id = id, loc = row_site()) {
				signal := ui.interact(cx)
				if !ui.settling(cx) {
					s.signals[s.count] = signal
					s.count += 1
				}
				ui.label(cx, s.caption)
			}
		}
	}
}

rows_rects :: proc(s: ^Rows) -> []Box {
	out := make([]Box, s.count, context.temp_allocator)
	for sig, i in s.signals[:s.count] {out[i] = {sig.rect.min.x, sig.rect.min.y, sig.rect.max.x - sig.rect.min.x, sig.rect.max.y - sig.rect.min.y}}
	return out
}

@(test)
one_call_site_with_different_ids_gives_stable_distinct_ids :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	items := []int{10, 20, 30}
	s := Rows{items = items, with_ids = true, caption = "first"}
	uitest.run(&h, &s, rows_build)
	first := s.signals

	s.caption = fmt.tprint("a caption that changed", 2)
	uitest.run(&h, &s, rows_build)
	testing.expect(t, first[0].id != 0 && first[0].id != first[1].id && first[1].id != first[2].id && first[0].id != first[2].id, "each id names one row")
	for i in 0 ..< 3 {
		testing.expectf(t, s.signals[i].id == first[i].id, "row %d keeps its id when its text changes", i)
	}
}

@(test)
rows_built_in_a_loop_keep_their_slot_by_id_and_not_by_position :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Rows{items = []int{1, 2, 3}, with_ids = true}
	uitest.run(&h, &s, rows_build)
	expect_boxes(t, rows_rects(&s), {{0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0, 0, 0}}) // a slot's first frame has no rect yet
	uitest.run(&h, &s, rows_build)
	expect_boxes(t, rows_rects(&s), {{0, 0, 40, 10}, {0, 10, 40, 10}, {0, 20, 40, 10}})
	before := s.signals

	// Item 1 goes away. Items 2 and 3 keep their ids, and their slots still
	// hold where they were last laid out.
	s.items = []int{2, 3}
	uitest.run(&h, &s, rows_build)
	testing.expect_value(t, s.signals[0].id, before[1].id)
	testing.expect_value(t, s.signals[1].id, before[2].id)
	expect_boxes(t, rows_rects(&s), {{0, 10, 40, 10}, {0, 20, 40, 10}})
}

// Rows without ids share one call site, so a debug build asserts at the second
// row, as in the duplicate check below.
@(test)
rows_without_ids_keep_their_slot_by_position :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Rows{items = []int{1, 2, 3}}
	when ODIN_DEBUG {testing.expect_assert(t, row_site())}
	uitest.run(&h, &s, rows_build)
	uitest.run(&h, &s, rows_build)
	before := s.signals

	// Without ids the row of item 2 is now the first row built at that call
	// site, so it takes the slot item 1 had.
	s.items = []int{2, 3}
	uitest.run(&h, &s, rows_build)
	testing.expect_value(t, s.signals[0].id, before[0].id)
	expect_boxes(t, rows_rects(&s), {{0, 0, 40, 10}, {0, 10, 40, 10}})
}

// The duplicate check. A release build salts the ids of the second and third
// rows of one call site, so each row keeps a slot of its own and remembers its
// own rect. A debug build asserts instead, at the call site of the second row.
@(test)
a_duplicate_id_is_salted_so_each_box_keeps_its_own_slot :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Rows{items = []int{1, 2, 3}}
	when ODIN_DEBUG {testing.expect_assert(t, row_site())}
	uitest.run(&h, &s, rows_build)
	uitest.run(&h, &s, rows_build)
	ids := s.signals
	testing.expect(t, ids[0].id != ids[1].id && ids[1].id != ids[2].id && ids[0].id != ids[2].id, "the duplicates are told apart")
	expect_boxes(t, rows_rects(&s), {{0, 0, 40, 10}, {0, 10, 40, 10}, {0, 20, 40, 10}})
}

@(test)
a_state_entry_is_gone_the_first_frame_its_box_is_not_built :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := Rows{items = []int{7}, with_ids = true}
	uitest.run(&h, &s, rows_build)
	uitest.run(&h, &s, rows_build)
	expect_boxes(t, rows_rects(&s), {{0, 0, 40, 10}})

	s.items = {}
	uitest.run(&h, &s, rows_build)
	s.items = []int{7}
	uitest.run(&h, &s, rows_build)
	expect_boxes(t, rows_rects(&s), {{0, 0, 0, 0}}) // a new slot: nothing remembered
}
