package workbench

import example_style "odgx:examples"
import "odgx:ui"

@(private)
list_scrollbar :: proc(th: ^example_style.Palette) -> ui.List_Scrollbar {
	return {
		width = th.metrics.scrollbar_width, min_height = th.metrics.scrollbar_min_thumb, inset = 2,
		style = {
			radius = th.metrics.scrollbar_width / 2, bg = th.colors.scrollbar_thumb_background,
			hover = {bg = th.colors.scrollbar_thumb_hover}, active = {bg = th.colors.scrollbar_thumb_hover},
		},
	}
}

@(private)
list_row_style :: proc(th: ^example_style.Palette, selected, focused: bool) -> ui.Style {
	border := th.colors.border_focused
	if !selected || !focused {border.a = 0}
	st := ui.Style {
		w = ui.grow(), pad = ui.pad_xy(8, 0), gap = 6, align = .Center,
		radius = th.metrics.radius_sm, border = border, border_w = 1,
		active = {bg = th.colors.ghost_element_active},
	}
	if selected {
		st.bg = th.colors.ghost_element_selected
	} else {
		st.hover = {bg = th.colors.ghost_element_hover}
	}
	return st
}
