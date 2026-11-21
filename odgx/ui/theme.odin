package ui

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
