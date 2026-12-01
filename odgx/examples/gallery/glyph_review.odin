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
	if count > 0 {reviewed_pairs(cx, state)}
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

// The pairs marked as reviewed, one chip each, in a row that wraps. The row is
// as wide as the panel, so a line holds six chips and the seventh starts the
// next one. The list above it grows, and gives up the room each new line
// takes. Built only while a pair is reviewed.
@(private)
reviewed_pairs :: proc(cx: ^ui.Context, state: ^State) {
	if ui.div(cx, {w = ui.grow(), dir = .Row_Wrap, gap = 4, line_gap = 4}) {
		ui.set_accessible_name(cx, "Reviewed pairs")
		for reviewed, row in state.reviewed {
			if !reviewed {continue}
			if ui.h_flex(cx, {h = ui.px(20), pad = ui.pad_xy(6, 0), bg = PAPER, border_w = 1, border = RULE}, id = row) {
				ui.label(cx, glyph_pair(row), {font = .Mono, text_size = 12, text_color = FERN})
			}
		}
	}
}
