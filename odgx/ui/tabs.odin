package ui

import "base:runtime"
import "core:strings"

// Opens a clipped row or column. Overflowing tabs keep their measured size.
// The wheel scrolls the strip and a new selection scrolls into view.
// Tab enters at the selected tab (or the first), and leaves in one step.
// The arrows along the strip wrap at either end. Home and End choose the first and last.
//
// Layout scrolls the strip along its direction, as it scrolls a scroll_view
// (Box.scrolls). The strip has no state of the application's to keep its
// offset in: it sends the offset the last layout applied, which its slot
// holds, moved by the wheel. Losing the slot puts the strip back at its start.
//
// The strip is one line that scrolls, so it does not wrap its tabs: a style
// that says dir = .Row_Wrap gives the row that dir = .Row gives.
@(deferred_in_out = _tab_bar_end)
tab_bar :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	st := style
	st.clip = true
	if st.dir == .Row_Wrap {st.dir = .Row}
	// A row of tabs takes the vertical wheel too, and moves sideways by it.
	flags := Box_Flags{.Scroll_Y} if st.dir == .Column else Box_Flags{.Scroll_X, .Scroll_Y}
	b := open_box(cx, st, .Tab_List, flags, id, loc)
	if b == nil {return false}
	axis := main_axis(&st)
	b.scrolls = {Axis(axis)}
	key_context(cx, CTX_VERTICAL_TAB_BAR if st.dir == .Column else CTX_TAB_BAR)
	s := interact(cx, {.Scroll})
	if b.slot != nil {
		delta := s.scroll.y
		if st.dir == .Row && abs(s.scroll.x) > abs(delta) {delta = s.scroll.x}
		b.scroll[axis] = b.slot.scroll.applied[axis] + delta
	}
	for navigation in ([?]Std{.Select_Prev, .Select_Next, .Select_First, .Select_Last}) {
		if action(cx, navigation) {cx.routed.tab_target = tab_neighbor(cx, b.id, navigation)}
	}
	return true
}

// The key was pressed on the previous frame's strip. Resolve its target by
// stable ID so the application can read the activation inside that tab().
@(private = "file")
tab_neighbor :: proc(cx: ^Context, bar: Id, navigation: Std) -> Id {
	f := cx.prev
	for stop in f.routing.focus_order {
		if stop.id != cx.ix.focused {continue}
		parent := &f.boxes[f.boxes[stop.box].parent]
		if parent.id != bar {break}
		first, last, previous, next: Id
		for c := parent.first; c != 0; c = f.boxes[c].next {
			child := &f.boxes[c]
			if child.role != .Tab {continue}
			if first == 0 {first = child.id}
			if child.id == stop.id {previous = last}
			if last == stop.id {next = child.id}
			last = child.id
		}
		#partial switch navigation {
		case .Select_First: return first
		case .Select_Last:  return last
		case .Select_Prev:  return previous if previous != 0 else last
		case .Select_Next:  return next if next != 0 else first
		}
	}
	return 0
}

@(private)
_tab_bar_end :: proc(cx: ^Context, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if !opened {return}
	defer close_box(cx)
	bar := current_box(cx)
	boxes := cx.curr.boxes[:]
	stop, focused: ^Box
	selected: Box_Index
	for c := bar.first; c != 0; c = boxes[c].next {
		child := &boxes[c]
		if child.role != .Tab {continue}
		child.senses -= {.Focus}
		if stop == nil || .Selected in child.flags {stop = child}
		if child.id == cx.ix.focused {focused = child}
		if selected == 0 && .Selected in child.flags && child.style.float == nil {selected = c}
	}
	if stop != nil {
		if focused != nil {
			stop = focused
		} else if bar.slot != nil && cx.ix.focused != 0 && cx.ix.focused == bar.slot.selected_tab {
			// The focused tab closed. Keep keyboard navigation on the replacement.
			request_focus(cx, stop.id, .Keyboard if cx.ix.focus_visible else .Explicit)
		}
		stop.senses += {.Focus}
	}

	// A selection that changed is scrolled into view by this frame's layout,
	// and so is the selection of a strip whose length changed. The length is
	// the one the last layout gave the strip, so a resize is answered in the
	// pass after the one whose layout found it. Every later pass of that frame
	// asks again: the tabs may have changed size in between.
	slot := bar.slot
	if slot == nil {return}
	axis := main_axis(&bar.style)
	length: Logical
	length[axis] = slot.scroll.viewport[axis]
	now := boxes[selected].id
	if selected != 0 && (now != slot.selected_tab || length != slot.revealed_size || slot.revealed_frame == cx.frame) {
		bar.reveal = selected
		slot.revealed_frame = cx.frame
	}
	slot.selected_tab, slot.revealed_size = now, length
}

// Opens a named tab. A click, a navigation arrow, or Home/End reports clicked on the
// destination tab. The caller owns selection and supplies a stable document ID.
@(deferred_in_out = _tab_end)
tab :: proc(cx: ^Context, name: string, active: bool, signal: ^Signal, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	b := open_control(cx, .Tab, name, signal, style, false, false, id, loc)
	if b == nil {return false}
	if active {b.flags += {.Selected}}
	if b.id == cx.routed.tab_target {
		signal.clicked = true
		request_focus(cx, b.id, .Keyboard)
	}
	return true
}

@(private)
_tab_end :: proc(cx: ^Context, _: string, _: bool, _: ^Signal, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Opens a close control under its tab. Clicking it or pressing Delete on the
// focused tab reports clicked. Build it while the application offers close.
@(deferred_in_out = _tab_close_end)
tab_close :: proc(cx: ^Context, name: string, signal: ^Signal, style := Style{}, loc := #caller_location) -> bool {
	signal^ = {}
	b := open_box(cx, style, .Button, {}, "close", loc)
	if b == nil {return false}
	b.name = strings.clone(name, cx.curr.allocator)
	signal^ = interact(cx, {.Hover, .Click})
	if action(cx, Std.Close_Tab) {signal.clicked = true}
	return true
}

@(private)
_tab_close_end :: proc(cx: ^Context, _: string, _: ^Signal, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}
