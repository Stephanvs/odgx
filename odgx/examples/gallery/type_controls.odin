package gallery

import "core:fmt"
import "odgx:ui"

@(private)
type_controls :: proc(cx: ^ui.Context, state: ^State) {
	ui.divider(cx, {w = ui.grow(), h = ui.px(1), bg = RULE})
	ui.label(cx, "Typeface", {font = .Ui_Semibold, text_size = 15})
	if ui.radio_group(cx, "Typeface", &state.typeface, {w = ui.grow(), gap = 6}, id = "typeface") {
		for name, i in ([?]string{"Sans", "Mono"}) {
			selected := state.typeface == i
			signal: ui.Signal
			if ui.radio_option(cx, name, i, &signal, {
				w = ui.grow(), h = ui.px(32), align = .Center, justify = .Center,
				bg = INK if selected else PAPER, border_w = 2, border = INK if selected else RULE,
				focused = {border = RUST}, cursor = .Pointer,
			}) {
				ui.label(cx, name, {text_size = 14, text_color = PAPER if selected else INK})
			}
		}
	}
	if ui.h_flex(cx, {w = ui.grow(), align = .Center}) {
		ui.label(cx, "Title size", {font = .Ui_Semibold, text_size = 15})
		ui.spacer(cx)
		ui.label(cx, fmt.tprintf("%d px", int(state.title_size)), {font = .Mono, text_size = 13, text_color = MUTED})
	}
	bounds := ui.Slider_Range{24, 60, 2}
	slider: ui.Signal
	if ui.slider(cx, "Title size", &state.title_size, bounds, &slider, {
		w = ui.grow(), h = ui.px(22), align = .Center, pad = ui.pad_xy(3, 0),
		border_w = 1, border = SURFACE, focused = {border = RUST}, cursor = .Pointer,
	}, id = "title-size") {
		remaining := (bounds.max - state.title_size) / (bounds.max - bounds.min)
		// A fixed thumb between two proportional tracks reaches both endpoints.
		if remaining < 1 {ui.divider(cx, {w = ui.grow(1 - remaining), h = ui.px(3), bg = FERN})}
		ui.divider(cx, {w = ui.px(12), h = ui.px(12), bg = FERN, radius = 6})
		if remaining > 0 {ui.divider(cx, {w = ui.grow(remaining), h = ui.px(3), bg = RULE})}
	}
	check_row(cx, "Character set", &state.show_alphabet, id = "character-set")
}

@(private)
check_row :: proc(cx: ^ui.Context, name: string, value: ^bool, id: ui.Id_Source) {
	check: ui.Signal
	if ui.checkbox(cx, name, value, &check, {
		w = ui.grow(), h = ui.px(30), gap = 8, pad = ui.pad_xy(3, 0), align = .Center,
		border_w = 1, border = SURFACE, focused = {border = RUST}, cursor = .Pointer,
	}, id = id) {
		if ui.div(cx, {
			w = ui.px(16), h = ui.px(16), border_w = 1, border = FERN,
			bg = FERN if value^ else PAPER, align = .Center, justify = .Center,
		}) {
			if value^ {ui.label(cx, "✓", {text_size = 13, text_color = PAPER})}
		}
		ui.label(cx, name, {text_size = 15})
	}
}
