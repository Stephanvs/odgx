package ui

import "base:runtime"

// Overlays: context menus, modals, tooltips.
//
// An overlay is a box in a higher layer: one above the layer of the scope that
// opened it (a menu opened from a modal sits above the modal), and tooltips in
// the top layer. Layers paint in order and record hit boxes in order, so an
// overlay is on top for both pixels and input with no special case. RAD needs
// its tooltip and menu roots built first and a blacklist rectangle; GPUI needs
// deferred draws; here it is the same paint order everything else uses.
//
// Open or closed is application state (Popup). The framework closes a popup
// with popup_close during the call that receives it: on an outside press, on
// Cancel (Escape), or when a menu item is chosen. The application closes one
// the same way.

// An overlay's open state, owned by the application. nil (the zero value) =
// closed. A tagged union, so the anchor, the opening frame, and the box that
// gets focus back exist only while the popup is open: a closed popup holds
// nothing stale to read, and there is no flag the framework must keep in step.
// Open it with popup_open, close it with popup_close, read it with
// popup_is_open.
Popup :: union {
	Popup_Open,
}

Popup_Open :: struct {
	anchor:       Logical, // window space
	opened_frame: u64, // the press that opened it does not count as an outside press
	return_focus: Id, // focused again when the popup closes
}

// Opens `p` at the pointer and remembers where focus returns on close.
// Opening an open popup moves it to the pointer and keeps where focus returns.
popup_open :: proc(cx: ^Context, p: ^Popup) {
	unimplemented()
}

// Closes `p` and asks for focus to go back to the box that had it when `p`
// opened. That is a Restore request, the lowest priority, so a take_focus in
// the same frame wins over it. Closing a closed popup does nothing.
popup_close :: proc(cx: ^Context, p: ^Popup) {
	// open, ok := p.(Popup_Open); if !ok { return }
	// request_focus(cx, open.return_focus, .Restore); p^ = nil
	unimplemented()
}

popup_is_open :: proc(p: Popup) -> bool {
	// return p != nil
	unimplemented()
}

// A context menu (role Menu, context CTX_MENU, elevation Raised): a column of
// menu items at p.anchor, flipped or clamped to stay inside the window.
// Blocks the pointer over itself; an outside press closes it and is consumed.
// Up and Down move a highlight, Enter chooses, Escape closes.
// Returns false, building nothing, while closed.
@(deferred_in_out = _context_menu_end)
context_menu :: proc(cx: ^Context, p: ^Popup, style := Style{}, loc := #caller_location) -> bool {
	// open, ok := p.(Popup_Open); if !ok { return false }
	// if cx.routed.dismissed == overlay root id { popup_close(cx, p); return false }
	// open an overlay root in layer current+1 (Dismiss_Outside, Block), then the
	// menu box, floated with Float_At_Point{open.anchor}
	// push p on cx.popups so menu_item can close it
	unimplemented()
}

@(private)
_context_menu_end :: proc(cx: ^Context, p: ^Popup, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	// if opened { if action(cx, Std.Cancel) { popup_close(cx, p) }; pop cx.popups; close boxes }
	unimplemented()
}

// A modal dialog (role Dialog, elevation Modal): a full-window scrim that
// blocks the pointer for everything below, and a dialog box at the top center.
// The dialog is a focus scope: Tab cycles inside it, and when it opens its first
// focusable box takes focus. Escape or a press on the scrim closes it; closing
// in any way returns focus to whatever had it before.
@(deferred_in_out = _modal_end)
modal :: proc(cx: ^Context, p: ^Popup, style := Style{}, loc := #caller_location) -> bool {
	unimplemented()
}

@(private)
_modal_end :: proc(cx: ^Context, p: ^Popup, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	unimplemented()
}

// One row of a menu: label left, shortcut text right. Choosing it closes the
// innermost open popup.
menu_item :: proc(cx: ^Context, label: string, shortcut := "", disabled := false, id: Id_Source = nil, loc := #caller_location) -> Signal {
	unimplemented()
}

// Shows `text` near the pointer once the box `target` has been hovered for
// theme.metrics.tooltip_delay_ms. While waiting it sets a deadline instead of
// animating, so a hovered window does not render frames until the tooltip is
// due. A tooltip neither takes input nor blocks it, so hovering it does not
// unhover its target. A press hides it.
tooltip :: proc(cx: ^Context, target: Id, text: string) {
	unimplemented()
}
