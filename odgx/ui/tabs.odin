package ui

import "base:runtime"
import "core:strings"

// Opens a clipped row or column. Overflowing tabs keep their measured size.
// The wheel scrolls the strip and a new selection scrolls into view.
// Tab enters at the selected tab (or the first), and leaves in one step.
// The arrows along the strip wrap at either end. Home and End choose the first and last.
@(deferred_in_out = _tab_bar_end)
tab_bar :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	st := style
	st.clip = true
	flags := Box_Flags{.Scroll_Y} if st.dir == .Column else Box_Flags{.Scroll_X}
	b := open_box(cx, st, .Tab_List, flags, id, loc)
	if b == nil {return false}
	key_context(cx, CTX_VERTICAL_TAB_BAR if st.dir == .Column else CTX_TAB_BAR)
	s := interact(cx, {.Scroll})
	if b.slot != nil {
		delta := s.scroll.y
		if st.dir == .Row && abs(s.scroll.x) > abs(delta) {delta = s.scroll.x}
		b.scroll[main_axis(&st)] = b.slot.tab_scroll + delta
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
	for c := bar.first; c != 0; c = boxes[c].next {
		child := &boxes[c]
		if child.role != .Tab {continue}
		child.senses -= {.Focus}
		if stop == nil || .Selected in child.flags {stop = child}
		if child.id == cx.ix.focused {focused = child}
	}
	if stop == nil {return}
	if focused != nil {
		stop = focused
	} else if bar.slot != nil && cx.ix.focused != 0 && cx.ix.focused == bar.slot.selected_tab {
		// The focused tab closed. Keep keyboard navigation on the replacement.
		request_focus(cx, stop.id, .Keyboard if cx.ix.focus_visible else .Explicit)
	}
	stop.senses += {.Focus}
}

// Layout has the final viewport and sizes, including arbitrary tab content.
@(private)
place_tab_scroll :: proc(f: ^Frame, bar: ^Box, size: [][2]f32, axis: int, viewport, room: f32) {
	slot := bar.slot
	if slot == nil {return}
	selected: Id
	visible: Logical
	visible[axis] = viewport
	begin_edge, end_edge := 3, 1
	if axis == 1 {begin_edge, end_edge = 0, 2}
	start: f32
	for c := bar.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.style.float != nil {continue}
		start += child.style.margin[begin_edge]
		end := start + size[c][axis]
		if child.role == .Tab && .Selected in child.flags {
			selected = child.id
			if selected != slot.selected_tab || visible != slot.tab_viewport {
				// For a tab larger than the viewport, reveal its leading edge.
				bar.scroll[axis] = clamp(bar.scroll[axis], min(end - viewport, start), start)
			}
			break
		}
		start = end + child.style.margin[end_edge] + bar.style.gap
	}
	slot.selected_tab, slot.tab_viewport = selected, visible
	bar.scroll[axis] = clamp(bar.scroll[axis], 0, room)
	slot.tab_scroll = bar.scroll[axis]
	if slot.tab_scroll > 0 {bar.scroll_room += {.Top}}
	if slot.tab_scroll < room {bar.scroll_room += {.Bottom}}
	if axis == 0 {
		if slot.tab_scroll > 0 {bar.scroll_room += {.Left}}
		if slot.tab_scroll < room {bar.scroll_room += {.Right}}
	}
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
