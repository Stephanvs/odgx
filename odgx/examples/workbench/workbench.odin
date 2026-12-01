// Run from odgx/:  odin run examples/workbench -collection:odgx=.
// The headless test in ../workbench_test imports this package.
//
// An editor-style window in the manner of Zed: custom title bar, a symbol panel
// with a filter field over a virtualized list of 100,000 symbols whose rows
// show the part of each name that the filter matched, a tab bar
// whose tabs reorder by dragging, a document view that scrolls, a status bar,
// and a command palette that opens on a key binding as a modal overlay.
// Keyboard first: every command has a binding, Tab moves focus, the list and
// the palette navigate with the arrow keys.
package workbench

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "odgx:host"
import "odgx:text"
import "odgx:ui"
import example_style "odgx:examples"

// ---------------------------------------------------------------------------
// Commands. Any enum can be an action: the keymap binds chords to its values
// and `ui.action` asks whether one was routed to the current scope.
// ---------------------------------------------------------------------------

Cmd :: enum u16 {
	Toggle_Palette,
	Focus_Filter,
	Close_Tab,
	Next_Tab,
	Prev_Tab,
	Copy_Symbol_Name,
	Reveal_In_Graph,
	Show_Symbol_Menu,
}

CMD_TITLES := [Cmd]string {
	.Toggle_Palette   = "Toggle Command Palette",
	.Focus_Filter     = "Focus Symbol Filter",
	.Close_Tab        = "Close Tab",
	.Next_Tab         = "Next Tab",
	.Prev_Tab         = "Previous Tab",
	.Copy_Symbol_Name = "Copy Symbol Name",
	.Reveal_In_Graph  = "Reveal in Graph",
	.Show_Symbol_Menu = "Show Symbol Menu",
}

// The application's keymap. Later bindings win over earlier ones, so the
// framework defaults go first. "mod" is Ctrl on Windows and Linux, Cmd on macOS.
keymap_build :: proc(km: ^ui.Keymap) {
	bind :: proc(km: ^ui.Keymap, chord: string, cmd: Cmd, key_context := "") {
		// These chords are literals in our own code, so a parse failure is a bug.
		// Chords read from a user's config file would report the error instead.
		err := ui.keymap_bind(km, chord, cmd, key_context)
		assert(err == .None, "a built-in key binding does not parse")
	}

	ui.keymap_add_defaults(km)
	bind(km, "mod-shift-p", Cmd.Toggle_Palette)
	bind(km, "mod-p", Cmd.Focus_Filter)
	bind(km, "mod-w", Cmd.Close_Tab)
	bind(km, "ctrl-tab", Cmd.Next_Tab)
	bind(km, "ctrl-shift-tab", Cmd.Prev_Tab)
	bind(km, "mod-c", Cmd.Copy_Symbol_Name, ui.CTX_LIST) // only while a list has focus
	bind(km, "shift-f10", Cmd.Show_Symbol_Menu, ui.CTX_LIST) // the context menu from the keyboard
	bind(km, "menu", Cmd.Show_Symbol_Menu, ui.CTX_LIST)
}

// ---------------------------------------------------------------------------
// Drags. What can be dragged in this window is an enum of the application's,
// as its commands are. A drag carries one of these kinds and a key, which for
// a tab is its document's id. The framework copies both and never holds the
// document, so the application looks the document up when the drop arrives.
// ---------------------------------------------------------------------------

Drag :: enum u8 {
	Tab,
}

// ---------------------------------------------------------------------------
// Icons. The framework ships no icon set: which icons an application uses is
// part of its own look. This example embeds the Lucide icon font, taken from
// the lucide-static package, as `icons.ttf` next to this file.
// `icons.LICENSE.txt` names the package version and holds its license.
//
// The codepoints come from the package's `font/info.json`. The comment on each
// constant names the Lucide icon it draws.
// ---------------------------------------------------------------------------

