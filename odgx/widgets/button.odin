// Package widgets provides stock controls built from the public ui primitives.
package widgets

import "odgx:ui"

// Button_Kind selects the stock appearance for a button.
Button_Kind :: ui.Button_Kind

// A themed button with an optional leading icon. The label supplies the
// accessible name unless the caller provides one, as for an icon-only button.
button :: proc(
	cx: ^ui.Context,
	label: string,
	kind := Button_Kind.Subtle,
	icon := ui.ICON_NONE,
	name := "",
	disabled := false,
	take_focus := false,
	style := ui.Style{},
	id: ui.Id_Source = nil,
	loc := #caller_location,
) -> (signal: ui.Signal) {
	root, caption, glyph := ui.button_styles(ui.theme(cx), kind, disabled, style)
	if ui.button_root(cx, name if name != "" else label, &signal, root, disabled, take_focus, id, loc) {
		if icon != ui.ICON_NONE {ui.icon(cx, icon, glyph, loc)}
		if label != "" {ui.label(cx, label, caption, loc)}
	}
	return
}
