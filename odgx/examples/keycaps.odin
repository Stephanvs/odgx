package example_style

import "base:intrinsics"
import "odgx:ui"

// keycaps draws one label for each modifier and key in the current binding.
keycaps :: proc(cx: ^ui.Context, action: $A) where intrinsics.type_is_enum(A) {
	keys, ok := ui.bound_keys(cx, ui.action_of(action))
	if !ok {return}
	th := ui.theme(cx)
	if ui.h_flex(cx, {gap = 6}) {
		for key, i in keys {
			if ui.h_flex(cx, {gap = 2}, id = i) {
				for part in ui.keystroke_parts(key, cx.desc.os) {
					if part != "" {
						ui.label(cx, part, {
							pad = ui.pad_xy(4, 0), radius = th.metrics.radius_sm, bg = th.colors.element_background,
							border = th.colors.border_variant, border_w = 1, text_size = th.metrics.text_sm, text_color = th.colors.text_muted,
						})
					}
				}
			}
		}
	}
}
