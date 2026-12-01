package ui_test

import "core:image"
import "core:strings"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// What these tests drag.
Drag :: enum u8 {
	Tab,
	Row,
}

// How a build last saw a drag end (ui.drag_ended).
Ending :: enum u8 {
	None,
	Dropped,
	Cancelled,
}

// ---------------------------------------------------------------------------
// Tabs that reorder. Three tabs of 100 by 30 px in a strip at the window's top
// left corner: A at x = 0, B at 100, C at 200. Each is a source of its
// document and a target for tabs, which go before or after it by the half the
// pointer is over.
// ---------------------------------------------------------------------------

TAB_DRAG_NAMES := [3]string{"A", "B", "C"}

Tab_Drag_App :: struct {
	order:        [3]int, // document ids in tab order
	over:         int, // the tab index that shows a drop highlight; -1 = none
	bar_over:     bool,
	source:       int, // the tab index whose drag is in progress; -1 = none
	clicked:      int,
	last_end:     Ending,
	c_takes_tabs: bool, // tab C takes tabs; false makes it refuse them
	bar_takes:    bool, // the strip itself takes tabs, behind its tabs
	preview_asks: bool, // the preview asks for clicks and blocks the pointer, as a box of another layer could
}

// Moves document `doc` to position `to` of the order before the move.
move_tab :: proc(s: ^Tab_Drag_App, doc: int, to: int) {
	from := 0
	for d, i in s.order {
		if d == doc {from = i}
	}
	at := to - 1 if to > from else to
	moved := s.order
	for i, k := 0, 0; i < 3; i += 1 {
		if i == from {continue}
		if k == at {k += 1}
		moved[k] = s.order[i]
		k += 1
	}
	moved[at] = doc
	s.order = moved
}

tab_drag_build :: proc(cx: ^ui.Context, s: ^Tab_Drag_App) {
	s.over, s.bar_over, s.source = -1, false, -1
	if ui.tab_bar(cx, {w = ui.px(300), h = ui.px(30)}) {
		if s.bar_takes {
			bar := ui.drop_target(cx, Drag, {.Tab})
			s.bar_over = bar.over != nil
			if d, ok := bar.dropped.?; ok {move_tab(s, int(d.key), 3)}
		}
		// A drop changes the order, so the tabs are built from the order the
		// pass began with.
		order := s.order
		for doc, i in order {
			tab: ui.Signal
			if ui.tab(cx, TAB_DRAG_NAMES[doc], false, &tab, {w = ui.px(100), h = ui.px(30)}, id = doc) {
				if ui.drag_source(cx, Drag.Tab, u64(doc)) {s.source = i}
				takes := bit_set[Drag]{.Tab} if doc != 2 || s.c_takes_tabs else bit_set[Drag]{.Row}
				drop := ui.drop_target(cx, Drag, takes)
				before := tab.pointer.x < (tab.rect.min.x + tab.rect.max.x) / 2
				if drop.over != nil {s.over = i}
				if d, ok := drop.dropped.?; ok {move_tab(s, int(d.key), i if before else i + 1)}
			}
			if tab.clicked {s.clicked = i}
		}
	}
	if d, ok := ui.dragging(cx, Drag); ok {
		if ui.drag_preview(cx, {w = ui.px(80), h = ui.px(24), bg = {40, 40, 40, 255}}) {
			ui.set_accessible_name(cx, "Preview")
			if s.preview_asks {ui.interact(cx, {.Click, .Block})}
			ui.label(cx, TAB_DRAG_NAMES[d.key])
		}
	}
	if _, target, ended := ui.drag_ended(cx, Drag); ended {s.last_end = .Dropped if target != 0 else .Cancelled}
}

new_tab_drag_app :: proc() -> Tab_Drag_App {
	return {order = {0, 1, 2}, over = -1, source = -1, clicked = -1, c_takes_tabs = true}
}

// Presses tab A at (50, 15) and moves the held pointer to `to`: a frame for
// the press and one for the move.
tab_drag_hold :: proc(h: ^uitest.Harness, s: ^Tab_Drag_App, to: ui.Logical) {
	uitest.send(h, ui.Pointer_Event{kind = .Down, pos = {50, 15}})
	uitest.run(h, s, tab_drag_build)
	uitest.send(h, ui.Pointer_Event{kind = .Move, pos = to})
	uitest.run(h, s, tab_drag_build)
}

// The preview's top left corner is the pointer less the (50, 15) at which
// tab A was grabbed. The pointer at (260, 15) is in the right half of tab C,
// so tab A goes after it.
@(test)
dragging_a_tab_onto_another_reorders_them :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_tab_drag_app()
	uitest.run(&h, &s, tab_drag_build)
	expect_boxes(t, rects_of(&h, .Tab), {{0, 0, 100, 30}, {100, 0, 100, 30}, {200, 0, 100, 30}})

	uitest.pointer_move(&h, {50, 15})
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {50, 15}})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.source, -1) // a press is no drag yet
	_, shown := uitest.find(&h, {name = "Preview"})
	testing.expect(t, !shown, "a press shows no preview")

	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {260, 15}})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.source, 0)
	testing.expect_value(t, s.over, 2)
	preview, found := uitest.find(&h, {name = "Preview"})
	testing.expect(t, found)
	testing.expect_value(t, preview.rect, ui.Rect{{210, 0}, {290, 24}})
	testing.expect_value(t, preview.text, "A")
	c, _ := uitest.find(&h, {role = .Tab, name = "C"})
	testing.expect(t, !c.hovered, "capture still cuts the hover stack to the source")

	r := uitest.run(&h, &s, tab_drag_build)
	testing.expect(t, !r.next.asap, "a drag that rests runs no frames")
	testing.expect_value(t, s.over, 2)

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {260, 15}})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.order, [3]int{1, 2, 0})
	testing.expect_value(t, s.clicked, -1) // a drag is no click
	testing.expect_value(t, s.source, -1)
	testing.expect_value(t, s.over, -1)
	_, shown = uitest.find(&h, {name = "Preview"})
	testing.expect(t, !shown, "the preview goes with the drag")
	testing.expect_value(t, tab_names(&h), "B C A")
	// The end is the next frame's to report.
	testing.expect_value(t, s.last_end, Ending.None)
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.last_end, Ending.Dropped)
}

@(test)
escape_cancels_a_drag_and_its_release_does_nothing :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_tab_drag_app()
	uitest.run(&h, &s, tab_drag_build)
	tab_drag_hold(&h, &s, {260, 15})
	testing.expect_value(t, s.over, 2)

	uitest.send(&h, ui.Key_Event{key = .Escape, down = true})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.over, -1)
	testing.expect_value(t, s.source, -1)
	_, shown := uitest.find(&h, {name = "Preview"})
	testing.expect(t, !shown)
	testing.expect_value(t, s.last_end, Ending.None)
	uitest.send(&h, ui.Key_Event{key = .Escape})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.last_end, Ending.Cancelled)

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {260, 15}})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.order, [3]int{0, 1, 2})
	testing.expect_value(t, s.clicked, -1)
}

@(test)
a_release_over_no_target_cancels :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_tab_drag_app()
	uitest.run(&h, &s, tab_drag_build)
	tab_drag_hold(&h, &s, {150, 200})
	testing.expect_value(t, s.source, 0)
	testing.expect_value(t, s.over, -1)

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {150, 200}})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.last_end, Ending.None)
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.last_end, Ending.Cancelled)
	testing.expect_value(t, s.order, [3]int{0, 1, 2})
}

// Tab C takes rows and no tabs, so a tab dragged over it is over the strip
// behind it, which appends the tab.
@(test)
a_target_that_refuses_passes_the_drag_to_the_one_behind_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_tab_drag_app()
	s.c_takes_tabs, s.bar_takes = false, true
	uitest.run(&h, &s, tab_drag_build)
	tab_drag_hold(&h, &s, {260, 15})
	testing.expect_value(t, s.over, -1)
	testing.expect(t, s.bar_over)

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {260, 15}})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.order, [3]int{1, 2, 0})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.last_end, Ending.Dropped)
}