ICON_FONT :: #load("icons.ttf")

ICON_TREE       :: ui.Icon(0xE2F3) // tree-deciduous
ICON_COMMAND    :: ui.Icon(0xE09A) // command
ICON_GIT_BRANCH :: ui.Icon(0xE0E2) // git-branch
ICON_FUNCTION   :: ui.Icon(0xE22D) // square-function
ICON_METHOD     :: ui.Icon(0xE061) // box
ICON_TYPE       :: ui.Icon(0xE36A) // braces
ICON_FIELD      :: ui.Icon(0xE473) // variable

// ---------------------------------------------------------------------------
// Application state. Everything the user would be upset to lose lives here:
// text, selection, scroll position, open or closed. The framework keeps only
// visual leftovers (hover fades, caret blink), keyed by widget identity.
// ---------------------------------------------------------------------------

Symbol_Kind :: enum u8 {
	Function,
	Method,
	Type,
	Field,
}

Symbol :: struct {
	id:   u32,
	name: string,
	file: string,
	kind: Symbol_Kind,
}

Doc :: struct {
	id:     u32, // stable tab identity, so a tab keeps its look when others close
	symbol: u32,
	title:  string,
	scroll: ui.Scroll_State, // how far this document is scrolled: each document keeps its own place
}

Palette :: struct {
	popup:   ui.Popup,      // open or closed, plus where focus returns on close
	query:   ui.Text_Field, // fixed-capacity buffer, caret, selection, IME composition
	list:    ui.List_State, // scroll position and selected row
	matches: [dynamic]Cmd,
}

Workbench :: struct {
	arena:       virtual.Arena, // symbol names
	symbols:     [dynamic]Symbol,
	filtered:    [dynamic]u32, // indices into symbols, in display order
	filter:      ui.Text_Field,
	list:        ui.List_State,
	docs:        [dynamic]Doc,
	active_doc:  int,
	next_doc_id: u32,
	palette:     Palette,
	symbol_menu: ui.Popup,
	menu_symbol: u32,
	status:      string,
	focus_filter_requested: bool, // set by the palette; read on the next build
}

main :: proc() {
	km: ui.Keymap
	ui.keymap_init(&km)
	defer ui.keymap_destroy(&km)
	keymap_build(&km)

	theme := example_style.one_dark()
	h: host.Host
	if err := host.init(&h, {theme = &theme, app_name = "workbench", keymap = &km, icon_font = ICON_FONT}); err != nil {
		fmt.eprintln("workbench: cannot start:", err)
		return
	}
	defer host.destroy(&h)

	app: Workbench
	workbench_init(&app)
	defer workbench_destroy(&app)

	if _, err := host.open_window(&h, {title = "Workbench", size = {1280, 800}}, &app, workbench_build); err != nil {
		fmt.eprintln("workbench: cannot open a window:", err)
		return
	}
	if err := host.run(&h); err != nil {
		fmt.eprintln("workbench: stopped:", err)
	}
}

// ---------------------------------------------------------------------------
// The frame. Called by the host whenever this window needs one.
// ---------------------------------------------------------------------------

workbench_build :: proc(cx: ^ui.Context, app: ^Workbench) {
	th := &example_style.palette

	// Bindings without a key context are global. Their actions bubble up the
	// focus path to the innermost scope that asks for them; nothing deeper asks
	// for these, so they arrive here at the root scope.
	if ui.action(cx, Cmd.Toggle_Palette) {palette_toggle(cx, app)}
	focus_filter := ui.action(cx, Cmd.Focus_Filter) || app.focus_filter_requested
	app.focus_filter_requested = false
	if ui.action(cx, Cmd.Close_Tab) {close_doc(app, app.active_doc)}
	if ui.action(cx, Cmd.Next_Tab) {cycle_doc(app, +1)}
	if ui.action(cx, Cmd.Prev_Tab) {cycle_doc(app, -1)}

	// The window root is a column that fills the window.
	title_bar(cx, app)
	if ui.h_flex(cx, {w = ui.grow(), h = ui.grow(), align = .Stretch}) {
		symbol_panel(cx, app, focus_filter)
		if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), bg = th.colors.editor_background}) {
			doc_tabs(cx, app)
			doc_view(cx, app)
		}
	}
	status_bar(cx, app)
	command_palette(cx, app) // a modal overlay; builds nothing while closed
}

