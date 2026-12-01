package ui

import "base:runtime"
import "core:strings"

// Dialogs and context menus paint and receive input one layer above the scope
// that opened them. Tooltips paint in the top layer and pass input through to
// the content below. The caller supplies each overlay's style and placement
// and builds its children inside the scope.
//
// Open or closed is application state (Popup). The framework closes a popup
// with popup_close during the call that receives it: on an outside press, on
// Cancel (Escape), or when a menu item is chosen. The application closes one
// the same way.

// Tooltip contents paint above every popup and never take input.
@(private)
TOOLTIP_LAYER :: MAX_LAYERS - 1

// Arrow keys navigate the first 64 items. The pointer can choose any item.
@(private = "file")
MAX_MENU_ITEMS :: 64

// The open scope counts each item once, as it is built. At scope exit the
// menu can navigate enabled items without traversing their contents.
@(private)
Popup_Scope :: struct {
	popup:      ^Popup,
	menu:       Id, // zero for a dialog
	item_count: int,
	enabled:    [MAX_MENU_ITEMS]bool,
}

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
	highlighted:  Maybe(int), // zero-based menu item highlighted by the pointer or keyboard, nil for none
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

// The point where the popup opened, in window coordinates. Zero while closed.
popup_anchor :: proc(p: Popup) -> Logical {
	if open, ok := p.(Popup_Open); ok {return open.anchor}
	return {}
}

// Opens a Menu in CTX_MENU using the caller's placement and style.
// Blocks the pointer over itself; an outside press closes it and is consumed.
// Up and Down move a highlight, wrapping and skipping disabled items; Home and
// End go to the first and last item. The pointer moving onto an enabled item
// moves the highlight there too. Enter chooses, Escape closes.
// Returns false, building nothing, while closed.
//
// The menu takes focus in the frame it opens, so its keys apply, and it is a
// focus scope of its own, so Tab stays inside it. Closing it gives focus back.
@(deferred_in_out = _context_menu_end)
context_menu :: proc(cx: ^Context, p: ^Popup, placement: Float, style := Style{}, loc := #caller_location) -> bool {
	open, ok := p.(Popup_Open)
	if !ok {return false}
	layer := current_box(cx).layer + 1
	if layer >= TOOLTIP_LAYER {
		assert(false, "ui: overlays nest deeper than MAX_LAYERS")
		return false
	}
	if cx.routed.dismissed == layer_id(cx, layer) {
		cx.curr.consumed_input = true
		popup_close(cx, p)
		return false
	}
	id := id_derive(current_box(cx).id, nil, loc)
	if !open_layer(cx, layer, {.Dismiss_Outside}, loc) {return false}

	b := open_box_with_id(cx, style, .Menu, {.Focus_Scope}, id, loc)
	if b == nil {
		close_box(cx)
		return false
	}
	b.style.float = placement
	key_context(cx, CTX_MENU)
	interact(cx, {.Focus, .Block})
	if open.opened_frame == cx.frame {request_focus(cx, b.id, .Explicit)}
	append(&cx.popups, Popup_Scope{popup = p, menu = b.id})
	return true
}

// The menu's keys need its items, which are built by now. Items built before a
// key moved the highlight are built again: the action consumed input.
@(private)
_context_menu_end :: proc(cx: ^Context, p: ^Popup, _: Float, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	moves := [4]bool {
		declare_action(cx, action_of(Std.Select_Next)),
		declare_action(cx, action_of(Std.Select_Prev)),
		declare_action(cx, action_of(Std.Select_First)),
		declare_action(cx, action_of(Std.Select_Last)),
	}
	cancel := declare_action(cx, action_of(Std.Cancel))
	declare_action(cx, action_of(Std.Confirm)) // menu_item reads it
	scope := pop(&cx.popups)
	if cancel {
		popup_close(cx, p)
	} else if open, is_open := &p.(Popup_Open); is_open {
		enabled := scope.enabled[:min(scope.item_count, MAX_MENU_ITEMS)]
		switch {
		case moves[0]:
			open.highlighted = highlight_step(enabled, open.highlighted, +1)
		case moves[1]:
			open.highlighted = highlight_step(enabled, open.highlighted, -1)
		case moves[2]:
			open.highlighted = highlight_step(enabled, nil, +1)
		case moves[3]:
			open.highlighted = highlight_step(enabled, nil, -1)
		}
	}
	close_box(cx)
	close_box(cx)
}

