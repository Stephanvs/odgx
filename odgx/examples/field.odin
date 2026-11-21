// Package example_style holds appearance choices shared by the sample applications.
package example_style

import "odgx:ui"

// field builds the editor-style input used in the workbench.
field :: proc(cx: ^ui.Context, f: ^ui.Text_Field, placeholder := "", name := "", take_focus := false, style := ui.Style{}, id: ui.Id_Source = nil, loc := #caller_location) -> ui.Field_Signal {
	th := ui.theme(cx)
	st := style
	if st.w == {} {st.w = ui.px(200)}
	st.h, st.pad, st.align = ui.px(th.metrics.row_height), ui.pad_xy(6, 0), .Center
	st.radius, st.cursor, st.bg = th.metrics.radius_sm, .Text, th.colors.editor_background
	st.border, st.border_w = th.colors.border_variant, 1
	st.focused = {border = th.colors.border_focused}
	return ui.text_field(cx, f, placeholder, name, take_focus, st, {
		placeholder = th.colors.text_placeholder, selection = th.colors.text_selection_background,
		caret = th.colors.text_accent, caret_width = 2, composition = th.colors.text, underline_width = 1,
	}, id, loc)
}