@(test)
a_lost_window_focus_cancels_a_drag :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_tab_drag_app()
	uitest.run(&h, &s, tab_drag_build)
	tab_drag_hold(&h, &s, {260, 15})

	uitest.send(&h, ui.Window_Event{kind = .Focus_Lost})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.source, -1)
	testing.expect_value(t, s.over, -1)
	_, shown := uitest.find(&h, {name = "Preview"})
	testing.expect(t, !shown)
	testing.expect_value(t, s.last_end, Ending.None)
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.last_end, Ending.Cancelled)
	testing.expect_value(t, s.order, [3]int{0, 1, 2})
}

// The pointer at (260, 15) is inside the preview, which spans x = 210 to 290
// and y = 0 to 24. Here the preview asks for clicks and blocks the pointer.
// It is in the top layer, under that layer's root, and no box of that layer
// is a hit box, whatever it asks for. So the drag is over tab C under the
// preview, and the drop lands there.
@(test)
the_preview_takes_no_input :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_tab_drag_app()
	s.preview_asks = true
	uitest.run(&h, &s, tab_drag_build)
	tab_drag_hold(&h, &s, {260, 15})
	testing.expect_value(t, s.over, 2)

	tree := uitest.dump_tree(&h, context.temp_allocator)
	testing.expectf(t, strings.contains(tree, "\nGroup [0 0 400 300]\n  Group \"Preview\" [210 0 80 24]\n    Label \"A\" "), "the preview is a child of the top layer's root:\n%s", tree)
	for hit in h.cx.prev.routing.hitboxes {
		testing.expectf(t, hit.layer != ui.MAX_LAYERS - 1, "hit box %x is in the top layer", hit.id)
	}

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {260, 15}})
	uitest.run(&h, &s, tab_drag_build)
	testing.expect_value(t, s.order, [3]int{1, 2, 0})
}

// ---------------------------------------------------------------------------
// Rows that move between two lists. Each list is 150 by 200 px, the left one
// at x = 0 and the right one at x = 150, and each row is 30 px tall. A row is
// a source of its item, and a list is a target for rows: a row goes to the
// place the pointer is over. The right list takes files too.
// ---------------------------------------------------------------------------

List_Drag_App :: struct {
	items:    [2][4]int,
	count:    [2]int,
	over:     [2]bool,
	hide:     int, // the row that is not built; -1 = none
	imports:  int, // how many times files arrived
	files:    [2]string, // the paths of the last files that arrived, in the temporary allocator
	missed:   int, // how many times files ended on no target
	last_end: Ending,
}

// Takes `item` out of the list that holds it and puts it at `at` in the list
// on `side`. A place that holds no item holds 0.
move_row :: proc(s: ^List_Drag_App, item, side, at: int) {
	for from in 0 ..< 2 {
		for i in 0 ..< s.count[from] {
			if s.items[from][i] != item {continue}
			copy(s.items[from][i:], s.items[from][i + 1:s.count[from]])
			s.count[from] -= 1
			s.items[from][s.count[from]] = 0
			break
		}
	}
	index := clamp(at, 0, s.count[side])
	copy(s.items[side][index + 1:], s.items[side][index:s.count[side]])
	s.items[side][index] = item
	s.count[side] += 1
}

list_drag_build :: proc(cx: ^ui.Context, s: ^List_Drag_App) {
	if ui.div(cx) {
		for side in 0 ..< 2 {
			if ui.v_flex(cx, {w = ui.px(150), h = ui.px(200)}, id = side) {
				sig := ui.interact(cx, {})
				drop := ui.drop_target(cx, Drag, {.Row})
				s.over[side] = drop.over != nil
				if d, ok := drop.dropped.?; ok {move_row(s, int(d.key), side, int((sig.pointer.y - sig.rect.min.y) / 30))}
				if side == 1 {
					files := ui.drop_target(cx, ui.Drag_Std, {.Files})
					if d, ok := files.dropped.?; ok {
						s.imports += 1
						s.files = {}
						for path, i in d.paths[:min(len(d.paths), 2)] {s.files[i] = strings.clone(path, context.temp_allocator)}
					}
				}
				for item in s.items[side][:s.count[side]] {
					if item == s.hide {continue}
					if ui.div(cx, {w = ui.grow(), h = ui.px(30)}, id = item) {ui.drag_source(cx, Drag.Row, u64(item))}
				}
			}
		}
	}
	if _, target, ended := ui.drag_ended(cx, ui.Drag_Std); ended && target == 0 {s.missed += 1}
	if _, target, ended := ui.drag_ended(cx, Drag); ended {s.last_end = .Dropped if target != 0 else .Cancelled}
}

// Left holds 10, 11, and 12, and right holds 20 and 21.
new_list_drag_app :: proc() -> List_Drag_App {
	return {items = {{10, 11, 12, 0}, {20, 21, 0, 0}}, count = {3, 2}, hide = -1}
}

// Row 11 is pressed at (75, 45) and dragged to (225, 50), which is over row 21
// of the right list. A row takes no rows, so the drag is over the list behind
// it, and 50 / 30 puts the row at index 1 there.
@(test)
rows_move_between_two_lists_and_a_vanished_source_loses_nothing :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_list_drag_app()
	uitest.run(&h, &s, list_drag_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {75, 45}})
	uitest.run(&h, &s, list_drag_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {225, 50}})
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.over, [2]bool{false, true})

	// The left list stops building the row that is dragged.
	s.hide = 11
	r := uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, len(r.findings), 0)
	testing.expect_value(t, s.over, [2]bool{false, true})

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {225, 50}})
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.count, [2]int{2, 3})
	testing.expect_value(t, s.items, [2][4]int{{10, 12, 0, 0}, {20, 11, 21, 0}})
	testing.expect_value(t, s.last_end, Ending.None)
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.last_end, Ending.Dropped)
}

// Files land on the right list, which takes them, and then on the left one,
// which does not.
@(test)
an_os_file_drop_reaches_the_same_call :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_list_drag_app()
	uitest.run(&h, &s, list_drag_build)

	uitest.send(&h, ui.Drop_Event{pos = {225, 50}, paths = {"notes.txt", "plan.txt"}})
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.imports, 1)
	testing.expect_value(t, s.files, [2]string{"notes.txt", "plan.txt"})
	// The frame after reports the end, and files arrive only once.
	r := uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.imports, 1)
	testing.expect_value(t, s.missed, 0)
	testing.expect(t, !r.next.asap)

	uitest.send(&h, ui.Drop_Event{pos = {75, 50}, paths = {"notes.txt"}})
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.imports, 1)
	testing.expect_value(t, s.missed, 0)
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.missed, 1)
	testing.expect_value(t, s.last_end, Ending.None) // no drag between boxes ended
}

Window_Files_App :: struct {
	window_files, box_files: int,
}

// The window itself takes files: its build asks before any box is open. A box
// of 40 by 20 px at its top left corner takes them too.
window_files_build :: proc(cx: ^ui.Context, s: ^Window_Files_App) {
	if ui.drop_target(cx, ui.Drag_Std, {.Files}).dropped != nil {s.window_files += 1}
	if ui.div(cx, {w = ui.px(40), h = ui.px(20)}) {
		if ui.drop_target(cx, ui.Drag_Std, {.Files}).dropped != nil {s.box_files += 1}
	}
}

// The window is a target like any box, behind every other one.
@(test)
files_dropped_anywhere_reach_a_window_that_takes_them :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Window_Files_App
	uitest.run(&h, &s, window_files_build)

	uitest.send(&h, ui.Drop_Event{pos = {200, 150}, paths = {"notes.txt"}})
	uitest.run(&h, &s, window_files_build)
	testing.expect_value(t, s, Window_Files_App{window_files = 1})

	uitest.send(&h, ui.Drop_Event{pos = {10, 10}, paths = {"notes.txt"}})
	uitest.run(&h, &s, window_files_build)
	testing.expect_value(t, s, Window_Files_App{window_files = 1, box_files = 1})
}