title_bar :: proc(cx: ^ui.Context, app: ^Workbench) {
	th := &example_style.palette
	if ui.title_bar(cx, title_bar_style(cx)) {
		ui.icon(cx, ICON_TREE, {text_color = th.colors.icon_accent})
		ui.label(cx, "canopy", {text_color = th.colors.text_muted})
		ui.spacer(cx)
		s: ui.Signal
		if ui.button(cx, "Commands", &s, style = {
			w = ui.px(28), h = ui.px(28), align = .Center, justify = .Center, cursor = .Pointer,
			focused = {bg = th.colors.element_selected},
		}) {
			ui.icon(cx, ICON_COMMAND, {
				text_color = th.colors.icon_muted,
				hover = {text_color = th.colors.icon}, active = {text_color = th.colors.icon_accent},
				focused = {text_color = th.colors.icon_accent},
			})
		}
		if s.clicked {palette_toggle(cx, app)}
		workbench_tooltip(cx, s, fmt.tprintf("Command palette  %s", ui.binding_label(cx, Cmd.Toggle_Palette)))
		ui.spacer(cx)
		window_controls(cx)
	}
}

symbol_panel :: proc(cx: ^ui.Context, app: ^Workbench, focus_filter: bool) {
	th := &example_style.palette
	if ui.v_flex(cx, {w = ui.px(300), h = ui.grow(), bg = th.colors.panel_background, border = th.colors.border, border_w = 1, sides = {.Right}}) {
		if ui.div(cx, {w = ui.grow(), pad = ui.pad_all(6)}) {
			f := example_style.field(cx, &app.filter, placeholder = "Filter symbols", take_focus = focus_filter, style = {w = ui.grow()})
			if f.changed {refilter(app)}
			workbench_tooltip(cx, f.signal, fmt.tprintf("Filter by name  %s", ui.binding_label(cx, Cmd.Focus_Filter)))
		}

		// Only the rows in `app.list.visible` are built. The list owns scrolling,
		// the scrollbar, and Up/Down/Page/Home/End while it has focus; the
		// application owns `app.list` itself.
		if ui.uniform_list(cx, &app.list, len(app.filtered), th.metrics.row_height, list_scrollbar(th), style = {w = ui.grow(), h = ui.grow()}) {
			// Bindings in the "List" context reach this scope while the list has focus.
			if ui.action(cx, ui.Std.Confirm) && len(app.filtered) > 0 {
				open_symbol(app, app.filtered[app.list.selected])
			}
			if ui.action(cx, Cmd.Copy_Symbol_Name) && len(app.filtered) > 0 {
				ui.clipboard_set(cx, app.symbols[app.filtered[app.list.selected]].name)
			}
			show_menu := ui.action(cx, Cmd.Show_Symbol_Menu) && len(app.filtered) > 0
			selected_rect: ui.Rect // where the selected row was laid out, for a menu opened from the keyboard

			focused := ui.interact(cx, {}).focused
			needle := ui.text_field_string(&app.filter)
			for row in app.list.visible.first ..< app.list.visible.end {
				sym := &app.symbols[app.filtered[row]]
				// A loop needs an id. The symbol's own id keeps hover state with
				// the symbol when the filter reorders the rows.
				selected := row == app.list.selected
				if ui.list_item(cx, selected = selected, style = list_row_style(th, selected, focused), id = int(sym.id)) {
					s := ui.interact(cx)
					ui.icon(cx, kind_icon(sym.kind), {text_color = kind_color(th, sym.kind)})
					// The part of the name that the filter matched, in the accent
					// color, as Zed's pickers show it.
					match: [1]ui.Text_Range
					matched: []ui.Text_Range
					if at := strings.index(sym.name, needle); needle != "" && at >= 0 {
						match[0] = {bytes = {text.Byte_Offset(at), text.Byte_Offset(at + len(needle))}, paint = {text_color = th.colors.text_accent}}
						matched = match[:]
					}
					ui.styled_label(cx, sym.name, matched)
					ui.spacer(cx)
					ui.label(cx, sym.file, {text_color = th.colors.text_muted, text_size = th.metrics.text_sm})

					if s.clicked {app.list.selected = row}
					if s.double_clicked {open_symbol(app, sym.id)}
					if s.right_clicked {
						app.list.selected = row
						app.menu_symbol = sym.id
						ui.popup_open(cx, &app.symbol_menu) // at the pointer
					}
					if row == app.list.selected {selected_rect = s.rect}
				}
			}

			// From the keyboard, the menu opens under the selected row.
			if show_menu {
				app.menu_symbol = app.filtered[app.list.selected]
				ui.popup_open(cx, &app.symbol_menu)
				if open, is_open := &app.symbol_menu.(ui.Popup_Open); is_open && selected_rect != {} {
					open.anchor = {selected_rect.min.x + 24, selected_rect.max.y}
				}
			}
		}

		// An overlay can be declared anywhere. It paints above everything built
		// before it, and an outside click or Escape closes it.
		if ui.context_menu(cx, &app.symbol_menu, ui.Float_At_Point{ui.popup_anchor(app.symbol_menu)}, overlay_panel_style(th)) {
			ui.set_accessible_name(cx, "Symbol actions")
			if symbol_menu_item(cx, "Open") {open_symbol(app, app.menu_symbol)}
			if symbol_menu_item(cx, "Reveal in Graph") {reveal_in_graph(app, app.menu_symbol)}
			ui.divider(cx, {w = ui.grow(), h = ui.px(1), border = example_style.palette.colors.border_variant, border_w = 1, sides = {.Top}})
			if symbol_menu_item(cx, "Copy Name", shortcut = ui.binding_label(cx, Cmd.Copy_Symbol_Name)) {
				ui.clipboard_set(cx, app.symbols[app.menu_symbol].name)
			}
		}
	}
}

