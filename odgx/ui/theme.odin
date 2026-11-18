package ui

import "trellis:draw"

// The theme: Zed's token names (a subset of ThemeColors, plus status colors)
// and Zed's metrics. Widgets read only tokens, never literals, so a theme value
// restyles everything. A Theme is plain data, immutable after startup, so a
// background thread may read it (the graph loader colors its instances).

Theme_Colors :: struct {
	// Surfaces.
	background:                    Color, // the window behind everything
	surface_background:            Color,
	elevated_surface_background:   Color, // menus, popovers, the palette
	panel_background:              Color,
	editor_background:             Color,
	title_bar_background:          Color,
	title_bar_inactive_background: Color,
	status_bar_background:         Color,
	tab_bar_background:            Color,
	tab_active_background:         Color,
	tab_inactive_background:       Color,
	// Borders. Focus is a border color, not a separate ring.
	border:                        Color,
	border_variant:                Color,
	border_focused:                Color,
	border_selected:               Color,
	border_disabled:               Color,
	// Filled elements (buttons with a background).
	element_background:            Color,
	element_hover:                 Color,
	element_active:                Color,
	element_selected:              Color,
	element_disabled:              Color,
	// Ghost elements (transparent until hovered): list rows, subtle buttons.
	ghost_element_background:      Color,
	ghost_element_hover:           Color,
	ghost_element_active:          Color,
	ghost_element_selected:        Color,
	ghost_element_disabled:        Color,
	// Text and icons.
	text:                          Color,
	text_muted:                    Color,
	text_placeholder:              Color,
	text_disabled:                 Color,
	text_accent:                   Color,
	icon:                          Color,
	icon_muted:                    Color,
	icon_disabled:                 Color,
	icon_accent:                   Color,
	// Scrollbars, selections, overlays.
	scrollbar_thumb_background:    Color,
	scrollbar_thumb_hover:         Color,
	text_selection_background:     Color,
	search_match_background:       Color,
	drop_target_background:        Color,
	modal_scrim:                   Color, // not a Zed token: Zed's modals have no scrim; transparent by default
	window_close_hover:            Color, // the Windows close button
	// Status.
	error:                         Color,
	warning:                       Color,
	success:                       Color,
	info:                          Color,
	hint:                          Color,
}

// Zed's BoxShadow. GPUI's shaders take its blur_radius as the Gaussian's sigma
// as it is, scaled by the window scale only, so `blur` is Zed's number.
Shadow :: struct {
	offset: Logical,
	blur:   f32, // Gaussian sigma, logical px: Zed's blur_radius
	spread: f32,
	color:  Color,
}

Theme_Metrics :: struct {
	rem:                    f32, // 16
	text_base:              f32, // 14: UI body
	text_sm:                f32, // 12
	text_xs:                f32, // 10
	text_lg:                f32, // 16
	radius_sm:              f32, // 4: controls
	radius_md:              f32, // 6
	radius_lg:              f32, // 8: elevated surfaces
	button_height:          f32, // 22 (Zed's default button)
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
	raised_shadows:         [2]Shadow, // Zed elevation_2
	modal_shadows:          [4]Shadow, // Zed elevation_3
}

Theme :: struct {
	colors:  Theme_Colors,
	metrics: Theme_Metrics,
}

// Zed's One Dark, from assets/themes/one/one.json, and Zed's metrics:
//   background #3b414d, surface and panel #2f343e, editor #282c33,
//   border #464b57, border.variant #363c46, border.focused #47679e,
//   element hover #363c46, element active and selected #454a56,
//   text #dce0e5, muted #a9afbc, placeholder #878a98, accent #74ade8,
//   status: error #d07277, warning #dec184, success #a1c181, info #74ade8, hint #788ca6.
//   Raised shadow: (0, 2) blur 3 at 12% black plus (0, 1) at 6%.
//   Modal shadows: (0, 2) blur 3 at 12%, (0, 3) blur 6 at 8%, (0, 6) blur 12 at 4%, (0, 1) at 12%.
theme_one_dark :: proc() -> Theme {
	c := draw.hex
	return {
		colors = {
			background = c(0x3b414dff),
			surface_background = c(0x2f343eff),
			elevated_surface_background = c(0x2f343eff),
			panel_background = c(0x2f343eff),
			editor_background = c(0x282c33ff),
			title_bar_background = c(0x3b414dff),
			title_bar_inactive_background = c(0x2e343eff),
			status_bar_background = c(0x3b414dff),
			tab_bar_background = c(0x2f343eff),
			tab_active_background = c(0x282c33ff),
			tab_inactive_background = c(0x2f343eff),
			border = c(0x464b57ff),
			border_variant = c(0x363c46ff),
			border_focused = c(0x47679eff),
			border_selected = c(0x293b5bff),
			border_disabled = c(0x414754ff),
			element_background = c(0x2e343eff),
			element_hover = c(0x363c46ff),
			element_active = c(0x454a56ff),
			element_selected = c(0x454a56ff),
			element_disabled = c(0x2e343eff),
			ghost_element_background = c(0x00000000),
			ghost_element_hover = c(0x363c46ff),
			ghost_element_active = c(0x454a56ff),
			ghost_element_selected = c(0x454a56ff),
			ghost_element_disabled = c(0x2e343eff),
			text = c(0xdce0e5ff),
			text_muted = c(0xa9afbcff),
			text_placeholder = c(0x878a98ff),
			text_disabled = c(0x878a98ff),
			text_accent = c(0x74ade8ff),
			icon = c(0xdce0e5ff),
			icon_muted = c(0xa9afbcff),
			icon_disabled = c(0x878a98ff),
			icon_accent = c(0x74ade8ff),
			scrollbar_thumb_background = c(0xc8ccd44c),
			scrollbar_thumb_hover = c(0x363c46ff),
			text_selection_background = c(0x74ade83d),
			search_match_background = c(0x74ade866),
			drop_target_background = c(0x83899480),
			modal_scrim = c(0x00000000),
			window_close_hover = c(0xc42b1cff),
			error = c(0xd07277ff),
			warning = c(0xdec184ff),
			success = c(0xa1c181ff),
			info = c(0x74ade8ff),
			hint = c(0x788ca6ff),
		},
		metrics = {
			rem = 16,
			text_base = 14,
			text_sm = 12,
			text_xs = 10,
			text_lg = 16,
			radius_sm = 4,
			radius_md = 6,
			radius_lg = 8,
			button_height = 22,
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
			raised_shadows = {{offset = {0, 2}, blur = 3, color = c(0x0000001f)}, {offset = {0, 1}, color = c(0x0000000f)}},
			modal_shadows = {
				{offset = {0, 2}, blur = 3, color = c(0x0000001f)},
				{offset = {0, 3}, blur = 6, color = c(0x00000014)},
				{offset = {0, 6}, blur = 12, color = c(0x0000000a)},
				{offset = {0, 1}, color = c(0x0000001f)},
			},
		},
	}
}
