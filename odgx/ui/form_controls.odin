package ui

import "base:runtime"
import "core:math"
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
		if .Focus in senses && (take_focus || signal.pressed) {request_focus(cx, signal.id, .Explicit)}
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

// Inclusive slider endpoints and a positive step measured from min. Both
// endpoints are reachable even when the last interval is shorter than step.
Slider_Range :: struct {
	min, max, step: f32,
}

// The range and current value published by a box with the Slider role.
Slider_Value :: struct {
	using bounds: Slider_Range,
	value: f32,
}

// The direction in which the slider value increases, independent of child layout.
Slider_Orientation :: enum {Horizontal, Vertical}

// A press or drag maps the root's width (left to right) or height (bottom to
// top) onto bounds. Arrows move one step, Page Up/Down ten, and Home/End go
// to the endpoints. The caller supplies and paints a finite, in-range value.
@(deferred_in_out = _slider_end)
slider :: proc(
	cx: ^Context, name: string, value: ^f32, bounds: Slider_Range, signal: ^Signal,
	style := Style{}, disabled := false, take_focus := false, id: Id_Source = nil, loc := #caller_location,
	orientation := Slider_Orientation.Horizontal,
) -> bool {
	assert(bounds.max > bounds.min && bounds.step > 0 && !math.is_inf(bounds.min) && !math.is_inf(bounds.max) && !math.is_inf(bounds.step))
	assert(value^ >= bounds.min && value^ <= bounds.max)
	b := open_control(cx, .Slider, name, signal, style, disabled, take_focus, id, loc, {.Hover, .Click, .Focus, .Drag}, activate = false)
	if b == nil {return false}
	if !disabled {
		key_context(cx, CTX_SLIDER)
		span := signal.rect.max.x - signal.rect.min.x
		distance := signal.pointer.x - signal.rect.min.x
		if orientation == .Vertical {
			span = signal.rect.max.y - signal.rect.min.y
			distance = signal.rect.max.y - signal.pointer.y
		}
		if cx.pass == 0 && span > 0 && (signal.held || cx.routed.released[.Left] == signal.id) {
			fraction := clamp(f64(distance) / f64(span), 0, 1)
			extent := f64(bounds.max) - f64(bounds.min)
			offset := fraction * extent
			tick := math.round(offset / f64(bounds.step)) * f64(bounds.step)
			// The upper endpoint can be nearer than the nearest regular tick.
			next := bounds.max if extent - offset <= abs(tick - offset) else f32(f64(bounds.min) + tick)
			if next != value^ {
				value^ = next
				cx.curr.consumed_input = true
			}
		}
		if action(cx, Std.Select_Prev) {value^ = slider_step(value^, bounds, -1)}
		if action(cx, Std.Select_Next) {value^ = slider_step(value^, bounds, +1)}
		if action(cx, Std.Page_Down) {value^ = slider_step(value^, bounds, -10)}
		if action(cx, Std.Page_Up) {value^ = slider_step(value^, bounds, +10)}
		if action(cx, Std.Select_First) {value^ = bounds.min}
		if action(cx, Std.Select_Last) {value^ = bounds.max}
	}
	b.range_value = {bounds, value^}
	return true
}

@(private = "file")
slider_step :: proc(value: f32, bounds: Slider_Range, count: int) -> f32 {
	start, step := f64(bounds.min), f64(bounds.step)
	index := math.round((f64(value) - start) / step)
	nearest := f32(start + index * step)
	// When starting between ticks, the first step reaches the next tick in
	// the requested direction. Comparing stored f32s avoids repeating a tick.
	if count < 0 && nearest < value {index += 1}
	if count > 0 && nearest > value {index -= 1}
	return clamp(f32(start + (index + f64(count)) * step), bounds.min, bounds.max)
}

@(private)
_slider_end :: proc(cx: ^Context, _: string, _: ^f32, _: Slider_Range, _: ^Signal, _: Style, _: bool, _: bool, _: Id_Source, _: runtime.Source_Code_Location, _: Slider_Orientation, opened: bool) {
	if opened {close_box(cx)}
}