// The next enabled item after `from` in `step`'s direction, wrapping; from nil,
// the first (or the last) enabled one. nil when every item is disabled.
@(private = "file")
highlight_step :: proc(enabled: []bool, from: Maybe(int), step: int) -> Maybe(int) {
	n := len(enabled)
	if n == 0 {return nil}
	start := -1 if step > 0 else n
	if at, ok := from.?; ok && at >= 0 && at < n {start = at}
	for k in 1 ..= n {
		i := ((start + step * k) % n + n) % n
		if enabled[i] {return i}
	}
	return nil
}

// The root of overlay layer `layer`: one full-window box per layer and frame,
// outside the window's tree, which every overlay of that layer is built under.
@(private)
layer_id :: proc(cx: ^Context, layer: u8) -> Id {
	return id_derive(cx.curr.boxes[1].id, int(layer), {})
}

// Opens the root of `layer`, creating it on the first call of the frame, and
// adds `flags` to it. False at max_boxes.
@(private)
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

// Opens a full-window blocking backdrop with a Dialog at the caller's placement.
// The dialog is a focus scope: Tab cycles inside it, and when it opens its first
// focusable box takes focus. Escape or a press on the scrim closes it; closing
// in any way returns focus to whatever had it before.
//
// The scrim is the box `p` is closed by; the dialog is its child. Both block
// the pointer, so a press on the dialog reaches neither the scrim nor what is
// below. Both boxes use their supplied styles.
@(deferred_in_out = _modal_end)
modal :: proc(cx: ^Context, p: ^Popup, placement: Float, backdrop := Style{}, style := Style{}, loc := #caller_location) -> bool {
	open, ok := p.(Popup_Open)
	if !ok {return false}
	layer := current_box(cx).layer + 1
	if layer >= TOOLTIP_LAYER {
		assert(false, "ui: overlays nest deeper than MAX_LAYERS")
		return false
	}
	id := id_derive(current_box(cx).id, nil, loc)
	if signal_for(cx, id).pressed {
		cx.curr.consumed_input = true
		popup_close(cx, p)
		return false
	}
	if !open_layer(cx, layer, {}, loc) {return false}

	scrim := open_box_with_id(cx, backdrop, .Group, {}, id, loc)
	if scrim == nil {
		close_box(cx)
		return false
	}
	scrim.style.float = Float_Fill_Window{}
	interact(cx, {.Click, .Block})

	dialog := open_box(cx, style, .Dialog, {.Focus_Scope, .Dispatch}, nil, loc)
	if dialog == nil {
		close_box(cx)
		close_box(cx)
		return false
	}
	dialog.style.float = placement
	interact(cx, {.Block})
	if open.opened_frame == cx.frame {request_focus(cx, dialog.id, .Autofocus)}
	append(&cx.popups, Popup_Scope{popup = p})
	return true
}

@(private)
_modal_end :: proc(cx: ^Context, p: ^Popup, _: Float, _: Style, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	if declare_action(cx, action_of(Std.Cancel)) {popup_close(cx, p)}
	pop(&cx.popups)
	close_box(cx) // the dialog
	close_box(cx) // the scrim
	close_box(cx) // the layer root
}

// The item reports its menu's highlight while its caller builds the contents.
Menu_Item_Signal :: struct {
	using signal: Signal,
	highlighted:  bool,
}

