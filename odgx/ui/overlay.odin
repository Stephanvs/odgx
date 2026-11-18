package ui

import "base:runtime"
import "core:strings"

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
	highlighted:  Maybe(int), // the menu item Up and Down moved to, counted from 0; nil = none
}

// Opens `p` at the pointer and remembers where focus returns on close.
// Opening an open popup moves it to the pointer and keeps where focus returns.
popup_open :: proc(cx: ^Context, p: ^Popup) {
	open := Popup_Open {
		anchor       = cx.ix.pointer,
		opened_frame = cx.frame,
		return_focus = cx.ix.focused,
	}
	if was, ok := p.(Popup_Open); ok {open.return_focus = was.return_focus}
	p^ = open
}

// Closes `p` and asks for focus to go back to the box that had it when `p`
// opened. That is a Restore request, the lowest priority, so a take_focus in
// the same frame wins over it. Closing a closed popup does nothing.
popup_close :: proc(cx: ^Context, p: ^Popup) {
	open, ok := p.(Popup_Open)
	if !ok {return}
	request_focus(cx, open.return_focus, .Restore)
	p^ = nil
}

popup_is_open :: proc(p: Popup) -> bool {
	return p != nil
}

// A context menu (role Menu, context CTX_MENU, elevation Raised): a column of
// menu items at p.anchor, flipped or clamped to stay inside the window.
// Blocks the pointer over itself; an outside press closes it and is consumed.
// Up and Down move a highlight, wrapping and skipping disabled items; Home and
// End go to the first and last item. The pointer moving onto an enabled item
// moves the highlight there too. Enter chooses, Escape closes.
// Returns false, building nothing, while closed.
//
// The menu takes focus in the frame it opens, so its keys apply, and it is a
// focus scope of its own, so Tab stays inside it. Closing it gives focus back.
@(deferred_in_out = _context_menu_end)
context_menu :: proc(cx: ^Context, p: ^Popup, style := Style{}, loc := #caller_location) -> bool {
	open, ok := p.(Popup_Open)
	if !ok {return false}
	layer := current_box(cx).layer + 1
	assert(int(layer) < MAX_LAYERS, "ui: overlays nest deeper than MAX_LAYERS")
	if cx.routed.dismissed == layer_id(cx, layer) {
		cx.curr.consumed_input = true
		popup_close(cx, p)
		return false
	}
	id := id_derive(current_box(cx).id, nil, loc)
	if !open_layer(cx, layer, {.Dismiss_Outside}, loc) {return false}

	th := cx.desc.theme
	st := style
	st.dir = .Column
	st.elevation = .Raised
	if st.bg == {} {st.bg = th.colors.elevated_surface_background}
	if st.border_w == 0 {st.border_w = 1}
	if st.radius == 0 {st.radius = th.metrics.radius_lg}
	if st.pad == {} {st.pad = pad_all(4)}
	b := open_box_with_id(cx, st, .Menu, {.Focus_Scope}, id, loc)
	if b == nil {
		close_box(cx)
		return false
	}
	b.float = Float_At_Point{open.anchor}
	key_context(cx, CTX_MENU)
	interact(cx, {.Focus, .Block})
	if open.opened_frame == cx.frame {request_focus(cx, b.id, .Explicit)}
	append(&cx.popups, p)
	return true
}