@(test)
files_that_land_during_a_drag_between_boxes_are_ignored :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_list_drag_app()
	uitest.run(&h, &s, list_drag_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {75, 45}})
	uitest.run(&h, &s, list_drag_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {225, 50}})
	uitest.run(&h, &s, list_drag_build)

	uitest.send(&h, ui.Drop_Event{pos = {225, 50}, paths = {"notes.txt"}})
	r := uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.imports, 0)
	testing.expect_value(t, s.over, [2]bool{false, true})
	testing.expect(t, !r.next.asap, "nothing ended, so no frame is asked for")
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.missed, 0)

	// The drag between boxes goes on to its drop.
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {225, 50}})
	uitest.run(&h, &s, list_drag_build)
	testing.expect_value(t, s.items, [2][4]int{{10, 12, 0, 0}, {20, 11, 21, 0}})
}

// ---------------------------------------------------------------------------
// One source and one target. The source is a red box of 40 by 20 px at the
// window's top left corner, and the target a green one at (60, 0). The source
// offers the key 7, which waits on the left until the target takes it and
// puts it on the right. Both are pinned, so each stays where it is whichever
// is built first and whether or not the other is built.
// ---------------------------------------------------------------------------

Transfer_App :: struct {
	left, right:       u64, // the model: the key that waits at the source, and the key the target took; 0 = none
	offer:             u64, // the key the source offers
	offer_again:       u64, // the key of a second drag_source call on the source; 0 = no second call
	takes:             bit_set[Drag], // the kinds the target takes
	takes_again:       Maybe(bit_set[Drag]), // the kinds of a second drop_target call on the target, with the same enum; nil = no second call
	upper:             Maybe(bit_set[Drag]), // a second target that covers the first, and the kinds it takes; nil = not built
	upper_blocks:      bool, // the second target blocks the pointer, as a menu does
	target_x:          f32,
	target_first:      bool, // the targets are built before the source
	hide_source:       bool,
	hide_target:       bool,
	menu:              ui.Popup, // a menu of 40 by 20 px that covers the target
	dialog:            ui.Popup, // a modal dialog, whose scrim covers the window
	disabled_cover:    bool, // a disabled button of 40 by 20 px that covers the target
	button_in_preview: bool,
	preview_hover:     bool, // the preview's style has a hover look, as a style shared with a control has
	preview_margin:    ui.Edges, // the margin of the preview's style
	// What the last pass built saw.
	held:              bool, // drag_source said that the source's drag is in progress
	dragging:          bool,
	dragged:           u64,
	over:              bool,
	upper_over:        bool,
	// What happened, counted.
	clicks:            int,
	cancel_keys:       int, // how often Std.Cancel reached the window
	drops:             int,
	dropped:           u64, // the key of the last drop
	upper_drops:       int,
	preview_hits:      int, // how often the button in the preview was hovered, pressed, held, or clicked
	over_while_declining: int, // how often, in any pass, the target was told of a drag over it while it took no kind
	ends:              int,
	delivered:         int,
	cancelled:         int,
	ended:             u64, // the key of the last end
	ended_on:          ui.Id,
	target:            ui.Id,
	upper_target:      ui.Id,
}

new_transfer_app :: proc() -> Transfer_App {
	return {left = 7, offer = 7, takes = {.Row}, target_x = 60}
}

// The target takes the key off the source. Every call that reports a drop
// counts.
transfer_take :: proc(s: ^Transfer_App, key: u64) {
	s.drops += 1
	s.dropped = key
	s.left, s.right = 0, key
}

transfer_targets :: proc(cx: ^ui.Context, s: ^Transfer_App) {
	if !s.hide_target {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = GREEN, float = ui.Float_Pin{left = s.target_x, top = 0}}, id = "target") {
			s.target = ui.interact(cx, {}).id
			drop := ui.drop_target(cx, Drag, s.takes)
			if d, ok := drop.dropped.?; ok {transfer_take(s, d.key)}
			if drop.over != nil && s.takes == {} {s.over_while_declining += 1}
			if again, twice := s.takes_again.?; twice {
				second := ui.drop_target(cx, Drag, again)
				if d, ok := second.dropped.?; ok {transfer_take(s, d.key)}
				drop.over = second.over
			}
			if drop.over != nil {
				s.over = true
				// The mark of a drag over the target: its lowest 4 px.
				if ui.div(cx, {h = ui.px(4), bg = WHITE, float = ui.Float_Pin{left = 0, right = 0, bottom = 0}}) {}
			}
		}
	}
	if takes, built := s.upper.?; built {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = s.target_x, top = 0}}, id = "upper") {
			s.upper_target = ui.interact(cx, {.Block} if s.upper_blocks else {}).id
			drop := ui.drop_target(cx, Drag, takes)
			s.upper_over = drop.over != nil
			if _, ok := drop.dropped.?; ok {s.upper_drops += 1}
		}
	}
}

transfer_build :: proc(cx: ^ui.Context, s: ^Transfer_App) {
	s.held, s.dragging, s.dragged, s.over, s.upper_over = false, false, 0, false, false
	if ui.action(cx, ui.Std.Cancel) {s.cancel_keys += 1}
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		// Once an end was reported: a white square of 10 px at (0, 40). It is
		// built before the end is read, further down.
		if s.ends > 0 {
			if ui.div(cx, {w = ui.px(10), h = ui.px(10), bg = WHITE, float = ui.Float_Pin{left = 0, top = 40}}, id = "ended") {}
		}
		if s.target_first {transfer_targets(cx, s)}
		if s.left != 0 && !s.hide_source {
			if ui.div(cx, {w = ui.px(40), h = ui.px(20), bg = RED, float = ui.Float_Pin{left = 0, top = 0}}, id = "source") {
				if ui.interact(cx).clicked {s.clicks += 1}
				s.held = ui.drag_source(cx, Drag.Row, s.offer)
				if s.offer_again != 0 {s.held = ui.drag_source(cx, Drag.Row, s.offer_again)}
			}
		}
		if !s.target_first {transfer_targets(cx, s)}
		if s.disabled_cover {
			cover: ui.Signal
			if ui.button(cx, "Cover", &cover, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 60, top = 0}}, disabled = true) {}
		}
	}
	if ui.context_menu(cx, &s.menu, ui.Float_At_Point{{60, 0}}, {w = ui.px(40), h = ui.px(20)}) {}
	if ui.modal(cx, &s.dialog, ui.Float_Window_Top_Center{}, {}, {w = ui.px(100), h = ui.px(50)}) {}
	if d, ok := ui.dragging(cx, Drag); ok {
		s.dragging, s.dragged = true, d.key
		preview := ui.Style{w = ui.px(20), h = ui.px(10), bg = BLUE, margin = s.preview_margin}
		if s.preview_hover {preview.hover = {bg = WHITE}}
		if ui.drag_preview(cx, preview) {
			ui.set_accessible_name(cx, "Preview")
			if s.button_in_preview {
				button: ui.Signal
				if ui.button(cx, "In the preview", &button, {w = ui.grow(), h = ui.grow()}) {ui.interact(cx, {.Block})}
				if button.hovered || button.pressed || button.held || button.clicked {s.preview_hits += 1}
			}
		}
	}
	if item, target, ended := ui.drag_ended(cx, Drag); ended {
		s.ends += 1
		s.ended, s.ended_on = item.key, target
		if target != 0 {s.delivered += 1} else {s.cancelled += 1}
	}
}

// A window of 400 by 300 px whose looks change at once, with the scene built
// once, so that input has a layout to land on.
transfer_init :: proc(f: ^Instant, s: ^Transfer_App) {
	instant_init(f, {400, 300})
	uitest.run(&f.h, s, transfer_build)
}

// Presses the source at `at` and moves the held pointer to (70, 10), which is
// over the target: a frame for the press and one for the move.
transfer_hold :: proc(f: ^Instant, s: ^Transfer_App, at := ui.Logical{10, 10}) {
	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = at})
	uitest.run(&f.h, s, transfer_build)
	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&f.h, s, transfer_build)
}

// Releases the button at `at`, in one frame, and returns that frame's result.
transfer_release :: proc(f: ^Instant, s: ^Transfer_App, at := ui.Logical{70, 10}) -> ui.Frame_Result {
	uitest.send(&f.h, ui.Pointer_Event{kind = .Up, pos = at})
	return uitest.run(&f.h, s, transfer_build)
}

