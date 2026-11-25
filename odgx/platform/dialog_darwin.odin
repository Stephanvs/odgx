#+private
package platform

import "odgx:ui"

_dialog_open_impl :: proc(p: ^Platform, w: Window, request: ui.Dialog_Open) -> Maybe(ui.Dialog_Outcome) {
	unimplemented()
}

// No dialog can be open, so a host that quits finds none to close.
_dialog_close_impl :: proc(p: ^Platform) {}