// The menu's keys need its items, which are built by now. Items built before a
// key moved the highlight are built again: the action consumed input.
@(private)
_context_menu_end :: proc(cx: ^Context, p: ^Popup, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	moves := [4]bool {
		declare_action(cx, action_of(Std.Select_Next)),
		declare_action(cx, action_of(Std.Select_Prev)),
		declare_action(cx, action_of(Std.Select_First)),
		declare_action(cx, action_of(Std.Select_Last)),
	}
	cancel := declare_action(cx, action_of(Std.Cancel))
	declare_action(cx, action_of(Std.Confirm)) // menu_item reads it
	if cancel {
		popup_close(cx, p)
	} else if open, is_open := &p.(Popup_Open); is_open {
		items := menu_items(cx, cx.stack[len(cx.stack) - 1])
		switch {
		case moves[0]:
			open.highlighted = highlight_step(cx, items.at[:items.len], open.highlighted, +1)
		case moves[1]:
			open.highlighted = highlight_step(cx, items.at[:items.len], open.highlighted, -1)
		case moves[2]:
			open.highlighted = highlight_step(cx, items.at[:items.len], nil, +1)
		case moves[3]:
			open.highlighted = highlight_step(cx, items.at[:items.len], nil, -1)
		}
	}
	pop(&cx.popups)
	close_box(cx)
	close_box(cx)
}

// The items of a menu that the keys can reach, in order. A menu longer than
// MAX_MENU_ITEMS reaches only its first ones.
@(private = "file")
MAX_MENU_ITEMS :: 64

@(private = "file")
Menu_Items :: struct {
	at:  [MAX_MENU_ITEMS]Box_Index,
	len: int,
}

// Every Menu_Item built so far whose nearest Menu is `menu`.
@(private = "file")
menu_items :: proc(cx: ^Context, menu: Box_Index) -> (items: Menu_Items) {
	f := cx.curr
	for i := menu + 1; int(i) < len(f.boxes) && items.len < MAX_MENU_ITEMS; i += 1 {
		if f.boxes[i].role != .Menu_Item {continue}
		owner := f.boxes[i].parent
		for owner != 0 && f.boxes[owner].role != .Menu {owner = f.boxes[owner].parent}
		if owner != menu {continue}
		items.at[items.len] = i
		items.len += 1
	}
	return
}

// The next enabled item after `from` in `step`'s direction, wrapping; from nil,
// the first (or the last) enabled one. nil when every item is disabled.
@(private = "file")
highlight_step :: proc(cx: ^Context, items: []Box_Index, from: Maybe(int), step: int) -> Maybe(int) {
	n := len(items)
	if n == 0 {return nil}
	start := from.? or_else (-1 if step > 0 else n)
	for k in 1 ..= n {
		i := ((start + step * k) % n + n) % n
		if .Disabled not_in cx.curr.boxes[items[i]].flags {return i}
	}
	return nil
}

// The root of overlay layer `layer`: one full-window box per layer and frame,
// outside the window's tree, which every overlay of that layer is built under.
@(private = "file")
layer_id :: proc(cx: ^Context, layer: u8) -> Id {
	return id_derive(cx.curr.boxes[1].id, int(layer), {})
}

// Opens the root of `layer`, creating it on the first call of the frame, and
// adds `flags` to it. False at max_boxes.
@(private = "file")
open_layer :: proc(cx: ^Context, layer: u8, flags: Box_Flags, loc: runtime.Source_Code_Location) -> bool {
	f := cx.curr
	root := f.layer_roots[layer]
	if root == 0 {
		if len(f.boxes) > cx.limits.max_boxes {
			limit_hit(cx, .Boxes)
			return false
		}
		root = Box_Index(len(f.boxes))
		size := cx.input.size
		if _, err := append(&f.boxes, Box{id = layer_id(cx, layer), layer = layer, role = .Group, style = {w = px(size.x), h = px(size.y)}, loc = loc}); err != nil {
			limit_hit(cx, .Boxes)
			return false
		}
		f.layer_roots[layer] = root
	}
	f.boxes[root].flags += flags
	append(&cx.stack, root)
	return true
}