// The whole of a drag, frame by frame. The press at (10, 10) grabs the source
// 10 px in from its corner, so with the pointer at (70, 10) the preview of 20
// by 10 px has its corner at (60, 0).
@(private = "file")
a_drop_moves_the_key :: proc(t: ^testing.T, target_first: bool) {
	f: Instant
	s := new_transfer_app()
	s.target_first = target_first
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)

	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.held && !s.dragging && !s.over, "a press is no drag yet")

	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, s.held, "the source's drag is in progress")
	testing.expect(t, s.dragging)
	testing.expect_value(t, s.dragged, 7)
	testing.expect(t, s.over, "the target is over, though capture leaves it out of the hover stack")
	testing.expect_value(t, s.left, 7)
	testing.expect_value(t, s.right, 0)
	preview, found := uitest.find(&f.h, {name = "Preview"})
	testing.expect(t, found)
	testing.expect_value(t, preview.rect, ui.Rect{{60, 0}, {80, 10}})
	// The preview is painted last, above the target it is over, and at once.
	last := r.draw.instances[len(r.draw.instances) - 1]
	testing.expect_value(t, last.rect, [4]f32{60, 0, 80, 10})
	testing.expect_value(t, last.color, BLUE)

	r = uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !r.next.asap, "a drag that rests runs no frames")
	testing.expect(t, s.over && s.dragging)

	r = transfer_release(&f, &s)
	testing.expect_value(t, s.drops, 1)
	testing.expect_value(t, s.dropped, 7)
	testing.expect_value(t, s.left, 0)
	testing.expect_value(t, s.right, 7)
	testing.expect_value(t, s.clicks, 0)
	testing.expect(t, !s.dragging && !s.over && !s.held, "the drag is over in the frame of the release")
	_, found = uitest.find(&f.h, {name = "Preview"})
	testing.expect(t, !found)
	// The drop took the source's key, so the source is not built any more.
	for inst in r.draw.instances {testing.expect(t, inst.color != RED, "the source is still drawn")}
	testing.expect_value(t, s.ends, 0)
	testing.expect(t, r.next.asap, "the frame that reports the end is asked for")

	// The end names the target that took the drop, though the source is gone.
	r = uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 1)
	testing.expect_value(t, s.delivered, 1)
	testing.expect_value(t, s.cancelled, 0)
	testing.expect_value(t, s.ended, 7)
	testing.expect(t, s.target != 0 && s.ended_on == s.target, "the end names the target")
	testing.expect_value(t, s.drops, 1)
	// Reading the end counts as input: the frame is built again, and shows
	// the square that the build draws once an end was reported.
	squares := 0
	for inst in r.draw.instances {
		if inst.rect == {0, 40, 10, 50} && inst.color == WHITE {squares += 1}
	}
	testing.expect_value(t, squares, 1)

	r = uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 1)
	testing.expect_value(t, s.drops, 1)
	testing.expect_value(t, r.next, ui.Next_Frame{})
}

@(test)
a_drop_moves_the_key_and_its_end_is_reported_once_in_the_frame_after :: proc(t: ^testing.T) {
	a_drop_moves_the_key(t, false)
}

// Routing knows the target before the build, so build order decides nothing.
@(test)
a_target_built_before_its_source_gets_the_same_drop :: proc(t: ^testing.T) {
	a_drop_moves_the_key(t, true)
}

@(test)
a_press_that_stays_inside_the_drag_threshold_still_clicks_a_source :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)

	// 3 px is within the default threshold of 4.
	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {13, 10}})
	uitest.send(&f.h, ui.Pointer_Event{kind = .Up, pos = {13, 10}})
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.clicks, 1)
	testing.expect(t, !s.dragging)
	testing.expect(t, !r.next.asap, "no drag ended, so no frame is asked for")
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 0)
}

@(test)
a_target_that_takes_no_kind_is_never_over_and_gets_no_drop :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	s.takes = {}
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.dragging)
	testing.expect(t, !s.over)

	transfer_release(&f, &s)
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.left, 7)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.delivered, 0)
	testing.expect_value(t, s.cancelled, 1)
	testing.expect_value(t, s.ended_on, ui.Id(0))
}

// The target takes rows while the drag is over it and stops just before the
// release. Routing still names it, from the frame before, and its own call
// then refuses. The end says so: it names no target.
@(test)
a_target_that_declines_in_the_frame_of_the_release_gets_no_drop_and_the_end_says_so :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.over)

	s.takes = {}
	r := transfer_release(&f, &s)
	testing.expect(t, !s.over)
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.left, 7)
	testing.expect_value(t, s.right, 0)
	testing.expect(t, r.next.asap)

	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 1)
	testing.expect_value(t, s.delivered, 0)
	testing.expect_value(t, s.cancelled, 1)
	testing.expect_value(t, s.ended, 7)
	testing.expect_value(t, s.ended_on, ui.Id(0))
	testing.expect_value(t, s.left, 7)
	testing.expect_value(t, s.right, 0)
}

@(test)
a_target_that_is_not_built_in_the_frame_of_the_release_gets_no_drop :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.over)

	s.hide_target = true
	transfer_release(&f, &s)
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.left, 7)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.delivered, 0)
	testing.expect_value(t, s.cancelled, 1)
}

// Escape ends the drag and lets go of the button's capture. This guards
// against a router that only forgets the drag and leaves the button held: it
// starts the drag again at the next pointer event, because the button is
// still down past the threshold and no drag is in progress, and the release
// then delivers it. Here the release is over the target, so that router would
// move the key.
@(test)
escape_cancels_before_a_binding_sees_it_and_the_release_after_it_does_nothing :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.dragging && s.over && s.held)

	uitest.send(&f.h, ui.Key_Event{key = .Escape, down = true})
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.dragging && !s.over && !s.held, "no drag is in progress after Escape")
	testing.expect_value(t, s.cancel_keys, 0) // the binding of Escape to Cancel never saw the key
	testing.expect_value(t, s.ends, 0)
	testing.expect(t, r.next.asap)
	uitest.send(&f.h, ui.Key_Event{key = .Escape})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 1)
	testing.expect_value(t, s.cancelled, 1)
	testing.expect_value(t, s.ended, 7)
	testing.expect_value(t, s.ended_on, ui.Id(0))

	// The pointer moves on with the button still down, and nothing starts.
	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {75, 12}})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.dragging && !s.over && !s.held, "a move after Escape starts no drag")

	r = transfer_release(&f, &s)
	testing.expect_value(t, s.clicks, 0)
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.left, 7)
	testing.expect_value(t, s.right, 0)
	testing.expect(t, !s.dragging, "no drag is in progress after the release")
	testing.expect(t, !r.next.asap, "the release ended nothing")
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 1)

	// With no drag in progress, Escape is a key like any other.
	uitest.key(&f.h, "escape")
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.cancel_keys, 1)
}

@(test)
a_release_over_nothing_cancels_and_moves_nothing :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)

	transfer_release(&f, &s, {150, 100})
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.clicks, 0)
	testing.expect_value(t, s.left, 7)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.delivered, 0)
	testing.expect_value(t, s.cancelled, 1)
	testing.expect_value(t, s.ended_on, ui.Id(0))
}

// The drag lives with the window, not with the box it began on.
@(test)
a_drag_goes_on_while_its_source_is_not_built :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)

	s.hide_source = true
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, len(r.findings), 0)
	testing.expect(t, s.dragging)
	testing.expect_value(t, s.dragged, 7)
	testing.expect(t, s.over)
	preview, found := uitest.find(&f.h, {name = "Preview"})
	testing.expect(t, found)
	testing.expect_value(t, preview.rect, ui.Rect{{60, 0}, {80, 10}})
	testing.expect_value(t, s.ends, 0)

	// It still follows the pointer, and the release delivers it.
	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {80, 15}})
	uitest.run(&f.h, &s, transfer_build)
	preview, _ = uitest.find(&f.h, {name = "Preview"})
	testing.expect_value(t, preview.rect, ui.Rect{{70, 5}, {90, 15}})
	testing.expect(t, s.over)

	transfer_release(&f, &s, {80, 15})
	testing.expect_value(t, s.drops, 1)
	testing.expect_value(t, s.right, 7)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.delivered, 1)
	testing.expect_value(t, s.cancelled, 0)
}

