package ui

Shadow :: struct {
	offset: Logical,
	blur:   f32, // Gaussian sigma in logical pixels
	spread: f32,
	color:  Color,
}

// An application's window clear and fallback paint for labels, icons, and borders.
Theme_Colors :: struct {
	background, text, icon, border: Color,
}

Theme_Metrics :: struct {
	text_base, icon_size:   f32,
	hover_fade_ms:          f32,
	caret_blink_timeout_ms: i64,
}

Theme :: struct {
	colors:  Theme_Colors,
	metrics: Theme_Metrics,
}
