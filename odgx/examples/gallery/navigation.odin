package gallery

import "core:fmt"
import "odgx:ui"

// The example reuses the Lucide face and license shipped with the workbench.
ICON_FONT :: #load("../workbench/icons.ttf")

@(private)
Page :: enum {Type, Ink, Glyphs, Summary}

@(private, rodata)
PAGE_NAMES := [Page]string{.Type = "Typesetting", .Ink = "Paper & ink", .Glyphs = "Display pair", .Summary = "Proof summary"}

@(private)
title_bar :: proc(cx: ^ui.Context) {
	leading: f32 = 80 if cx.desc.os == .Mac else 24
	if ui.title_bar(cx, {
		w = ui.grow(), h = ui.px(54), pad = {0, 0, 0, leading}, align = .Center, bg = INK,
	}) {
		if ui.h_flex(cx, {align = .Center, gap = 12}) {
			ui.icon(cx, ui.Icon(0xE2F3), {text_size = 21, text_color = LIME}) // Lucide tree-deciduous
			ui.label(cx, "Type room", {font = .Ui_Semibold, text_size = 24, text_color = PAPER})
		}
		ui.spacer(cx)
		ui.label(cx, "ODGX component gallery", {font = .Mono, text_size = 12, text_color = PAPER, pad = ui.pad_xy(16, 0)})
		names := [ui.Caption_Control]string{.Minimize = "Minimize", .Maximize = "Maximize", .Close = "Close"}
		for control in ui.Caption_Control {
			signal: ui.Signal
			if ui.caption_region(cx, control, names[control], &signal, {
				w = ui.px(38), h = ui.grow(), align = .Center, justify = .Center,
				hover = {bg = RUST if control == .Close else FERN},
			}) {
				if ui.canvas(cx, {w = ui.px(16), h = ui.px(16)}) {
					switch control {
					case .Minimize: ui.draw_line(cx, {3, 9}, {13, 9}, 1, PAPER)
					case .Maximize:
						if cx.input.maximized {
							ui.draw_rect(cx, {{5, 2}, {13, 10}}, {}, border = PAPER, border_w = 1)
							ui.draw_rect(cx, {{2, 5}, {10, 13}}, INK, border = PAPER, border_w = 1)
						} else {
							ui.draw_rect(cx, {{3, 3}, {13, 13}}, {}, border = PAPER, border_w = 1)
						}
					case .Close:
						ui.draw_line(cx, {3, 3}, {13, 13}, 1, PAPER)
						ui.draw_line(cx, {13, 3}, {3, 13}, 1, PAPER)
					}
				}
			}
		}
	}
}

@(private)
page_tabs :: proc(cx: ^ui.Context, state: ^State) {
	if ui.tab_bar(cx, {w = ui.grow(), h = ui.px(42), bg = PAPER, pad = ui.pad_xy(24, 0), gap = 4}, id = "inspectors") {
		names := [Page]string{.Type = "Type", .Ink = "Ink", .Glyphs = "Glyphs", .Summary = "Summary"}
		for page in Page {
			if page == .Summary && !state.summary_open {continue}
			active := page == state.page
			tab: ui.Signal
			if ui.tab(cx, names[page], active, &tab, {
				h = ui.grow(), pad = ui.pad_xy(13, 0), align = .Center, cursor = .Pointer,
				border = FERN if active else PAPER, border_w = 3, sides = {.Bottom},
				hover = {bg = SURFACE}, focused = {border = RUST},
			}, id = int(page)) {
				if tab.clicked {state.page = page}
				ui.label(cx, names[page], {font = .Ui_Semibold, text_size = 15, text_color = INK if active else MUTED})
				if page == .Glyphs {reviewed_badge(cx, state)}
				if page == .Summary {
					close: ui.Signal
					if ui.tab_close(cx, "Close summary", &close, {w = ui.px(26), h = ui.px(24), align = .Center, justify = .Center, hover = {bg = RULE}}) {
						ui.label(cx, "×", {text_size = 17})
					}
					if close.clicked {
						state.summary_open = false
						if active {state.page = .Type}
					}
				}
			}
		}
	}
}

// The number of display pairs marked as reviewed, in the top right corner of
// the Glyphs tab. It is pinned there and takes no room in the tab, so the tabs
// keep their widths while the count changes.
@(private)
reviewed_badge :: proc(cx: ^ui.Context, state: ^State) {
	count := 0
	for reviewed in state.reviewed {
		if reviewed {count += 1}
	}
	if count == 0 {return}
	if ui.h_flex(cx, {
		w = ui.fit(min = 14), h = ui.px(14), pad = ui.pad_xy(3, 0), justify = .Center,
		bg = FERN, float = ui.Float_Pin{top = 3, right = 0},
	}) {
		ui.label(cx, fmt.tprintf("%d", count), {font = .Mono, text_size = 10, text_color = PAPER})
	}
}