@(test)
a_window_that_loses_focus_cancels_the_drag_and_the_release_after_it_does_nothing :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)

	uitest.send(&f.h, ui.Window_Event{kind = .Focus_Lost})
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.dragging && !s.over && !s.held)
	testing.expect(t, r.next.asap)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 1)
	testing.expect_value(t, s.cancelled, 1)
	testing.expect_value(t, s.ended_on, ui.Id(0))

	transfer_release(&f, &s)
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.clicks, 0)
	testing.expect_value(t, s.left, 7)
}

// What can lie over a target and keep a drag from it.
Cover :: enum u8 {
	Menu, // a menu in the layer above, which covers the target exactly
	Modal, // a modal dialog, whose scrim covers the whole window
	Disabled_Control, // a disabled button built after the target, at the target's place
}

// A menu and a modal's scrim block the pointer, and a disabled control takes
// a press and passes none on. A drag ends where a press does: it is not over
// the target under any of them, and a release there drops nothing.
@(test)
a_box_that_stops_a_press_above_a_target_keeps_the_drag_from_it :: proc(t: ^testing.T) {
	for cover in Cover {
		f: Instant
		s := new_transfer_app()
		transfer_init(&f, &s)
		defer uitest.destroy(&f.h)
		transfer_hold(&f, &s)
		testing.expect(t, s.over)

		switch cover {
		case .Menu:
			s.menu = ui.Popup_Open{anchor = {60, 0}}
		case .Modal:
			s.dialog = ui.Popup_Open{}
		case .Disabled_Control:
			s.disabled_cover = true
		}
		uitest.run(&f.h, &s, transfer_build)
		testing.expectf(t, s.dragging, "%v: the drag does not go on", cover)
		testing.expectf(t, !s.over, "%v: the target under it is over", cover)

		transfer_release(&f, &s)
		testing.expectf(t, s.drops == 0 && s.left == 7, "%v: the target under it got the drop", cover)
		uitest.run(&f.h, &s, transfer_build)
		testing.expectf(t, s.delivered == 0 && s.cancelled == 1, "%v: %d ends named a target and %d named none", cover, s.delivered, s.cancelled)
	}
}

@(test)
a_target_of_another_kind_is_not_over_and_gets_no_drop :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	s.takes = {.Tab}
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, !s.over)

	transfer_release(&f, &s)
	testing.expect_value(t, s.drops, 0)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.cancelled, 1)
}

// Two targets at the same place. The upper one takes no rows, so the drag is
// over the lower one, which gets the one drop.
@(test)
a_target_that_declines_lets_the_drag_through_to_the_target_under_it :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	s.upper = bit_set[Drag]{}
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.over)
	testing.expect(t, !s.upper_over)

	transfer_release(&f, &s)
	testing.expect_value(t, s.drops, 1)
	testing.expect_value(t, s.upper_drops, 0)
	testing.expect_value(t, s.right, 7)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.delivered, 1)
	testing.expect(t, s.ended_on == s.target && s.ended_on != s.upper_target, "the end names the lower target")
}

// The upper target takes rows while the drag is over it and stops just before
// the release. The release is the upper target's alone: the target under it
// was never over, and gets nothing.
@(test)
a_target_that_declines_only_in_the_frame_of_the_release_does_not_hand_the_drop_on :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	s.upper = bit_set[Drag]{.Row}
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.upper_over)
	testing.expect(t, !s.over)

	s.upper = bit_set[Drag]{}
	transfer_release(&f, &s)
	testing.expect_value(t, s.upper_drops, 0)
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.left, 7)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.delivered, 0)
	testing.expect_value(t, s.cancelled, 1)
}

// The upper target blocks the pointer, as a menu or a dialog does. It takes a
// drag of a kind it takes, and whether it takes the kind or not, no drag goes
// through it to the target under it.
@(test)
a_target_that_blocks_the_pointer_takes_a_drag_and_lets_none_through :: proc(t: ^testing.T) {
	for takes in ([2]bit_set[Drag]{{.Row}, {}}) {
		f: Instant
		s := new_transfer_app()
		s.upper, s.upper_blocks = takes, true
		transfer_init(&f, &s)
		defer uitest.destroy(&f.h)
		transfer_hold(&f, &s)
		testing.expect_value(t, s.upper_over, takes == {.Row})
		testing.expectf(t, !s.over, "taking %v: the drag is over the target under the one that blocks", takes)

		transfer_release(&f, &s)
		testing.expect_value(t, s.upper_drops, 1 if takes == {.Row} else 0)
		testing.expect_value(t, s.drops, 0)
		testing.expect_value(t, s.left, 7)
		uitest.run(&f.h, &s, transfer_build)
		testing.expect_value(t, s.delivered, 1 if takes == {.Row} else 0)
		testing.expect_value(t, s.cancelled, 0 if takes == {.Row} else 1)
	}
}

// The offer is copied when the button goes down. The source offers 9 from the
// next frame on, and the drag still carries 7.
@(test)
a_drag_carries_the_key_its_source_offered_when_the_button_went_down :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)

	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&f.h, &s, transfer_build)
	s.offer = 9
	uitest.run(&f.h, &s, transfer_build)
	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.dragged, 7)

	transfer_release(&f, &s)
	testing.expect_value(t, s.dropped, 7)
	testing.expect_value(t, s.right, 7)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ended, 7)
}

// A box is the source of one thing and takes the kinds of one enum once: the
// last call on a box is the one that counts.
@(test)
a_second_declaration_on_a_box_replaces_the_first :: proc(t: ^testing.T) {
	// The source offers 7 and then 8, and the target takes rows and then none.
	{
		f: Instant
		s := new_transfer_app()
		s.offer_again = 8
		s.takes_again = bit_set[Drag]{}
		transfer_init(&f, &s)
		defer uitest.destroy(&f.h)
		transfer_hold(&f, &s)
		testing.expect_value(t, s.dragged, 8)
		testing.expect(t, !s.over, "the target takes rows by its first call only, and is over")
		transfer_release(&f, &s)
		testing.expect_value(t, s.drops, 0)
	}
	// The target takes none and then rows. The drop is reported to one call.
	{
		f: Instant
		s := new_transfer_app()
		s.takes = {}
		s.takes_again = bit_set[Drag]{.Row}
		transfer_init(&f, &s)
		defer uitest.destroy(&f.h)
		transfer_hold(&f, &s)
		testing.expect(t, s.over)
		transfer_release(&f, &s)
		testing.expect_value(t, s.drops, 1)
		testing.expect_value(t, s.right, 7)
	}
	// Both calls take rows, and still one of them reports the drop.
	{
		f: Instant
		s := new_transfer_app()
		s.takes_again = bit_set[Drag]{.Row}
		transfer_init(&f, &s)
		defer uitest.destroy(&f.h)
		transfer_hold(&f, &s)
		testing.expect(t, s.over)
		transfer_release(&f, &s)
		testing.expect_value(t, s.drops, 1)
		uitest.run(&f.h, &s, transfer_build)
		testing.expect_value(t, s.delivered, 1)
	}
}

// The window is 400 by 300 px. With the pointer at (395, 295) the preview of
// 20 by 10 px, grabbed 10 px in, spans x = 385 to 405 and y = 285 to 295: it
// passes the window's right edge. A box placed at a point would be flipped to
// the pointer's other side there, and the preview is not.
@(test)
a_preview_leaves_the_window_with_the_pointer :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)

	uitest.send(&f.h, ui.Pointer_Event{kind = .Move, pos = {395, 295}})
	uitest.run(&f.h, &s, transfer_build)
	preview, found := uitest.find(&f.h, {name = "Preview"})
	testing.expect(t, found)
	testing.expect_value(t, preview.rect, ui.Rect{{385, 285}, {405, 295}})
}

