package ui

import "base:runtime"
import "core:strings"

// Opens a clipped horizontal strip. Overflowing tabs keep their measured
// widths. The wheel scrolls the strip and a new selection scrolls into view.
@(deferred_in_out = _tab_bar_end)
tab_bar :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	st := style
	st.dir, st.clip = .Row, true
	b := open_box(cx, st, .Tab_List, {.Scroll_X}, id, loc)
	if b == nil {return false}
	s := interact(cx, {.Scroll})
	if b.slot != nil {
		delta := s.scroll.x if abs(s.scroll.x) > abs(s.scroll.y) else s.scroll.y
		b.scroll.x = b.slot.scroll_x + delta
	}
	return true
}

@(private)
_tab_bar_end :: proc(cx: ^Context, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Layout has the final viewport and widths, including arbitrary tab content.
@(private)
place_tab_scroll :: proc(f: ^Frame, bar: ^Box, size: [][2]f32, viewport, room: f32) {
	slot := bar.slot
	if slot == nil {return}
	selected: Id
	left: f32
	for c := bar.first; c != 0; c = f.boxes[c].next {
		child := &f.boxes[c]
		if child.float != nil {continue}
		left += child.style.margin[3]
		right := left + size[c].x
		if child.role == .Tab && .Selected in child.flags {
			selected = child.id
			if selected != slot.selected_tab || bar.rect.max.x - bar.rect.min.x != slot.rect.max.x - slot.rect.min.x {
				// For a tab wider than the viewport, reveal its leading edge.
				bar.scroll.x = clamp(bar.scroll.x, min(right - viewport, left), left)
			}
			break
		}
		left = right + child.style.margin[1] + bar.style.gap
	}
	slot.selected_tab = selected
	bar.scroll.x = clamp(bar.scroll.x, 0, room)
	slot.scroll_x = bar.scroll.x
	if bar.scroll.x > 0 {bar.scroll_room += {.Left, .Top}}
	if bar.scroll.x < room {bar.scroll_room += {.Right, .Bottom}}
}

// Opens a named tab and returns its pointer signal for the caller's content.
// Use a document's stable id when tabs can move or close.
@(deferred_in_out = _tab_end)
tab :: proc(cx: ^Context, name: string, active: bool, signal: ^Signal, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	signal^ = {}
	b := open_box(cx, style, .Tab, {.Selected} if active else {}, id, loc)
	if b == nil {return false}
	b.name = strings.clone(name, cx.curr.allocator)
	signal^ = interact(cx, {.Hover, .Click})
	return true
}

@(private)
_tab_end :: proc(cx: ^Context, _: string, _: bool, _: ^Signal, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Opens a pointer-operated close control under its tab. Its identity comes
// from the parent tab. Build it only while the application shows it.
@(deferred_in_out = _tab_close_end)
tab_close :: proc(cx: ^Context, name: string, signal: ^Signal, style := Style{}, loc := #caller_location) -> bool {
	signal^ = {}
	b := open_box(cx, style, .Button, {}, "close", loc)
	if b == nil {return false}
	b.name = strings.clone(name, cx.curr.allocator)
	signal^ = interact(cx, {.Hover, .Click})
	return true
}

@(private)
_tab_close_end :: proc(cx: ^Context, _: string, _: ^Signal, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}
