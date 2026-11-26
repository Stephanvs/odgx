// Run from odgx/:  odin test examples/workbench_test -collection:odgx=.
//
// Drives the workbench from workbench.odin with synthetic input: no window, no
// GPU, no OS. The harness feeds events into the same `ui.frame` the host calls,
// measures text with the real fonts and the portable rasterizer, and exposes
// each frame's box tree (role, name, text, rect, focus) for assertions. Time
// moves only when a test moves it, so every run is identical.
package workbench_test

import "core:strings"
import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"
import wb "../workbench"

Fixture :: struct {
	km:  ui.Keymap,
	h:   uitest.Harness,
	app: wb.Workbench,
}

fixture_init :: proc(f: ^Fixture, symbols := 2_000) {
	ui.keymap_init(&f.km)
	wb.keymap_build(&f.km)
	// The keymap follows this OS, so the harness reads "mod" the same way.
	fixtures.init(&f.h, {size = {1280, 800}, keymap = &f.km, icon_font = wb.ICON_FONT, os = ui.DEFAULT_OS})
	wb.workbench_init(&f.app, symbol_count = symbols)
}

fixture_destroy :: proc(f: ^Fixture) {
	wb.workbench_destroy(&f.app)
	uitest.destroy(&f.h)
	ui.keymap_destroy(&f.km)
}

// Runs frames until every queued event is consumed (one frame per discrete
// event, as the host would) and returns the last frame's result.
step :: proc(f: ^Fixture) -> ui.Frame_Result {
	return uitest.run(&f.h, &f.app, wb.workbench_build)
}

@(test)
palette_runs_a_command_from_the_keyboard :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	wb.open_symbol(&f.app, 3)
	wb.open_symbol(&f.app, 7)
	tabs_before := len(f.app.docs)

	step(&f) // the first frame: now there is a layout for input to land on
	testing.expect(t, !ui.popup_is_open(f.app.palette.popup))

	uitest.key(&f.h, "mod-shift-p")
	step(&f)
	testing.expect(t, ui.popup_is_open(f.app.palette.popup), "the binding opens the palette")
	query, found := uitest.find(&f.h, {role = .Text_Field, name = "Execute a command…"})
	testing.expect(t, found && query.focused, "a modal focuses its first field when it opens")

	// Typed ahead in one burst with the shortcut above, these characters would
	// still land in the palette: each frame consumes input only up to the first
	// event that can move focus.
	uitest.type_text(&f.h, "close tab")
	step(&f)
	rows := uitest.find_all(&f.h, {role = .List_Item, within = .Dialog})
	testing.expect_value(t, len(rows), 1)
	testing.expect(t, len(rows) == 1 && strings.contains(rows[0].text, "Close Tab"))

	uitest.key(&f.h, "enter")
	step(&f)
	testing.expect(t, !ui.popup_is_open(f.app.palette.popup), "running a command closes the palette")
	testing.expect_value(t, len(f.app.docs), tabs_before - 1)
}

@(test)
right_click_menu_copies_the_symbol_name :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	step(&f)

	rows := uitest.find_all(&f.h, {role = .List_Item, within = .List})
	if !testing.expect(t, len(rows) > 3, "the list builds its visible rows") {return}

	uitest.click(&f.h, rows[2], .Right)
	step(&f)
	testing.expect(t, ui.popup_is_open(f.app.symbol_menu))
	testing.expect_value(t, f.app.list.selected, 2)

	item, found := uitest.find(&f.h, {role = .Menu_Item, contains = "Copy Name"})
	if !testing.expect(t, found) {return}
	uitest.click(&f.h, item)
	step(&f)
	testing.expect(t, !ui.popup_is_open(f.app.symbol_menu), "choosing an item closes its menu")
	testing.expect_value(t, uitest.clipboard(&f.h), f.app.symbols[f.app.filtered[2]].name)
}

@(test)
filter_narrows_the_list_and_arrows_move_the_selection :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	step(&f)

	uitest.key(&f.h, "mod-p") // focus the filter
	uitest.type_text(&f.h, "walk_tree")
	step(&f)
	testing.expect_value(t, len(f.app.filtered), 250) // one name in eight, of 2,000

	uitest.key(&f.h, "tab") // the list is the next tab stop after the filter
	uitest.key(&f.h, "down")
	uitest.key(&f.h, "down")
	step(&f)
	testing.expect_value(t, f.app.list.selected, 2)
	list, _ := uitest.find(&f.h, {role = .List})
	testing.expect(t, list.focused)
}

@(test)
an_idle_window_asks_for_no_frames :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	defer fixture_destroy(&f)
	step(&f)

	r := step(&f) // nothing happened since the previous frame
	testing.expect(t, !r.next.asap, "no animation is running and no work is pending")
	testing.expect_value(t, r.next.deadline_ns, i64(0)) // no timer is armed
	testing.expect(t, !r.present, "an unchanged frame is not presented again")
}