// Without a margin the preview's corner is at (60, 0) here. A margin of 12 px
// on top and 4 px on the left puts it at (64, 12): the preview hangs off the
// corner it would cover.
@(test)
a_margin_moves_the_preview_off_the_corner_it_was_grabbed_at :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	s.preview_margin = {12, 0, 0, 4}
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	preview, found := uitest.find(&f.h, {name = "Preview"})
	testing.expect(t, found)
	testing.expect_value(t, preview.rect, ui.Rect{{64, 12}, {84, 22}})
	testing.expect(t, s.over)
}

// The pointer rests at (70, 10) and the target moves away from under it and
// back. Which target a drag is over is found again after each pass, against
// the layout that pass made, so the frame that is shown has it right.
@(test)
a_target_that_moves_from_under_a_still_pointer_stops_being_over_in_that_frame :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.over)

	s.target_x = 160
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.over, "the target at x = 160 is still over")
	testing.expect_value(t, len(r.findings), 0)
	testing.expect(t, s.dragging)

	s.target_x = 60
	r = uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, s.over, "the target is back under the pointer and not over")
	testing.expect_value(t, len(r.findings), 0)
	testing.expect(t, !r.next.asap)
}

// The settle check builds a settled frame once more, with quiet routing. The
// target a drag is over is state, so that pass has it too: the target reports
// `over` in it, and builds its mark again, which the check compares.
@(test)
the_checking_build_keeps_the_target_a_drag_is_over :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)

	for _ in 0 ..< 2 {
		r := uitest.run(&f.h, &s, transfer_build)
		testing.expect(t, s.over, "the last pass built did not report the drag over the target")
		testing.expect_value(t, len(r.findings), 0)
		testing.expect(t, !r.next.asap)
	}
}

// The press at (5, 5) puts the preview's corner at (65, 5) with the pointer at
// (70, 10), so the pointer is inside the preview and inside the button that
// fills it. The button takes clicks and blocks the pointer wherever else it
// is built. In the preview it gets nothing, and the target under it gets the
// drop.
@(test)
a_button_inside_the_preview_gets_nothing_and_the_target_under_it_gets_the_drop :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	s.button_in_preview = true
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s, {5, 5})
	button, found := uitest.find(&f.h, {role = .Button, name = "In the preview"})
	testing.expect(t, found)
	testing.expect_value(t, button.rect, ui.Rect{{65, 5}, {85, 15}})
	testing.expect(t, !button.hovered)
	testing.expect(t, s.over, "the preview covers the target")
	for hit in f.h.cx.prev.routing.hitboxes {
		testing.expectf(t, hit.layer != ui.MAX_LAYERS - 1, "hit box %x is in the top layer", hit.id)
	}

	transfer_release(&f, &s)
	testing.expect_value(t, s.drops, 1)
	testing.expect_value(t, s.right, 7)
	testing.expect_value(t, s.preview_hits, 0)
}

Disabled_Source_App :: struct {
	disabled:  bool,
	dragging:  bool,
	drops:     int,
	cancelled: int,
}

// A button that is a drag source, and a target for what it offers at (60, 0).
disabled_source_build :: proc(cx: ^ui.Context, s: ^Disabled_Source_App) {
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		source: ui.Signal
		if ui.button(cx, "Source", &source, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 0, top = 0}}, disabled = s.disabled) {
			ui.drag_source(cx, Drag.Row, 7)
		}
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 60, top = 0}}, id = "target") {
			if ui.drop_target(cx, Drag, {.Row}).dropped != nil {s.drops += 1}
		}
	}
	_, s.dragging = ui.dragging(cx, Drag)
	if _, target, ended := ui.drag_ended(cx, Drag); ended && target == 0 {s.cancelled += 1}
}

// A control that is disabled while it is pressed lets go of its press. When
// that press is a drag, the drag ends with it, and its end is reported like
// every other.
@(test)
a_source_that_is_disabled_while_it_is_dragged_cancels_its_drag :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Disabled_Source_App
	uitest.run(&h, &s, disabled_source_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&h, &s, disabled_source_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&h, &s, disabled_source_build)
	testing.expect(t, s.dragging)

	s.disabled = true
	r := uitest.run(&h, &s, disabled_source_build)
	testing.expect(t, !s.dragging, "the drag goes on from a disabled source")
	testing.expect_value(t, s.cancelled, 0)
	testing.expect(t, r.next.asap)
	uitest.run(&h, &s, disabled_source_build)
	testing.expect_value(t, s.cancelled, 1)

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {70, 10}})
	uitest.run(&h, &s, disabled_source_build)
	testing.expect_value(t, s.drops, 0)
}

// A style that a preview shares with a control may carry a hover look, which
// makes the preview a box with state. The box an overlay opens with fades in
// when it has state, and the theme here fades over 60 ms. A preview does not:
// it is drawn in full in the frame the drag starts, and asks for no frame.
@(test)
a_preview_shows_at_once_also_with_a_hover_look_in_its_style :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s := new_transfer_app()
	s.preview_hover = true
	uitest.run(&h, &s, transfer_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&h, &s, transfer_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	r := uitest.run(&h, &s, transfer_build)
	last := r.draw.instances[len(r.draw.instances) - 1]
	testing.expect_value(t, last.rect, [4]f32{60, 0, 80, 10})
	testing.expect_value(t, last.color, BLUE)
	testing.expect(t, !r.next.asap, "the preview animates in")
}

// The target takes rows while the drag comes over it, and then takes none.
// Routing still names it for the first pass after that, from the frame
// before. Its own call knows better: it reports no drag over it in any pass.
@(test)
a_target_that_stops_taking_the_kind_is_told_of_no_drag_over_it_in_any_pass :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.over)

	s.takes = {}
	uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.over)
	testing.expect_value(t, s.over_while_declining, 0)
	testing.expect(t, s.dragging)
}

// The button goes down on the source a second time while its drag is still in
// progress: the release of the first press never arrived. The drag is
// cancelled, and its end is reported like every other.
@(test)
a_press_that_arrives_while_a_drag_is_in_progress_cancels_that_drag :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.dragging && s.over)

	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.dragging && !s.over)
	testing.expect(t, r.next.asap)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.ends, 1)
	testing.expect_value(t, s.cancelled, 1)
	testing.expect_value(t, s.drops, 0)

	// The new press is a press like any other: its release clicks the source.
	transfer_release(&f, &s, {10, 10})
	testing.expect_value(t, s.clicks, 1)
	testing.expect_value(t, s.drops, 0)
}

Clipped_Source_App :: struct {
	dragging: bool,
}

// A box of 30 by 20 px at (20, 0) clips a source of 40 by 20 px that starts
// 10 px left of it. So the source spans x = 10 to 50, and shows from x = 20.
clipped_source_build :: proc(cx: ^ui.Context, s: ^Clipped_Source_App) {
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		if ui.div(cx, {w = ui.px(30), h = ui.px(20), clip = true, float = ui.Float_Pin{left = 20, top = 0}}) {
			if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = -10, top = 0}}, id = "source") {
				ui.drag_source(cx, Drag.Row, 7)
			}
		}
	}
	_, s.dragging = ui.dragging(cx, Drag)
	if s.dragging {
		if ui.drag_preview(cx, {w = ui.px(40), h = ui.px(20)}) {ui.set_accessible_name(cx, "Preview")}
	}
}

// The press at (25, 5) is 15 px in from the source's own left edge at x = 10,
// and 5 px in from the edge of what shows of it. The preview keeps the first:
// with the pointer at (70, 10) its corner is at (55, 5), where the source's
// corner would be. A press at (15, 5), on the part that is clipped away,
// reaches no box.
@(test)
a_source_is_grabbed_by_its_own_corner_also_where_it_is_clipped :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Clipped_Source_App
	uitest.run(&h, &s, clipped_source_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {15, 5}})
	uitest.run(&h, &s, clipped_source_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&h, &s, clipped_source_build)
	testing.expect(t, !s.dragging, "a press on the clipped part started a drag")
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {70, 10}})
	uitest.run(&h, &s, clipped_source_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {25, 5}})
	uitest.run(&h, &s, clipped_source_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&h, &s, clipped_source_build)
	testing.expect(t, s.dragging)
	preview, found := uitest.find(&h, {name = "Preview"})
	testing.expect(t, found)
	testing.expect_value(t, preview.rect, ui.Rect{{55, 5}, {95, 25}})
}

