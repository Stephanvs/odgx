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
	popup:    ^Select_State, // only a select's anchored listbox
	move:     Choice_Move,
	confirm:  bool,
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
	push_choices(cx, role, selected, disabled)
	return true
}

@(private = "file")
push_choices :: proc(cx: ^Context, role: Role, selected: ^int, disabled: bool) -> ^Choice_Build {
	group := new(Choice_Build, cx.curr.allocator)
	group^ = {parent = cx.choice, role = role, selected = selected, disabled = disabled,
	          enabled = make([dynamic]Choice_Member, cx.curr.allocator)}
	cx.choice = group
	return group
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
	senses := Senses{.Hover, .Click}
	if group.popup == nil {senses += {.Focus}}
	b := open_control(cx, role, name, signal, style, disabled || group.disabled, false, key, loc, senses, activate = group.popup == nil)
	if b == nil {return false}
	if .Disabled not_in b.flags {
		append(&group.enabled, Choice_Member{cx.stack[len(cx.stack) - 1], value})
		if signal.clicked {
			group.selected^ = value
			if group.popup != nil {group.popup.open = nil}
		}
	}
	if group.selected^ == value {b.flags += {.Checked} if role == .Radio else {.Selected}}
	if group.popup != nil {
		if open, ok := &group.popup.open.?; ok {
			if .Disabled not_in b.flags && signal.hovered && cx.ix.modality == .Pointer && open.highlighted != value {
				open.highlighted = value
				cx.curr.consumed_input = true
			}
			if open.highlighted == value {b.flags += {.Highlighted}}
		}
	}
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
	if move := choice_move(cx); move != .Stay {
		at = choice_index(at, len(options), move, group.role == .Radio_Group)
		selected^ = options[at].value
		request_focus(cx, boxes[options[at].box].id, .Keyboard)
	}
	stop := &boxes[options[at].box]
	stop.senses += {.Focus}
	if take_focus {request_focus(cx, stop.id, .Explicit)}
}

@(private = "file")
Choice_Move :: enum { Stay, Next, Previous, First, Last }

@(private = "file")
choice_move :: proc(cx: ^Context) -> Choice_Move {
	if action(cx, Std.Select_Next)  {return .Next}
	if action(cx, Std.Select_Prev)  {return .Previous}
	if action(cx, Std.Select_First) {return .First}
	if action(cx, Std.Select_Last)  {return .Last}
	return .Stay
}

@(private = "file")
choice_index :: proc(at, count: int, move: Choice_Move, wrap: bool) -> int {
	index := at
	switch move {
	case .Stay:     return at
	case .First:    return 0
	case .Last:     return count - 1
	case .Next:     index += 1
	case .Previous: index -= 1
	}
	return (index + count) % count if wrap else clamp(index, 0, count - 1)
}

// Application-owned state of a collapsed select. value is the committed option
// value. While open, the keyboard highlight can move independently of value.
Select_State :: struct {
	value: int,
	open:  Maybe(Select_Open),
}

// The transient keyboard highlight of an open select. nil means no enabled
// option is available. The opening event is consumed by the trigger.
Select_Open :: struct {
	highlighted:  Maybe(int),
	opened_frame: u64,
}

// Opens a named combobox trigger. Build its content and a select_listbox inside
// this scope. Click, Space, Enter or an arrow opens the list. Arrows, Home/End
// and pointer hover move the highlight. Space, Enter or an option click commits
// it. Escape, Tab away or an outside press closes the list and preserves value.
@(deferred_in_out = _select_end)
select :: proc(
	cx: ^Context, name: string, state: ^Select_State, signal: ^Signal,
	style := Style{}, disabled := false, take_focus := false, id: Id_Source = nil, loc := #caller_location,
) -> bool {
	b := open_control(cx, .Combobox, name, signal, style, disabled, take_focus, id, loc)
	if b == nil {return false}
	if disabled {
		state.open = nil
		return true
	}
	key_context(cx, CTX_CHOICE)
	if state.open != nil {
		outside := cx.routed.dismissed == layer_id(cx, b.layer + 1)
		if action(cx, Std.Cancel) || outside || (!signal.focused && !take_focus) {
			state.open = nil
			cx.curr.consumed_input = true
		}
	} else if move := choice_move(cx); signal.clicked || move != .Stay {
		state.open = Select_Open{highlighted = state.value, opened_frame = cx.frame}
	}
	if state.open != nil {b.flags += {.Expanded}}
	return true
}

@(private)
_select_end :: proc(cx: ^Context, _: string, _: ^Select_State, _: ^Signal, _: Style, _: bool, _: bool, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Opens the listbox at placement, defaulting to the trigger's lower edge.
// Call directly inside select with the same state, and declare option
// children inside. The listbox takes its name and identity from the trigger.
@(deferred_in_out = _select_listbox_end)
select_listbox :: proc(cx: ^Context, state: ^Select_State, style := Style{}, placement: Float = nil, loc := #caller_location) -> bool {
	open, ok := state.open.?
	if !ok {return false}
	trigger := current_box(cx)
	ensure(trigger.role == .Combobox, "ui: a select_listbox belongs directly inside a select", loc)
	anchor, name, layer := trigger.id, trigger.name, trigger.layer + 1
	if layer >= TOOLTIP_LAYER {
		assert(false, "ui: overlays nest deeper than MAX_LAYERS")
		return false
	}
	// Keys are dispatched to the trigger, which keeps focus while expanded.
	move, confirm := choice_move(cx), action(cx, Std.Activate)
	if !open_layer(cx, layer, {.Dismiss_Outside}, loc) {return false}
	b := open_box_with_id(cx, style, .Listbox, {}, id_derive(anchor, "listbox", {}), loc)
	if b == nil {
		close_box(cx)
		return false
	}
	b.name = name
	b.style.float = placement if placement != nil else Float_Below{anchor}
	interact(cx, {.Block})
	group := push_choices(cx, .Listbox, &state.value, false)
	group.popup = state
	if open.opened_frame != cx.frame {group.move, group.confirm = move, confirm}
	return true
}

@(private)
_select_listbox_end :: proc(cx: ^Context, state: ^Select_State, _: Style, _: Float, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	group := cx.choice
	cx.choice = group.parent
	group.selected, group.popup = nil, nil
	defer close_box(cx) // layer
	defer close_box(cx) // listbox
	open, ok := &state.open.?
	if !ok {return} // an option committed a click
	options := group.enabled[:]
	next: Maybe(int)
	if len(options) > 0 {
		at := 0
		for item, i in options {
			if open.highlighted == item.value {
				at = i
				break
			}
			if item.value == state.value {at = i}
		}
		next = options[choice_index(at, len(options), group.move, false)].value
	}
	// Enter targeted the option that was highlighted when the key arrived.
	// A replacement for a removed or disabled option needs its own activation.
	if group.confirm && next != nil && next == open.highlighted {
		state.value = next.?
		state.open = nil
	} else if next != open.highlighted {
		open.highlighted = next
		cx.curr.consumed_input = true
	}
}
