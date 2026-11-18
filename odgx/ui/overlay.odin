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
// Open or closed is application state (Popup). The framework closes a popup by
// writing `open = false` during the call that receives it: on an outside press,
// on Cancel (Escape), or when a menu item is chosen.

Popup :: struct {
	open:         bool, // set false to close; open with popup_open
	anchor:       [2]f32, // window space, logical px
	opened_frame: u64, // the press that opened it does not count as an outside press
	return_focus: Id, // restored when the popup closes
	was_open:     bool, // bookkeeping: notices a close the application made
}

// Opens `p` at the pointer and remembers where focus returns on close.
// Opening an open popup moves it to the pointer.
popup_open :: proc(cx: ^Context, p: ^Popup) {
	unimplemented()
}

// A context menu (role Menu, context CTX_MENU, elevation Raised): a column of
// menu items at p.anchor, flipped or clamped to stay inside the window.
// Blocks the pointer over itself; an outside press closes it and is consumed.
// Up and Down move a highlight, Enter chooses, Escape closes.
// Returns false, building nothing, while closed.
@(deferred_in_out = _context_menu_end)
context_menu :: proc(cx: ^Context, p: ^Popup, style := Style{}, loc := #caller_location) -> bool {
	// if p.was_open && !p.open { request_focus(cx, p.return_focus, .Restore); p.was_open = false }
	// if !p.open { return false }
	// if cx.routed.dismissed == overlay root id { p.open = false; ...restore; return false }
	// open an overlay root in layer current+1 (Dismiss_Outside, Block), then the menu box
	// push p on cx.popups so menu_item can close it
	unimplemented()
}

@(private)
_context_menu_end :: proc(cx: ^Context, p: ^Popup, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	// if opened { if action(cx, Std.Cancel) { p.open = false }; pop cx.popups; close boxes; p.was_open = p.open }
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