doc_tabs :: proc(cx: ^ui.Context, app: ^Workbench) {
	th := &example_style.palette
	if ui.tab_bar(cx, tab_bar_style(th)) {
		for doc, i in app.docs {
			tab := document_tab(cx, doc, i == app.active_doc)
			if tab.clicked {app.active_doc = i}
			if tab.closed {
				close_doc(app, i)
				break // the slice changed under the loop
			}
			// A tab that was dropped on this one goes before it or after it.
			if dropped, ok := tab.dropped.?; ok {
				move_doc(app, dropped, i + 1 if tab.after else i)
				break // the order changed under the loop
			}
		}
	}
	// While a tab is dragged, its title follows the pointer above everything
	// else. The drag carries the document's id, and the title comes from the
	// application's own state.
	if dragged, ok := ui.dragging(cx, Drag); ok {
		if at := doc_index(app, u32(dragged.key)); at >= 0 {
			if ui.drag_preview(cx, tab_preview_style(th)) {
				ui.label(cx, app.docs[at].title)
			}
		}
	}
}

doc_view :: proc(cx: ^ui.Context, app: ^Workbench) {
	th := &example_style.palette
	if len(app.docs) == 0 {
		if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(16), gap = 8}) {
			ui.label(cx, "Open a symbol from the list", {text_color = th.colors.text_muted})
		}
		return
	}
	// A document taller than the view scrolls, by the wheel or by its thumb.
	// The position is the document's own, so each tab comes back to where it
	// was left. The view builds all of its content, which suits a page like
	// this one. The symbol list builds only the rows in view.
	//
	// The page holds no control, so the view is a tab stop itself: Tab reaches
	// it after the tabs, and the arrow keys, the page keys, Home, and End
	// scroll it. A tab stop has a name, and a look that shows where focus is.
	doc := &app.docs[app.active_doc]
	view := ui.Style {
		w = ui.grow(), h = ui.grow(), dir = .Column,
		border = ui.Color{}, border_w = 1, focused = {border = th.colors.border_focused},
	}
	if ui.scroll_view(cx, &doc.scroll, {.Y}, view, bars = {y = list_scrollbar(th)}, id = int(doc.id)) {
		ui.set_accessible_name(cx, doc.title)
		// The padding belongs to the page and not to the view, so the thumb
		// runs along the view's own edge.
		if ui.v_flex(cx, {w = ui.grow(), pad = ui.pad_all(16), gap = 8}) {
			sym := app.symbols[doc.symbol]
			ui.label(cx, sym.name, {font = .Mono, text_size = th.metrics.text_lg})
			ui.label(cx, fmt.tprintf("%v in %s", sym.kind, sym.file), {text_color = th.colors.text_muted})
			// Wrapping text: width comes from layout, height from the wrapped lines.
			ui.label(cx, ABOUT_TEXT, {w = ui.grow(), wrap = true})
		}
	}
}

