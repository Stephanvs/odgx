package ui

import "base:runtime"
import "core:strings"

// Opens a named interaction owner. Passive children inherit its paint state.
@(private)
open_control :: proc(
	cx: ^Context, role: Role, name: string, signal: ^Signal, style: Style,
	disabled, take_focus: bool, id: Id_Source, loc: runtime.Source_Code_Location,
	senses := Senses{.Hover, .Click, .Focus}, activate := true,
) -> ^Box {
	b := open_box(cx, style, role, {.Disabled} if disabled else {}, id, loc)
	if b == nil {
		signal^ = {}
		return nil
	}
	b.name = strings.clone(name, cx.curr.allocator)
	signal^ = interact(cx, {.Hover} if disabled else senses)
	if disabled {
		// Routing saw the previous frame. Cancel a press it delivered while enabled.
		for button in Mouse_Button {
			if cx.ix.held[button] == signal.id {release_capture(&cx.ix, button)}
		}
		if cx.ix.clicks.id == signal.id {cx.ix.clicks = {}}
		signal.held, signal.dragging, signal.drag_delta = false, false, {}
		signal.pressed, signal.clicked, signal.double_clicked, signal.right_clicked = false, false, false, false
		signal.focused = false
	} else {
		if activate && action(cx, Std.Activate) {signal.clicked = true}
		if take_focus || signal.pressed {request_focus(cx, signal.id, .Explicit)}
	}
	return b
}

// Opens a named checkbox. A click or keyboard activation flips the application's
// checked value before its children run. Supply all content and layout inside.
@(deferred_in_out = _check_end)
checkbox :: proc(
	cx: ^Context, name: string, checked: ^bool, signal: ^Signal,
	style := Style{}, disabled := false, take_focus := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	return open_check(cx, .Checkbox, name, checked, signal, style, disabled, take_focus, id, loc)
}

// Opens an on/off switch. Like checkbox, it borrows the application's value,
// toggles once per activation, and leaves the track, thumb, and caption to the caller.
@(deferred_in_out = _check_end)
toggle :: proc(
	cx: ^Context, name: string, checked: ^bool, signal: ^Signal,
	style := Style{}, disabled := false, take_focus := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	return open_check(cx, .Switch, name, checked, signal, style, disabled, take_focus, id, loc)
}

@(private = "file")
open_check :: proc(
	cx: ^Context, role: Role, name: string, checked: ^bool, signal: ^Signal,
	style: Style, disabled, take_focus: bool, id: Id_Source, loc: runtime.Source_Code_Location,
) -> bool {
	b := open_control(cx, role, name, signal, style, disabled, take_focus, id, loc)
	if b == nil {return false}
	if signal.clicked {checked^ = !checked^}
	if checked^ {b.flags += {.Checked}}
	return true
}

@(private)
_check_end :: proc(cx: ^Context, _: string, _: ^bool, _: ^Signal, _: Style, _: bool, _: bool, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}
