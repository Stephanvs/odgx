package gallery

import "core:fmt"
import "odgx:ui"

@(private)
glyph_review :: proc(cx: ^ui.Context, state: ^State) {
	row := state.glyphs.selected
	check_row(cx, "Reviewed", &state.reviewed[row], id = row)
	count := 0
	for reviewed in state.reviewed {
		if reviewed {count += 1}
	}
	total := len(state.reviewed)
	ui.label(cx, fmt.tprintf("%d of %d reviewed", count, total), {text_size = 13, font = .Mono, text_color = MUTED})
	if ui.progress(cx, "Glyphs reviewed", f32(count), {
		w = ui.grow(), h = ui.px(6), bg = RULE,
	}, max_value = f32(total), id = "review-progress") {
		if count > 0 {ui.divider(cx, {w = ui.pct(f32(count) / f32(total)), h = ui.grow(), bg = FERN})}
	}
	trigger: ui.Signal
	if ui.disclosure(cx, "Pair details", &state.details_open, &trigger, {
		w = ui.grow(), h = ui.px(32), align = .Center, gap = 8, pad = ui.pad_xy(4, 0),
		border_w = 1, border = SURFACE, focused = {border = RUST}, cursor = .Pointer,
	}, id = "pair-details") {
		if trigger.clicked {state.glyphs.reveal = true}
		ui.label(cx, "−" if state.details_open else "+", {text_size = 17, font = .Mono, text_color = FERN})
		ui.label(cx, "Pair details", {font = .Ui_Semibold, text_size = 15})
	}
	if state.details_open {
		pair := glyph_pair(row) // The display pairs are two ASCII codepoints.
		ui.label(cx, fmt.tprintf("U+%04X  U+%04X", pair[0], pair[1]), {font = .Mono, text_size = 13})
	}
}