status_bar :: proc(cx: ^ui.Context, app: ^Workbench) {
	th := &example_style.palette
	if ui.h_flex(cx, {
		w = ui.grow(), h = ui.px(th.metrics.status_bar_height), pad = ui.pad_xy(8, 0), gap = 12,
		bg = th.colors.status_bar_background, border = th.colors.border, border_w = 1, sides = {.Top},
	}) {
		// A hand-made interactive chip. Hover and pressed looks are data on the
		// style; the framework picks and fades them, so there is no handler.
		if ui.h_flex(cx, {
			pad = ui.pad_xy(6, 2), gap = 4, radius = th.metrics.radius_sm,
			hover = {bg = th.colors.ghost_element_hover}, active = {bg = th.colors.ghost_element_active},
		}) {
			s := ui.interact(cx)
			ui.icon(cx, ICON_GIT_BRANCH, {text_color = th.colors.icon_muted})
			ui.label(cx, "main", {text_size = th.metrics.text_sm})
			if s.clicked {palette_toggle(cx, app)}
		}
		ui.label(cx, app.status, {text_size = th.metrics.text_sm, text_color = th.colors.text_muted})
		// The rest of the bar, with the count at its end.
		ui.label(cx, fmt.tprintf("%d of %d symbols", len(app.filtered), len(app.symbols)), {
			w = ui.grow(), text_size = th.metrics.text_sm, text_color = th.colors.text_muted, text_align = .End,
		})
	}
}

