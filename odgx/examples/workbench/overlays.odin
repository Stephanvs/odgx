package workbench

import example_style "odgx:examples"
import "odgx:ui"

@(private)
overlay_panel_style :: proc(th: ^example_style.Palette) -> ui.Style {
	return {
		dir = .Column, pad = ui.pad_all(4), bg = th.colors.elevated_surface_background,
		border = th.colors.border, border_w = 1, radius = th.metrics.radius_lg, shadows = th.metrics.raised_shadows[:],
	}
}

@(private)
symbol_menu_item :: proc(cx: ^ui.Context, name: string, shortcut := "", loc := #caller_location) -> bool {
	th := &example_style.palette
	item: ui.Menu_Item_Signal
	if ui.menu_item(cx, name, &item, {w = ui.grow(), cursor = .Pointer}, loc = loc) {
		if ui.h_flex(cx, {
			w = ui.grow(), h = ui.px(th.metrics.row_height), pad = ui.pad_xy(8, 0), gap = 16,
			bg = th.colors.ghost_element_selected if item.highlighted else {}, radius = th.metrics.radius_sm,
			hover = {bg = th.colors.ghost_element_hover}, cursor = .Pointer,
		}) {
			ui.label(cx, name, {text_color = th.colors.text})
			if shortcut != "" {
				ui.spacer(cx)
				ui.label(cx, shortcut, {text_color = th.colors.text_muted, text_size = th.metrics.text_sm})
			}
		}
	}
	return item.clicked
}

@(private)
workbench_tooltip :: proc(cx: ^ui.Context, target: ui.Signal, caption: string) {
	th := &example_style.palette
	placement := ui.Float_At_Point{target.pointer + {0, 20}}
	if ui.tooltip(cx, target.id, placement, th.metrics.tooltip_delay_ms, {
		pad = ui.pad_xy(8, 4), bg = th.colors.elevated_surface_background,
		border = th.colors.border, border_w = 1, radius = th.metrics.radius_md, shadows = th.metrics.raised_shadows[:],
	}) {
		ui.label(cx, caption, {text_size = th.metrics.text_sm})
	}
}