// Opens a named Menu_Item with the supplied style. A click or Enter on the
// highlighted item reports clicked and closes its popup. Disabled items can
// report hover but cannot be highlighted or chosen. Disabling a pressed
// item cancels its capture, even if it becomes enabled before release.
@(deferred_in_out = _menu_item_end)
menu_item :: proc(
	cx: ^Context,
	name: string,
	signal: ^Menu_Item_Signal,
	style := Style{},
	disabled := false,
	id: Id_Source = nil,
	loc := #caller_location,
) -> bool {
	signal^ = {}
	b := open_box(cx, style, .Menu_Item, {.Disabled} if disabled else {}, id, loc)
	if b == nil {return false}
	b.name = strings.clone(name, cx.curr.allocator)
	signal.signal = interact(cx, {.Hover} if disabled else {.Hover, .Click})
	if disabled {
		for button in Mouse_Button {
			if cx.ix.held[button] == b.id {release_capture(&cx.ix, button)}
		}
		if cx.ix.clicks.id == b.id {cx.ix.clicks = {}}
		signal.held, signal.dragging, signal.drag_delta = false, false, {}
		signal.pressed, signal.clicked, signal.double_clicked, signal.right_clicked = false, false, false, false
	}
	if len(cx.popups) == 0 || b.layer == TOOLTIP_LAYER {return true}
	scope := &cx.popups[len(cx.popups) - 1]
	open, is_open := &scope.popup.(Popup_Open)
	if !is_open {return true}

	// Under pointer modality the pointer last moved, so the item under it
	// takes the highlight; a key press ends that until the pointer moves again.
	// The items built before this one show the old highlight until the rebuild.
	if scope.menu != 0 {
		index := scope.item_count
		scope.item_count += 1
		if index < MAX_MENU_ITEMS {scope.enabled[index] = !disabled}
		if disabled {return true}
		signal.highlighted = (open.highlighted.? or_else -1) == index
		if !signal.highlighted && signal.hovered && cx.ix.modality == .Pointer {
			open.highlighted = index
			signal.highlighted = true
			cx.curr.consumed_input = true
		}
		if signal.highlighted {
			b.flags += {.Selected}
			r := &cx.routed
			for routed in r.actions[:r.action_count] {
				if routed.action == action_of(Std.Confirm) && routed.target == scope.menu {signal.clicked = true}
			}
		}
	}
	if signal.clicked {popup_close(cx, scope.popup)}
	return true
}

@(private)
_menu_item_end :: proc(cx: ^Context, _: string, _: ^Menu_Item_Signal, _: Style, _: bool, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Opens a Tooltip for the caller's content once the box `target` has been
// hovered for delay_ms. While waiting it sets a deadline instead of
// animating, so a hovered window does not render frames until the tooltip is
// due. A tooltip neither takes input nor blocks it, so hovering it does not
// unhover its target. A press hides it until the pointer leaves the target.
//
// The wait is kept in the target's slot (Slot.hover_since_ns), so `target` is
// the Id of a box built in this frame, such as a widget's Signal.id. The
// tooltip sits in the top layer at the caller's placement.
@(deferred_in_out = _tooltip_end)
tooltip :: proc(cx: ^Context, target: Id, placement: Float, delay_ms: i64, style := Style{}, loc := #caller_location) -> bool {
	slot := state_find(&cx.state, target)
	if slot == nil {return false}
	r := &cx.routed
	ix := &cx.ix
	hovered := false
	if ix.modality == .Pointer {
		for id in r.hover[:r.hover_len] {
			if id == target {hovered = true}
		}
	}
	pressed := r.pressed_any != {}
	for b in Mouse_Button {
		if ix.held[b] != 0 {pressed = true}
	}
	switch {
	case !hovered:
		slot.hover_since_ns = 0
	case pressed:
		slot.hover_since_ns = TOOLTIP_PRESSED
	case slot.hover_since_ns == 0:
		slot.hover_since_ns = max(cx.input.time_ns, 1)
	}
	if slot.hover_since_ns == TOOLTIP_PRESSED || slot.hover_since_ns == 0 {return false}
	due := slot.hover_since_ns + delay_ms * 1_000_000
	if cx.input.time_ns < due {
		request_frame_at(cx, due)
		return false
	}

	if !open_layer(cx, TOOLTIP_LAYER, {}, loc) {return false}
	b := open_box_with_id(cx, style, .Tooltip, {}, id_derive(target, "tooltip", {}), loc)
	if b == nil {
		close_box(cx)
		return false
	}
	b.style.float = placement
	return true
}

@(private)
_tooltip_end :: proc(cx: ^Context, _: Id, _: Float, _: i64, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	close_box(cx)
	close_box(cx)
}

// Slot.hover_since_ns of a target pressed while hovered: no tooltip until the
// pointer leaves it.
@(private = "file")
TOOLTIP_PRESSED :: -1