command_palette :: proc(cx: ^ui.Context, app: ^Workbench) {
	p := &app.palette
	th := &example_style.palette
	dialog := overlay_panel_style(th)
	dialog.w, dialog.gap, dialog.shadows = ui.px(560), 4, th.metrics.modal_shadows[:]
	// A modal blocks input to everything under it, traps Tab inside itself,
	// focuses its first focusable child when it opens, closes on Escape or an
	// outside click, and gives focus back to its opener when it closes.
	if ui.modal(cx, &p.popup, ui.Float_Window_Top_Center{}, {bg = th.colors.modal_scrim}, dialog) {
		ui.set_accessible_name(cx, "Command palette")
		ui.key_context(cx, ui.CTX_PICKER) // Up, Down, Enter, Escape bindings for pickers

		q := example_style.field(cx, &p.query, placeholder = "Execute a command…", style = {w = ui.grow()})
		if q.changed {palette_filter(p)}

		// Focus stays in the query field; the arrows still move the selection
		// because this scope asks for the picker actions.
		if ui.action(cx, ui.Std.Select_Next) {ui.list_move(&p.list, +1, len(p.matches))}
		if ui.action(cx, ui.Std.Select_Prev) {ui.list_move(&p.list, -1, len(p.matches))}

		chosen := -1
		if q.submitted && len(p.matches) > 0 {chosen = p.list.selected}

		ui.divider(cx, {w = ui.grow(), h = ui.px(1), border = example_style.palette.colors.border_variant, border_w = 1, sides = {.Top}})
		if ui.uniform_list(cx, &p.list, len(p.matches), th.metrics.row_height, list_scrollbar(th), style = {w = ui.grow(), h = ui.fit(max = 360)}) {
			focused := ui.interact(cx, {}).focused
			for i in p.list.visible.first ..< p.list.visible.end {
				cmd := p.matches[i]
				selected := i == p.list.selected
				if ui.list_item(cx, selected = selected, style = list_row_style(th, selected, focused), id = int(cmd)) {
					s := ui.interact(cx)
					ui.label(cx, CMD_TITLES[cmd])
					ui.spacer(cx)
					example_style.keycaps(cx, cmd) // the bound chord, drawn as key caps
					if s.clicked {chosen = i}
				}
			}
		}

		if chosen >= 0 {
			ui.popup_close(cx, &p.popup) // focus returns to whatever had it before
			run_command(cx, app, p.matches[chosen])
		}
	}
}

// ---------------------------------------------------------------------------
// Application logic: plain procedures over the application's own state.
// ---------------------------------------------------------------------------

palette_toggle :: proc(cx: ^ui.Context, app: ^Workbench) {
	p := &app.palette
	if ui.popup_is_open(p.popup) {
		ui.popup_close(cx, &p.popup)
		return
	}
	ui.text_field_clear(&p.query)
	palette_filter(p)
	ui.popup_open(cx, &p.popup)
}

palette_filter :: proc(p: ^Palette) {
	needle := strings.to_lower(ui.text_field_string(&p.query), context.temp_allocator)
	clear(&p.matches)
	for title, cmd in CMD_TITLES {
		if cmd == .Toggle_Palette {continue}
		if strings.contains(strings.to_lower(title, context.temp_allocator), needle) {
			append(&p.matches, cmd)
		}
	}
	ui.list_reset(&p.list)
}

run_command :: proc(cx: ^ui.Context, app: ^Workbench, cmd: Cmd) {
	switch cmd {
	case .Toggle_Palette:   palette_toggle(cx, app)
	case .Focus_Filter:
		// The palette closes in this frame and the framework would hand focus back
		// to its opener. An explicit take_focus outranks that restore. The frame
		// that consumed this input rebuilds once before it is shown, so the flag
		// is read in that same presented frame.
		app.focus_filter_requested = true
	case .Close_Tab:        close_doc(app, app.active_doc)
	case .Next_Tab:         cycle_doc(app, +1)
	case .Prev_Tab:         cycle_doc(app, -1)
	case .Copy_Symbol_Name:
		if len(app.filtered) > 0 {
			ui.clipboard_set(cx, app.symbols[app.filtered[app.list.selected]].name)
		}
	case .Reveal_In_Graph:
		if len(app.filtered) > 0 {reveal_in_graph(app, app.filtered[app.list.selected])}
	case .Show_Symbol_Menu:
		if len(app.filtered) > 0 {
			app.menu_symbol = app.filtered[app.list.selected]
			ui.popup_open(cx, &app.symbol_menu) // at the pointer
		}
	}
}

refilter :: proc(app: ^Workbench) {
	needle := ui.text_field_string(&app.filter)
	clear(&app.filtered)
	for s, i in app.symbols {
		if needle == "" || strings.contains(s.name, needle) {
			append(&app.filtered, u32(i))
		}
	}
	ui.list_reset(&app.list) // select the first row, scroll to the top
}

