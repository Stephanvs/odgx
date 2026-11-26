package gallery

import "core:fmt"
import "odgx:ui"

@(private, rodata)
STOCK := [?]struct{name: string, color: ui.Color}{
	{"Ivory", PAPER}, {"Bright white", {255, 255, 255, 255}}, {"Buff", {239, 213, 171, 255}},
}

@(private)
stock_select :: proc(cx: ^ui.Context, state: ^State) {
	ui.label(cx, "Paper stock", {font = .Ui_Semibold, text_size = 15})
	trigger: ui.Signal
	if ui.select(cx, "Paper stock", &state.stock, &trigger, {
		w = ui.grow(), h = ui.px(34), align = .Center, pad = ui.pad_xy(10, 0),
		bg = PAPER, border_w = 1, border = RULE, focused = {border = RUST}, cursor = .Pointer,
	}, id = "paper-stock") {
		ui.label(cx, STOCK[state.stock.value].name, {text_size = 15})
		ui.spacer(cx)
		ui.label(cx, "▾", {text_size = 14, text_color = MUTED})
		if ui.select_listbox(cx, &state.stock, {
			dir = .Column, w = ui.px(198), bg = PAPER, border_w = 1, border = INK, pad = ui.pad_all(3),
		}) {
			for stock, i in STOCK {
				highlighted := false
				if open, ok := state.stock.open.?; ok {highlighted = open.highlighted == i}
				option: ui.Signal
				if ui.option(cx, stock.name, i, &option, {
					w = ui.grow(), h = ui.px(32), align = .Center, gap = 8, pad = ui.pad_xy(8, 0),
					bg = LIME if highlighted else PAPER, cursor = .Pointer,
				}) {
					ui.divider(cx, {w = ui.px(16), h = ui.px(16), bg = stock.color, border_w = 1, border = RULE})
					ui.label(cx, stock.name, {text_size = 15})
				}
			}
		}
	}
}

@(private)
proof_actions :: proc(cx: ^ui.Context, state: ^State) {
	trigger: ui.Signal
	if ui.button(cx, "Proof actions", &trigger, {
		h = ui.px(32), align = .Center, pad = ui.pad_xy(12, 0), bg = PAPER, border = RULE, border_w = 1,
		focused = {border = RUST}, hover = {bg = SURFACE}, cursor = .Pointer,
	}, id = "proof-actions") {
		ui.label(cx, "Proof actions", {font = .Ui_Semibold, text_size = 14})
	}
	if trigger.clicked {ui.popup_open(cx, &state.menu)}
	placement := ui.Float_Below{trigger.id}
	if ui.tooltip(cx, trigger.id, placement, 450, {bg = INK, pad = ui.pad_xy(10, 5)}) {
		ui.label(cx, "Review or reset this specimen", {text_color = PAPER, text_size = 13})
	}
	if ui.context_menu(cx, &state.menu, placement, {
		dir = .Column, w = ui.px(176), bg = PAPER, border_w = 1, border = INK, pad = ui.pad_all(4),
	}) {
		ui.set_accessible_name(cx, "Proof actions")
		if menu_action(cx, "Proof summary") {
			state.summary_open, state.page = true, .Summary
		}
		menu := state.menu
		if menu_action(cx, "Reset specimen…") {
			// The menu closes before the dialog opens. Keep its return-focus target.
			state.reset_dialog = menu
			ui.popup_open(cx, &state.reset_dialog)
		}
	}
}

@(private)
menu_action :: proc(cx: ^ui.Context, name: string) -> bool {
	item: ui.Menu_Item_Signal
	if ui.menu_item(cx, name, &item, {w = ui.grow(), cursor = .Pointer}, id = name) {
		if ui.h_flex(cx, {
			w = ui.grow(), h = ui.px(32), align = .Center, pad = ui.pad_xy(8, 0),
			bg = LIME if item.highlighted else PAPER,
		}) {
			ui.label(cx, name, {text_size = 14})
		}
	}
	return item.clicked
}

@(private)
reset_dialog :: proc(cx: ^ui.Context, state: ^State) {
	if ui.modal(cx, &state.reset_dialog, ui.Float_Window_Top_Center{}, {bg = {27, 55, 44, 126}}, {
		dir = .Column, w = ui.px(346), pad = ui.pad_all(24), gap = 14, bg = PAPER, border = INK, border_w = 1,
	}) {
		ui.set_accessible_name(cx, "Reset specimen?")
		ui.label(cx, "Reset specimen?", {font = .Ui_Semibold, text_size = 24})
		ui.label(cx, "Restore the original title, typeface, inks, and glyph settings.", {w = ui.grow(), wrap = true, text_size = 15})
		if ui.h_flex(cx, {w = ui.grow(), justify = .End, gap = 8}) {
			for name, i in ([?]string{"Cancel", "Reset"}) {
				button: ui.Signal
				if ui.button(cx, name, &button, {
					h = ui.px(32), align = .Center, pad = ui.pad_xy(12, 0), bg = INK if i == 1 else PAPER,
					border = INK, border_w = 2, focused = {border = RUST}, cursor = .Pointer,
				}, id = name) {
					ui.label(cx, name, {text_size = 14, text_color = PAPER if i == 1 else INK})
				}
				if button.clicked {
					ui.popup_close(cx, &state.reset_dialog)
					if i == 1 {init(state)}
				}
			}
		}
	}
}

@(private)
proof_summary :: proc(cx: ^ui.Context, state: ^State) {
	names := [?]string{"Typeface", "Title size", "Paper", "Printing ink", "Print mode"}
	values := [?]string{
		"IBM Plex Sans" if state.typeface == 0 else "Lilex", fmt.tprintf("%d px", int(state.title_size)),
		STOCK[state.stock.value].name, INKS[state.ink].name, "Reversed" if state.reverse else "Positive",
	}
	for name, i in names {
		if ui.v_flex(cx, {w = ui.grow(), gap = 2}, id = name) {
			ui.label(cx, name, {font = .Mono, text_size = 12, text_color = MUTED})
			ui.label(cx, values[i], {font = .Ui_Semibold, text_size = 17})
		}
	}
}
