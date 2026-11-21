package example_style

import "odgx:ui"

// The editor examples use Zed's One Dark colors and dimensions.
Colors :: struct {
	// Surfaces.
	background:                    ui.Color, // the window behind everything
	elevated_surface_background:   ui.Color, // menus, popovers, the palette
	panel_background:              ui.Color,
	editor_background:             ui.Color,
	title_bar_background:          ui.Color,
	title_bar_inactive_background: ui.Color,
	status_bar_background:         ui.Color,
	tab_bar_background:            ui.Color,
	tab_active_background:         ui.Color,
	tab_inactive_background:       ui.Color,
	// Borders.
	border:                        ui.Color,
	border_variant:                ui.Color,
	border_focused:                ui.Color,
	// Buttons.
	element_background:            ui.Color,
	element_hover:                 ui.Color,
	element_active:                ui.Color,
	element_selected:              ui.Color,
	// Ghost elements (transparent until hovered): list rows, subtle buttons.
	ghost_element_hover:           ui.Color,
	ghost_element_active:          ui.Color,
	ghost_element_selected:        ui.Color,
	// Text and icons.
	text:                          ui.Color,
	text_muted:                    ui.Color,
	text_placeholder:              ui.Color,
	text_accent:                   ui.Color,
	icon:                          ui.Color,
	icon_muted:                    ui.Color,
	icon_accent:                   ui.Color,
	// Scrollbars, selections, overlays.
	scrollbar_thumb_background:    ui.Color,
	scrollbar_thumb_hover:         ui.Color,
	text_selection_background:     ui.Color,
	modal_scrim:                   ui.Color, // not a Zed token: Zed's modals have no scrim; transparent by default
	window_close_hover:            ui.Color, // the Windows close button
	// Status.
	warning:                       ui.Color,
	success:                       ui.Color,
	info:                          ui.Color,

}

Metrics :: struct {
	text_base:              f32, // 14: UI body
	text_sm:                f32, // 12
	text_lg:                f32, // 16
	radius_sm:              f32, // 4: controls
	radius_md:              f32, // 6
	radius_lg:              f32, // 8: elevated surfaces
	row_height:             f32, // 24: list and tree rows
	title_bar_height:       f32, // 34
	tab_bar_height:         f32, // 32
	status_bar_height:      f32, // 26
	icon_size:              f32, // 14
	scrollbar_width:        f32, // 6
	scrollbar_min_thumb:    f32, // 25
	hover_fade_ms:          f32, // 60; 0 = instant, as in Zed
	tooltip_delay_ms:       i64, // 500
	caret_blink_timeout_ms: i64, // 10_000: the caret stops blinking, so a focused field stops waking the window
	raised_shadows:         [2]ui.Shadow, // Zed elevation_2
	modal_shadows:          [4]ui.Shadow, // Zed elevation_3
}

Palette :: struct {
	colors:  Colors,
	metrics: Metrics,
}

@(rodata)
palette := Palette{
	colors = {
		background = {0x3b, 0x41, 0x4d, 0xff},
		elevated_surface_background = {0x2f, 0x34, 0x3e, 0xff},
		panel_background = {0x2f, 0x34, 0x3e, 0xff},
		editor_background = {0x28, 0x2c, 0x33, 0xff},
		title_bar_background = {0x3b, 0x41, 0x4d, 0xff},
		title_bar_inactive_background = {0x2e, 0x34, 0x3e, 0xff},
		status_bar_background = {0x3b, 0x41, 0x4d, 0xff},
		tab_bar_background = {0x2f, 0x34, 0x3e, 0xff},
		tab_active_background = {0x28, 0x2c, 0x33, 0xff},
		tab_inactive_background = {0x2f, 0x34, 0x3e, 0xff},
		border = {0x46, 0x4b, 0x57, 0xff},
		border_variant = {0x36, 0x3c, 0x46, 0xff},
		border_focused = {0x47, 0x67, 0x9e, 0xff},
		element_background = {0x2e, 0x34, 0x3e, 0xff},
		element_hover = {0x36, 0x3c, 0x46, 0xff},
		element_active = {0x45, 0x4a, 0x56, 0xff},
		element_selected = {0x45, 0x4a, 0x56, 0xff},
		ghost_element_hover = {0x36, 0x3c, 0x46, 0xff},
		ghost_element_active = {0x45, 0x4a, 0x56, 0xff},
		ghost_element_selected = {0x45, 0x4a, 0x56, 0xff},
		text = {0xdc, 0xe0, 0xe5, 0xff},
		text_muted = {0xa9, 0xaf, 0xbc, 0xff},
		text_placeholder = {0x87, 0x8a, 0x98, 0xff},
		text_accent = {0x74, 0xad, 0xe8, 0xff},
		icon = {0xdc, 0xe0, 0xe5, 0xff},
		icon_muted = {0xa9, 0xaf, 0xbc, 0xff},
		icon_accent = {0x74, 0xad, 0xe8, 0xff},
		scrollbar_thumb_background = {0xc8, 0xcc, 0xd4, 0x4c},
		scrollbar_thumb_hover = {0x36, 0x3c, 0x46, 0xff},
		text_selection_background = {0x74, 0xad, 0xe8, 0x3d},
		modal_scrim = {0x00, 0x00, 0x00, 0x00},
		window_close_hover = {0xc4, 0x2b, 0x1c, 0xff},
		warning = {0xde, 0xc1, 0x84, 0xff},
		success = {0xa1, 0xc1, 0x81, 0xff},
		info = {0x74, 0xad, 0xe8, 0xff},
	},
	metrics = {
		text_base = 14,
		text_sm = 12,
		text_lg = 16,
		radius_sm = 4,
		radius_md = 6,
		radius_lg = 8,
		row_height = 24,
		title_bar_height = 34,
		tab_bar_height = 32,
		status_bar_height = 26,
		icon_size = 14,
		scrollbar_width = 6,
		scrollbar_min_thumb = 25,
		hover_fade_ms = 60,
		tooltip_delay_ms = 500,
		caret_blink_timeout_ms = 10_000,
		raised_shadows = {{offset = {0, 2}, blur = 3, color = {0x00, 0x00, 0x00, 0x1f}}, {offset = {0, 1}, color = {0x00, 0x00, 0x00, 0x0f}}},
		modal_shadows = {
			{offset = {0, 2}, blur = 3, color = {0x00, 0x00, 0x00, 0x1f}},
			{offset = {0, 3}, blur = 6, color = {0x00, 0x00, 0x00, 0x14}},
			{offset = {0, 6}, blur = 12, color = {0x00, 0x00, 0x00, 0x0a}},
			{offset = {0, 1}, color = {0x00, 0x00, 0x00, 0x1f}},
		},
	},
}


// The host uses the same window clear and default typography as the sample controls.
one_dark :: proc() -> ui.Theme {
	return {
		colors = {background = palette.colors.background, text = palette.colors.text,
		          icon = palette.colors.icon, border = palette.colors.border},
		metrics = {text_base = palette.metrics.text_base, icon_size = palette.metrics.icon_size,
		           hover_fade_ms = palette.metrics.hover_fade_ms,
		           caret_blink_timeout_ms = palette.metrics.caret_blink_timeout_ms},
	}
}