open_symbol :: proc(app: ^Workbench, symbol: u32) {
	for doc, i in app.docs {
		if doc.symbol == symbol {
			app.active_doc = i
			return
		}
	}
	append(&app.docs, Doc{id = app.next_doc_id, symbol = symbol, title = app.symbols[symbol].name})
	app.next_doc_id += 1
	app.active_doc = len(app.docs) - 1
}

close_doc :: proc(app: ^Workbench, index: int) {
	if index < 0 || index >= len(app.docs) {return}
	ordered_remove(&app.docs, index)
	app.active_doc = clamp(app.active_doc, 0, max(len(app.docs) - 1, 0))
}

cycle_doc :: proc(app: ^Workbench, dir: int) {
	if len(app.docs) == 0 {return}
	app.active_doc = (app.active_doc + dir + len(app.docs)) % len(app.docs)
}

// The position of the document `id` among the tabs, or -1 when it is not open.
doc_index :: proc(app: ^Workbench, id: u32) -> int {
	for doc, i in app.docs {
		if doc.id == id {return i}
	}
	return -1
}

// Moves the document `id` to position `to`, counted in the order before the
// move, and keeps the active document active. The tabs are built from
// app.docs, so this is all a drop has to do.
move_doc :: proc(app: ^Workbench, id: u32, to: int) {
	from := doc_index(app, id)
	if from < 0 {return}
	active := app.docs[app.active_doc].id
	doc := app.docs[from]
	ordered_remove(&app.docs, from)
	inject_at(&app.docs, clamp(to - 1 if to > from else to, 0, len(app.docs)), doc)
	app.active_doc = doc_index(app, active)
}

reveal_in_graph :: proc(app: ^Workbench, symbol: u32) {
	app.status = app.symbols[symbol].name // the graph window lives in graph_view.odin
}

kind_icon :: proc(kind: Symbol_Kind) -> ui.Icon {
	switch kind {
	case .Function: return ICON_FUNCTION
	case .Method:   return ICON_METHOD
	case .Type:     return ICON_TYPE
	case .Field:    return ICON_FIELD
	}
	return ui.ICON_NONE
}

kind_color :: proc(th: ^example_style.Palette, kind: Symbol_Kind) -> ui.Color {
	switch kind {
	case .Function: return th.colors.info
	case .Method:   return th.colors.text_accent
	case .Type:     return th.colors.warning
	case .Field:    return th.colors.success
	}
	return th.colors.icon
}

// ---------------------------------------------------------------------------
// Setup and teardown, also used by the headless test.
// ---------------------------------------------------------------------------

FAKE_NAMES := [?]string{"parse_file", "Graph", "layout_nodes", "Symbol_Table", "emit_edges", "walk_tree", "Repository", "load_blob"}
FAKE_FILES := [?]string{"src/parse.odin", "src/graph.odin", "src/layout.odin", "src/repo.odin"}
ABOUT_TEXT :: "Symbols are parsed with tree-sitter on background threads. This paragraph wraps to the width of the view, which layout decides before it measures the height."

workbench_init :: proc(app: ^Workbench, symbol_count := 100_000) {
	_ = virtual.arena_init_growing(&app.arena)
	names := virtual.arena_allocator(&app.arena)
	app.symbols = make([dynamic]Symbol, 0, symbol_count)
	for i in 0 ..< symbol_count {
		append(&app.symbols, Symbol{
			id   = u32(i),
			name = fmt.aprintf("%s_%d", FAKE_NAMES[i % len(FAKE_NAMES)], i, allocator = names),
			file = FAKE_FILES[i % len(FAKE_FILES)],
			kind = Symbol_Kind(i % 4),
		})
	}
	app.status = "Indexed"
	refilter(app)
}

workbench_destroy :: proc(app: ^Workbench) {
	delete(app.symbols)
	delete(app.filtered)
	delete(app.docs)
	delete(app.palette.matches)
	virtual.arena_destroy(&app.arena)
}
