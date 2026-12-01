package gallery

import "core:fmt"
import "odgx:ui"

@(private, rodata)
INKS := [?]struct{name: string, color: ui.Color}{
	{"Fern", FERN}, {"Burnt sienna", RUST}, {"Midnight blue", {43, 66, 120, 255}},
}

@(private)
ink_controls :: proc(cx: ^ui.Context, state: ^State) {
	ui.label(cx, "Printing ink", {font = .Ui_Semibold, text_size = 15})
	if ui.listbox(cx, "Printing ink", &state.ink, {dir = .Column, w = ui.grow(), gap = 4}, id = "inks") {
		for ink, i in INKS {
			selected := state.ink == i
			option: ui.Signal
			if ui.option(cx, ink.name, i, &option, {
				w = ui.grow(), h = ui.px(34), align = .Center, gap = 10, pad = ui.pad_xy(10, 0),
				bg = PAPER if selected else SURFACE, border = INK if selected else RULE, border_w = 1,
				focused = {border = RUST}, cursor = .Pointer,
			}) {
				ui.divider(cx, {w = ui.px(16), h = ui.px(16), bg = ink.color, radius = 8})
				ui.label(cx, ink.name, {text_size = 15})
			}
		}
	}
	reverse: ui.Signal
	if ui.toggle(cx, "Reverse print", &state.reverse, &reverse, {
		w = ui.grow(), h = ui.px(36), align = .Center, pad = ui.pad_xy(3, 0), gap = 10,
		border_w = 1, border = SURFACE, focused = {border = RUST}, cursor = .Pointer,
	}, id = "reverse-print") {
		if ui.h_flex(cx, {
			w = ui.px(32), h = ui.px(18), align = .Center, pad = ui.pad_xy(3, 0),
			justify = .End if state.reverse else .Start, bg = FERN if state.reverse else MUTED, radius = 9,
		}) {
			ui.divider(cx, {w = ui.px(12), h = ui.px(12), bg = PAPER, radius = 6})
		}
		ui.label(cx, "Reverse print", {text_size = 15})
	}
}

@(private)
glyph_pair :: proc(row: int) -> string {
	if row == 0 {return "Ag"}
	return fmt.tprintf("%c%c", rune('A' + row - 1), rune('a' + row - 1))
}

@(private)
glyph_list :: proc(cx: ^ui.Context, state: ^State) {
	list := &state.glyphs
	if ui.uniform_list(cx, list, len(state.reviewed), 34, {
		thickness = 5, min_length = 20, inset = 2, style = {bg = MUTED, radius = 2, hover = {bg = INK}},
	}, {w = ui.grow(), h = ui.grow(), bg = PAPER, border_w = 1, border = RULE, focused = {border = RUST}}, id = "glyphs") {
		for i in list.visible.first ..< list.visible.end {
			if ui.list_item(cx, selected = i == list.selected, style = {
				w = ui.grow(), align = .Center, pad = ui.pad_xy(12, 0), cursor = .Pointer,
				bg = LIME if i == list.selected else PAPER, hover = {bg = SURFACE},
			}, id = i) {
				row := ui.interact(cx, {.Click, .Hover})
				if row.clicked {list.selected = i}
				ui.label(cx, glyph_pair(i), {font = .Ui_Semibold, text_size = 17})
				if state.reviewed[i] {
					ui.spacer(cx)
					ui.label(cx, "✓", {text_color = FERN, text_size = 15})
				}
			}
		}
	}
}