Kinds_App :: struct {
	row_dragging, card_dragging: bool,
	tabs_over, cards_over:       bool,
	tab_drops:                   int,
	row_ends, card_ends:         int,
	card_key:                    u64,
}

// A source of the card 5 at the window's top left corner. Card_Drag.Card and
// Drag.Tab are both the first value of their enum, and so the same number. A
// target for tabs is at (60, 0), and a target for cards at (60, 30).
kinds_build :: proc(cx: ^ui.Context, s: ^Kinds_App) {
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 0, top = 0}}, id = "card") {
			ui.drag_source(cx, Card_Drag.Card, 5)
		}
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 60, top = 0}}, id = "tabs") {
			drop := ui.drop_target(cx, Drag, {.Tab})
			s.tabs_over = drop.over != nil
			if drop.dropped != nil {s.tab_drops += 1}
		}
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 60, top = 30}}, id = "cards") {
			s.cards_over = ui.drop_target(cx, Card_Drag, {.Card}).over != nil
		}
	}
	_, s.row_dragging = ui.dragging(cx, Drag)
	card: ui.Dragged(Card_Drag)
	card, s.card_dragging = ui.dragging(cx, Card_Drag)
	if s.card_dragging {s.card_key = card.key}
	if _, _, ended := ui.drag_ended(cx, Drag); ended {s.row_ends += 1}
	if _, _, ended := ui.drag_ended(cx, Card_Drag); ended {s.card_ends += 1}
}

// The enum is part of a kind. A card is no tab, though both are the number 0:
// the target for tabs does not take it, and a reader that asks by another
// enum is told of no drag and of no end.
@(test)
a_drag_is_read_and_taken_by_the_enum_of_its_kind_only :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Kinds_App
	uitest.run(&h, &s, kinds_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&h, &s, kinds_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&h, &s, kinds_build)
	testing.expect(t, s.card_dragging)
	testing.expect_value(t, s.card_key, 5)
	testing.expect(t, !s.row_dragging, "a card is reported as a drag of the other enum")
	testing.expect(t, !s.tabs_over, "the target for tabs takes a card")

	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 40}})
	uitest.run(&h, &s, kinds_build)
	testing.expect(t, s.cards_over)

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {70, 10}})
	uitest.run(&h, &s, kinds_build)
	testing.expect_value(t, s.tab_drops, 0)
	uitest.run(&h, &s, kinds_build)
	testing.expect_value(t, s.card_ends, 1)
	testing.expect_value(t, s.row_ends, 0)
}

Plain_Drag_App :: struct {
	moved:    ui.Logical,
	dragging: bool,
	over:     bool,
	drops:    int,
	ends:     int,
}

// A box that senses Drag and is no drag source, beside a target for rows.
plain_drag_build :: proc(cx: ^ui.Context, s: ^Plain_Drag_App) {
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 0, top = 0}}, id = "handle") {
			s.moved += ui.interact(cx, {.Drag}).drag_delta
		}
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 60, top = 0}}, id = "target") {
			drop := ui.drop_target(cx, Drag, {.Row})
			s.over = drop.over != nil
			if drop.dropped != nil {s.drops += 1}
		}
	}
	_, s.dragging = ui.dragging(cx, Drag)
	if _, _, ended := ui.drag_ended(cx, Drag); ended {s.ends += 1}
}

// A slider or a thumb drags as it always did: it reads its drag_delta, and
// nothing is dragged between boxes.
@(test)
a_held_box_that_is_no_source_drags_nothing_between_boxes :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Plain_Drag_App
	uitest.run(&h, &s, plain_drag_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&h, &s, plain_drag_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&h, &s, plain_drag_build)
	testing.expect_value(t, s.moved, ui.Logical{60, 0})
	testing.expect(t, !s.dragging)
	testing.expect(t, !s.over)

	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {70, 10}})
	r := uitest.run(&h, &s, plain_drag_build)
	testing.expect_value(t, s.drops, 0)
	testing.expect(t, !r.next.asap)
	uitest.run(&h, &s, plain_drag_build)
	testing.expect_value(t, s.ends, 0)
}

// A third enum of drag kinds.
Card_Drag :: enum u8 {
	Card,
}

// What a debug build stops with when one box names a third enum of kinds.
DROP_TARGET_ENUMS_MESSAGE :: "ui.drop_target: a box takes drag kinds of at most two enum types"

Three_Enums_App :: struct {
	over_row, over_card: bool,
}

// A source of a row at the window's top left corner, a source of a card under
// it at (0, 30), and at (60, 0) a target that names three enums of kinds.
three_enums_build :: proc(cx: ^ui.Context, s: ^Three_Enums_App) {
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 0, top = 0}}, id = "row") {ui.drag_source(cx, Drag.Row, 1)}
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 0, top = 30}}, id = "card") {ui.drag_source(cx, Card_Drag.Card, 2)}
		if ui.div(cx, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 60, top = 0}}, id = "target") {
			rows := ui.drop_target(cx, Drag, {.Row})
			ui.drop_target(cx, ui.Drag_Std, {.Files})
			cards := ui.drop_target(cx, Card_Drag, {.Card})
			s.over_row, s.over_card = rows.over != nil, cards.over != nil
		}
	}
}

// A box takes kinds of at most two enums, so that what a frame records of its
// targets is bounded by its boxes. A release build takes nothing for a third
// enum and keeps the first two.
@(test)
a_third_enum_of_kinds_on_one_box_is_a_programmer_error :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}})
	defer uitest.destroy(&h)
	s: Three_Enums_App
	when ODIN_DEBUG {testing.expect_assert(t, DROP_TARGET_ENUMS_MESSAGE)}
	uitest.run(&h, &s, three_enums_build)
	testing.expect(t, !ODIN_DEBUG, "a debug build goes on past a third enum of kinds on one box")

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 40}})
	uitest.run(&h, &s, three_enums_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&h, &s, three_enums_build)
	testing.expect(t, !s.over_card, "the card, of the third enum, is over the target")
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {70, 10}})
	uitest.run(&h, &s, three_enums_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&h, &s, three_enums_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {70, 10}})
	uitest.run(&h, &s, three_enums_build)
	testing.expect(t, s.over_row, "the row, of the first enum, is not over the target")
}

@(private = "file")
expect_color :: proc(t: ^testing.T, got, want: draw.Color, what: string, loc := #caller_location) {
	close := true
	for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(want[c])) <= 2}
	testing.expectf(t, close, "%s is %v, expected %v", what, got, want, loc = loc)
}

// A drag in progress as pixels, on the backend and in the reference renderer.
// The window is the theme's background, (59, 65, 77). The red source spans
// x = 0 to 40 and y = 0 to 20, and the green target x = 60 to 100. The press
// at (8, 8) and the pointer at (70, 10) put the blue preview, 20 by 10 px, at
// x = 62 to 82 and y = 2 to 12, above the target. The target shows its mark
// while the drag is over it: white, on its lowest 4 px, y = 16 to 20.
@(test)
a_preview_is_drawn_above_the_target_it_is_over :: proc(t: ^testing.T) {
	f: Instant
	instant_init(&f, {120, 80})
	defer uitest.destroy(&f.h)
	s := new_transfer_app()
	uitest.run(&f.h, &s, transfer_build)
	transfer_hold(&f, &s, {8, 8})
	testing.expect(t, s.over)

	backend, backend_err := gpu.capture_list(uitest.last_draw(&f.h), nil)
	defer delete(backend.pixels)
	reference, reference_err := gpu.reference_render(uitest.last_draw(&f.h), nil)
	defer delete(reference.pixels)
	testing.expect_value(t, backend_err, gpu.Error.None)
	testing.expect_value(t, reference_err, gpu.Error.None)
	if len(backend.pixels) != len(reference.pixels) || len(backend.pixels) == 0 {
		testing.expectf(t, false, "the renderers return %d and %d bytes", len(backend.pixels), len(reference.pixels))
		return
	}
	differing := 0
	for i in 0 ..< len(backend.pixels) {
		if abs(int(backend.pixels[i]) - int(reference.pixels[i])) > 2 {differing += 1}
	}
	testing.expectf(t, differing == 0, "%d channels differ by more than 2 between capture_list and reference_render", differing)

	window := draw.Color{59, 65, 77, 255}
	for img in ([2]image.Image{backend, reference}) {
		expect_color(t, canvas_pixel(img, 70, 6), BLUE, "the preview above the target")
		expect_color(t, canvas_pixel(img, 62, 2), BLUE, "the preview's top left pixel")
		expect_color(t, canvas_pixel(img, 81, 11), BLUE, "the preview's bottom right pixel")
		expect_color(t, canvas_pixel(img, 90, 6), GREEN, "the target right of the preview")
		expect_color(t, canvas_pixel(img, 61, 6), GREEN, "the target left of the preview")
		expect_color(t, canvas_pixel(img, 70, 1), GREEN, "the target above the preview")
		expect_color(t, canvas_pixel(img, 70, 13), GREEN, "the target under the preview's lower edge")
		expect_color(t, canvas_pixel(img, 70, 17), WHITE, "the target's mark of a drag over it")
		expect_color(t, canvas_pixel(img, 20, 10), RED, "the source")
		expect_color(t, canvas_pixel(img, 50, 10), window, "the window between the source and the target")
		expect_color(t, canvas_pixel(img, 70, 21), window, "the window under the target")
	}
}

