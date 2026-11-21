package ui

import "base:runtime"
import "core:strings"

// Opens a radio group with one tab stop. Arrow keys move focus and selection,
// wrapping at either end. Home and End choose the first and last enabled radio.
// selected holds an application-defined option value; an unmatched value leaves
// all radios unchecked. Each radio_option supplies its own style and children.
@(deferred_in_out = _choice_group_end)
radio_group :: proc(
	cx: ^Context, name: string, selected: ^int, style := Style{},
	disabled := false, take_focus := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	return open_choice_group(cx, .Radio_Group, name, selected, style, disabled, id, loc)
}

// Opens a single-select listbox. Selection follows arrow-key focus and stops
// at the ends. Tab enters at the selected enabled option (or the first enabled
// option) and leaves the list in one step. The caller owns selection and layout.
@(deferred_in_out = _choice_group_end)
listbox :: proc(
	cx: ^Context, name: string, selected: ^int, style := Style{},
	disabled := false, take_focus := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	return open_choice_group(cx, .Listbox, name, selected, style, disabled, id, loc)
}

// Opens a radio inside radio_group. Its distinct value identifies the option
// by default, including when emitted from a loop. A press focuses it; release
// inside or keyboard activation writes value to the group's selection.
@(deferred_in_out = _choice_option_end)
radio_option :: proc(
	cx: ^Context, name: string, value: int, signal: ^Signal, style := Style{},
	disabled := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	return open_choice_option(cx, .Radio, name, value, signal, style, disabled, id, loc)
}

// Opens a named listbox option. Its distinct application value supplies its
// default identity. A disabled option may be selected by the application and
// displayed, but is skipped by keyboard navigation and cannot be activated.
@(deferred_in_out = _choice_option_end)
option :: proc(
	cx: ^Context, name: string, value: int, signal: ^Signal, style := Style{},
	disabled := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	return open_choice_option(cx, .Option, name, value, signal, style, disabled, id, loc)
}

@(private = "file")
Choice_Member :: struct {
	box:   Box_Index,
	value: int,
}

@(private)
Choice_Build :: struct {
	parent:   ^Choice_Build,
	role:     Role,
	selected: ^int,
	disabled: bool,
	enabled:  [dynamic]Choice_Member, // at most one per box, in declaration order
}

@(private = "file")
open_choice_group :: proc(
	cx: ^Context, role: Role, name: string, selected: ^int, style: Style,
	disabled: bool, id: Id_Source, loc: runtime.Source_Code_Location,
) -> bool {
	b := open_box(cx, style, role, {.Disabled} if disabled else {}, id, loc)
	if b == nil {return false}
	b.name = strings.clone(name, cx.curr.allocator)
	if !disabled {key_context(cx, CTX_CHOICE)}
	group := new(Choice_Build, cx.curr.allocator)
	group^ = {parent = cx.choice, role = role, selected = selected, disabled = disabled,
	          enabled = make([dynamic]Choice_Member, cx.curr.allocator)}
	cx.choice = group
	return true
}

@(private = "file")
open_choice_option :: proc(
	cx: ^Context, role: Role, name: string, value: int, signal: ^Signal, style: Style,
	disabled: bool, id: Id_Source, loc: runtime.Source_Code_Location,
) -> bool {
	group := cx.choice
	ensure(group != nil && group.role == (.Radio_Group if role == .Radio else Role.Listbox),
	       "ui: a radio_option belongs inside a radio_group, and an option inside a listbox", loc)
	key := id if id != nil else Id_Source(value)
	b := open_control(cx, role, name, signal, style, disabled || group.disabled, false, key, loc)
	if b == nil {return false}
	if .Disabled not_in b.flags {
		append(&group.enabled, Choice_Member{cx.stack[len(cx.stack) - 1], value})
		if signal.clicked {group.selected^ = value}
	}
	if group.selected^ == value {b.flags += {.Checked} if role == .Radio else {.Selected}}
	return true
}

@(private)
_choice_option_end :: proc(cx: ^Context, _: string, _: int, _: ^Signal, _: Style, _: bool, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

@(private)
_choice_group_end :: proc(cx: ^Context, _: string, selected: ^int, _: Style, _: bool, take_focus: bool, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	group := cx.choice
	cx.choice = group.parent
	group.selected = nil
	defer close_box(cx)
	options := group.enabled[:]
	if len(options) == 0 {return}

	// Collect the tab stop after the caller has built all options, including
	// ones nested inside layout containers. Only that stop participates in Tab.
	boxes := cx.curr.boxes[:]
	selected_at, focused_at := 0, -1
	for item, i in options {
		b := &boxes[item.box]
		b.senses -= {.Focus}
		if item.value == selected^ {selected_at = i}
		if b.id == cx.ix.focused {focused_at = i}
	}
	at := focused_at if focused_at >= 0 else selected_at
	next, prev := action(cx, Std.Select_Next), action(cx, Std.Select_Prev)
	first, last := action(cx, Std.Select_First), action(cx, Std.Select_Last)
	if next || prev || first || last {
		switch {
		case first: at = 0
		case last:  at = len(options) - 1
		case:
			at += 1 if next else -1
			if group.role == .Radio_Group {
				at = (at + len(options)) % len(options)
			} else {
				at = clamp(at, 0, len(options) - 1)
			}
		}
		selected^ = options[at].value
		request_focus(cx, boxes[options[at].box].id, .Keyboard)
	}
	stop := &boxes[options[at].box]
	stop.senses += {.Focus}
	if take_focus {request_focus(cx, stop.id, .Explicit)}
}