// A modal dialog (role Dialog, elevation Modal): a full-window scrim that
// blocks the pointer for everything below, and a dialog box at the top center.
// The dialog is a focus scope: Tab cycles inside it, and when it opens its first
// focusable box takes focus. Escape or a press on the scrim closes it; closing
// in any way returns focus to whatever had it before.
//
// The scrim is the box `p` is closed by; the dialog is its child. Both block
// the pointer, so a press on the dialog reaches neither the scrim nor what is
// below. The dialog's style takes the defaults below where it sets nothing.
@(deferred_in_out = _modal_end)
modal :: proc(cx: ^Context, p: ^Popup, style := Style{}, loc := #caller_location) -> bool {
	open, ok := p.(Popup_Open)
	if !ok {return false}
	layer := current_box(cx).layer + 1
	assert(int(layer) < MAX_LAYERS - 1, "ui: overlays nest deeper than MAX_LAYERS")
	id := id_derive(current_box(cx).id, nil, loc)
	if signal_for(cx, id).pressed {
		cx.curr.consumed_input = true
		popup_close(cx, p)
		return false
	}
	if !open_layer(cx, layer, {}, loc) {return false}

	th := cx.desc.theme
	scrim := open_box_with_id(cx, {bg = th.colors.modal_scrim}, .Group, {}, id, loc)
	if scrim == nil {
		close_box(cx)
		return false
	}
	scrim.float = Float_Fill_Window{}
	interact(cx, {.Click, .Block})

	st := style
	st.dir = .Column
	st.elevation = .Modal
	if st.bg == {} {st.bg = th.colors.elevated_surface_background}
	if st.border_w == 0 {st.border_w = 1}
	if st.radius == 0 {st.radius = th.metrics.radius_lg}
	if st.pad == {} {st.pad = pad_all(4)}
	if st.gap == 0 {st.gap = 4}
	dialog := open_box(cx, st, .Dialog, {.Focus_Scope, .Dispatch}, nil, loc)
	if dialog == nil {
		close_box(cx)
		close_box(cx)
		return false
	}
	dialog.float = Float_Window_Top_Center{}
	interact(cx, {.Block})
	if open.opened_frame == cx.frame {request_focus(cx, dialog.id, .Autofocus)}
	append(&cx.popups, p)
	return true
}

@(private)
_modal_end :: proc(cx: ^Context, p: ^Popup, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	if declare_action(cx, action_of(Std.Cancel)) {popup_close(cx, p)}
	pop(&cx.popups)
	close_box(cx) // the dialog
	close_box(cx) // the scrim
	close_box(cx) // the layer root
}

// One row of a menu: label left, shortcut text right. Choosing it closes the
// innermost open popup.
//
// Choosing is a click, or Enter while the menu's keys highlight it: either
// way the signal reports `clicked`. The highlighted item is Selected and
// filled with ghost_element_selected. A disabled item cannot be chosen.
menu_item :: proc(cx: ^Context, label: string, shortcut := "", disabled := false, id: Id_Source = nil, loc := #caller_location) -> Signal {
	th := cx.desc.theme
	menu := Box_Index(0)
	#reverse for i in cx.stack {
		if cx.curr.boxes[i].role == .Menu {
			menu = i
			break
		}
	}
	popup := cx.popups[len(cx.popups) - 1] if len(cx.popups) > 0 else nil
	open: ^Popup_Open
	if popup != nil && menu != 0 {open, _ = &popup.(Popup_Open)}
	index := menu_items(cx, menu).len if open != nil else 0
	highlighted := false
	if open != nil {
		if at, set := open.highlighted.?; set {highlighted = at == index}
	}

	st := Style {
		w      = grow(),
		h      = px(th.metrics.row_height),
		pad    = pad_xy(8, 0),
		gap    = 16,
		align  = .Center,
		radius = th.metrics.radius_sm,
		cursor = .Not_Allowed if disabled else .Pointer,
		bg     = th.colors.ghost_element_selected if highlighted else {},
		hover  = {bg = th.colors.ghost_element_hover},
	}
	flags: Box_Flags
	if highlighted {flags += {.Selected}}
	if disabled {flags += {.Disabled}}
	b := open_box(cx, st, .Menu_Item, flags, id, loc)
	if b == nil {return {}}
	defer close_box(cx)
	s := interact(cx, {.Hover} if disabled else {.Hover, .Click})
	// Under pointer modality the pointer last moved, so the item under it
	// takes the highlight; a key press ends that until the pointer moves again.
	// The items built before this one show the old highlight until the rebuild.
	if open != nil && !disabled && !highlighted && s.hovered && cx.ix.modality == .Pointer {
		open.highlighted = index
		cx.curr.consumed_input = true
	}
	caption := strings.clone(label, cx.curr.allocator)
	b.name = caption
	if c := add_box(cx, {text_color = th.colors.text_disabled if disabled else th.colors.text}, .Label, 0, loc); c != nil {c.label = caption}
	if shortcut != "" {
		spacer(cx, loc)
		if c := add_box(cx, {text_size = th.metrics.text_sm, text_color = th.colors.text_muted}, .Label, 0, loc); c != nil {
			c.label = strings.clone(shortcut, cx.curr.allocator)
		}
	}

	if disabled {
		s.pressed, s.clicked, s.double_clicked, s.right_clicked = false, false, false, false
		return s
	}
	if highlighted {
		r := &cx.routed
		for routed in r.actions[:r.action_count] {
			if routed.action == action_of(Std.Confirm) && routed.target == cx.curr.boxes[menu].id {s.clicked = true}
		}
	}
	if s.clicked && popup != nil {popup_close(cx, popup)}
	return s
}