Held_Source_App :: struct {
	disabled:     bool,
	dragging:     bool, // the label built before the source saw a drag in progress
	opened:       int,
	ends:         int,
	ended_on:     ui.Id,
}

// The source is built after a label that reads the drag, so a cancel made
// while the source is built comes after that label in the pass.
held_source_build :: proc(cx: ^ui.Context, s: ^Held_Source_App) {
	s.dragging = false
	if ui.action(cx, Cmd.Open) {s.opened += 1}
	if ui.div(cx, {w = ui.grow(), h = ui.grow()}) {
		if _, dragging := ui.dragging(cx, Drag); dragging {
			s.dragging = true
			ui.label(cx, "Dragging")
		}
		source: ui.Signal
		if ui.button(cx, "Source", &source, {w = ui.px(40), h = ui.px(20), float = ui.Float_Pin{left = 0, top = 0}}, disabled = s.disabled) {
			ui.drag_source(cx, Drag.Row, 7)
		}
	}
	if _, target, ended := ui.drag_ended(cx, Drag); ended {
		s.ends += 1
		s.ended_on = target
	}
}

// A source disabled while its drag is in progress cancels the drag in the
// middle of a build pass. The label built before the source saw the drag, so
// the frame is built again without it; before, the checking build of uitest
// found the second pass unlike the first and panicked, and a release build
// showed the drag for one more frame. The pointer rests where no target or
// hover changes to force that second pass: over empty space, and over the
// source itself.
@(test)
a_source_disabled_mid_drag_shows_no_drag_in_the_frame_it_is_disabled :: proc(t: ^testing.T) {
	for rest in ([2]ui.Logical{{150, 100}, {16, 10}}) {
		h: uitest.Harness
		fixtures.init(&h, {size = {400, 300}})
		defer uitest.destroy(&h)
		s: Held_Source_App
		uitest.run(&h, &s, held_source_build)
		uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
		uitest.run(&h, &s, held_source_build)
		uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = rest})
		uitest.run(&h, &s, held_source_build)
		testing.expectf(t, s.dragging, "rest %v: the drag is in progress", rest)

		s.disabled = true
		r := uitest.run(&h, &s, held_source_build)
		_, shown := uitest.find(&h, {role = .Label, name = "Dragging"})
		testing.expectf(t, !shown && !s.dragging, "rest %v: the frame shown after the cancel shows no drag", rest)
		testing.expect_value(t, len(r.findings), 0)
		uitest.run(&h, &s, held_source_build)
		testing.expectf(t, s.ends == 1 && s.ended_on == 0, "rest %v: the next frame reports one cancel, got %d ends on %v", rest, s.ends, s.ended_on)
	}
}

// Holding Escape down repeats the key. The press that cancels a drag reaches
// no binding, and neither do its repeats, so a dialog under the drag stays
// open however long Escape is held. Once Escape is let go, its next press is
// a key like any other.
@(test)
a_held_escape_that_cancels_a_drag_reaches_no_binding_until_it_is_let_go :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.dragging)

	uitest.send(&f.h, ui.Key_Event{key = .Escape, down = true})
	uitest.send(&f.h, ui.Key_Event{key = .Escape, down = true, repeat = true})
	uitest.run(&f.h, &s, transfer_build)
	uitest.send(&f.h, ui.Key_Event{key = .Escape, down = true, repeat = true})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.dragging)
	testing.expect_value(t, s.cancel_keys, 0)

	uitest.send(&f.h, ui.Key_Event{key = .Escape})
	uitest.send(&f.h, ui.Key_Event{key = .Escape, down = true})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.cancel_keys, 1)
}

// The Escape that cancels a drag also ends a chord in progress, as Escape
// does when no drag is in progress, so the next keystroke does not complete
// it.
@(test)
the_escape_that_cancels_a_drag_ends_a_chord_in_progress :: proc(t: ^testing.T) {
	k: Keys
	keys_init(&k, {400, 300}, {{"ctrl-k ctrl-o", .Open, ""}})
	defer keys_destroy(&k)
	s: Held_Source_App
	uitest.run(&k.h, &s, held_source_build)
	uitest.send(&k.h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&k.h, &s, held_source_build)
	uitest.send(&k.h, ui.Pointer_Event{kind = .Move, pos = {150, 100}})
	uitest.run(&k.h, &s, held_source_build)
	testing.expect(t, s.dragging)

	uitest.key(&k.h, "ctrl-k")
	uitest.run(&k.h, &s, held_source_build)
	uitest.send(&k.h, ui.Key_Event{key = .Escape, down = true})
	uitest.send(&k.h, ui.Key_Event{key = .Escape})
	uitest.run(&k.h, &s, held_source_build)
	testing.expect(t, !s.dragging)
	uitest.key(&k.h, "ctrl-o")
	uitest.run(&k.h, &s, held_source_build)
	testing.expect_value(t, s.opened, 0)
}

// A platform reports a press that ends without a release, as when Windows
// takes the capture away from the window, as a Cancel. It is no release: a
// drag held over a target is cancelled and drops nothing, and a press that
// never became a drag does not click.
@(test)
a_cancelled_press_drops_no_drag_and_clicks_nothing :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.over)

	uitest.send(&f.h, ui.Pointer_Event{kind = .Cancel, pos = {70, 10}, button = .Left})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.dragging && !s.over && !s.held)
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.drops, 0)
	testing.expect_value(t, s.cancelled, 1)
	testing.expect_value(t, s.left, 7)

	uitest.send(&f.h, ui.Pointer_Event{kind = .Down, pos = {10, 10}})
	uitest.run(&f.h, &s, transfer_build)
	uitest.send(&f.h, ui.Pointer_Event{kind = .Cancel, pos = {10, 10}, button = .Left})
	uitest.run(&f.h, &s, transfer_build)
	testing.expect_value(t, s.clicks, 0)
	testing.expect(t, !s.held)
}

// A target that stops taking the kind, with nothing else changed, hands the
// drag to the target under it in the frame that is shown. Only the change of
// the drop target makes that frame build a second pass.
@(test)
a_target_that_starts_declining_hands_the_drag_to_the_one_under_it_in_that_frame :: proc(t: ^testing.T) {
	f: Instant
	s := new_transfer_app()
	s.upper = bit_set[Drag]{.Row}
	transfer_init(&f, &s)
	defer uitest.destroy(&f.h)
	transfer_hold(&f, &s)
	testing.expect(t, s.upper_over)
	testing.expect(t, !s.over)

	s.upper = bit_set[Drag]{}
	r := uitest.run(&f.h, &s, transfer_build)
	testing.expect(t, !s.upper_over)
	testing.expect(t, s.over, "the lower target is over in the frame shown")
	testing.expect_value(t, len(r.findings), 0)
}