// Shows `text` near the pointer once the box `target` has been hovered for
// theme.metrics.tooltip_delay_ms. While waiting it sets a deadline instead of
// animating, so a hovered window does not render frames until the tooltip is
// due. A tooltip neither takes input nor blocks it, so hovering it does not
// unhover its target. A press hides it until the pointer leaves the target.
//
// The wait is kept in the target's slot (Slot.hover_since_ns), so `target` is
// the Id of a box built in this frame, such as a widget's Signal.id. The
// tooltip sits in the top layer, below and right of the pointer.
tooltip :: proc(cx: ^Context, target: Id, text: string) {
	slot := state_find(&cx.state, target)
	if slot == nil || text == "" {return}
	r := &cx.routed
	ix := &cx.ix
	hovered := false
	if ix.modality == .Pointer {
		for id in r.hover[:r.hover_len] {
			if id == target {hovered = true}
		}
	}
	pressed := false
	for b in Mouse_Button {
		if r.pressed[b] != 0 || ix.held[b] != 0 {pressed = true}
	}
	switch {
	case !hovered:
		slot.hover_since_ns = 0
	case pressed:
		slot.hover_since_ns = TOOLTIP_PRESSED
	case slot.hover_since_ns == 0:
		slot.hover_since_ns = max(cx.input.time_ns, 1)
	}
	if slot.hover_since_ns == TOOLTIP_PRESSED || slot.hover_since_ns == 0 {return}
	th := cx.desc.theme
	due := slot.hover_since_ns + th.metrics.tooltip_delay_ms * 1_000_000
	if cx.input.time_ns < due {
		request_frame_at(cx, due)
		return
	}

	loc := #location()
	if !open_layer(cx, MAX_LAYERS - 1, {}, loc) {return}
	defer close_box(cx)
	st := Style {
		pad       = pad_xy(8, 4),
		bg        = th.colors.elevated_surface_background,
		border_w  = 1,
		radius    = th.metrics.radius_md,
		elevation = .Raised,
	}
	b := open_box_with_id(cx, st, .Tooltip, {}, id_derive(target, "tooltip", {}), loc)
	if b == nil {return}
	b.float = Float_At_Point{ix.pointer + TOOLTIP_OFFSET}
	label(cx, text, {text_size = th.metrics.text_sm}, loc)
	close_box(cx)
}

// Slot.hover_since_ns of a target pressed while hovered: no tooltip until the
// pointer leaves it.
@(private = "file")
TOOLTIP_PRESSED :: -1

// Where a tooltip's top-left corner sits from the pointer: clear of the arrow.
@(private = "file")
TOOLTIP_OFFSET :: Logical{0, 20}
