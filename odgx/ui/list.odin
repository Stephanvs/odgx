package ui

import "base:runtime"

// The half-open range of rows to build.

Row_Range :: struct {
	first, end: int, // build rows [first, end)
}

// A uniform list's state, owned by the application. The zero value is scrolled
// to the top with row 0 selected.
//
// The scroll position is a row plus an offset inside it (RAD's scroll point),
// not a pixel total: exact at any length, where an f32 pixel offset loses
// precision past a few million pixels.
List_State :: struct {
	top_row:    int,
	top_offset: f32, // px of top_row above the viewport, in [0, row_height)
	selected:   int,
	reveal:     bool, // scroll `selected` into view at the next build; set by list_move
	visible:    Row_Range, // written by uniform_list: the rows to build this frame
}

// Geometry and paint for a draggable thumb on the right of the viewport.
// A zero width omits the thumb. The list sets its final width and height.
List_Scrollbar :: struct {
	width:      f32,
	min_height: f32,
	inset:      f32,
	style:      Style,
}

// A virtualized list of `count` rows of equal height (GPUI's uniform_list).
// Writes state.visible and expects only those rows to be built, so the cost of
// a frame does not depend on `count`. Owns wheel and drag scrolling, an optional
// overlay scrollbar, and, while focused (context List), Select_Next,
// Select_Prev, Page_Up, Page_Down, Select_First, and Select_Last. A tab stop.
//
// The visible range is computed from the viewport height of the last layout;
// when this frame's layout disagrees (a resize), the frame is rebuilt once
// before it is shown, so rows never go missing at the bottom edge.
//
// h = fit(max = n) makes the list as tall as its rows, up to n px.
//
// The rows built inside are the list's children, one after another, and each
// is row_height tall whatever its style asks: the scroll position counts on
// it. A press on a row that is not a tab stop itself focuses the list. The
// scrollbar's thumb shows while the rows overflow and can be dragged.
@(deferred_in_out = _uniform_list_end)
uniform_list :: proc(
	cx: ^Context,
	state: ^List_State,
	count: int,
	row_height: f32, // positive logical pixels
	scrollbar := List_Scrollbar{},
	style := Style{},
	id: Id_Source = nil,
	loc := #caller_location,
) -> bool {
	assert(row_height > 0)
	if row_height <= 0 {return false}
	rh := row_height
	extent := f64(count) * f64(rh)
	st := style
	st.dir = .Column
	st.gap = 0
	st.clip = true
	if st.h.kind == .Fit {
		h := f32(extent) + pad_sum(&st, 1)
		if st.h.max > 0 {h = min(h, st.h.max)}
		st.h = px(max(h, st.h.min))
	}
	b := open_box(cx, st, .List, {.Scroll_Y}, id, loc)
	if b == nil {return false}
	key_context(cx, CTX_LIST)
	s := interact(cx, {.Focus, .Scroll})
	if b.style.h.kind != .Fixed {b.assumed = s.rect.max - s.rect.min}
	viewport := list_viewport(b)

	page := max(int(viewport / rh), 1)
	keys := [?]List_Key{{.Select_Next, 1}, {.Select_Prev, -1}, {.Page_Down, page}, {.Page_Up, -page}, {.Select_First, -count}, {.Select_Last, count}}
	for k in keys {
		if declare_action(cx, action_of(k.action)) {list_move(state, k.rows, count)}
	}
	state.selected = clamp(state.selected, 0, max(count - 1, 0))

	pos := list_position(state, rh) + f64(s.scroll.y)
	// The first pass reveals in the height of the last layout. When this
	// frame's layout changes it, the pass after reveals again in the new one.
	revealed := b.slot != nil && b.slot.revealed_frame == cx.frame
	if (state.reveal || revealed) && viewport > 0 {
		top := f64(state.selected) * f64(rh)
		if top < pos {
			pos = top
		} else if top + f64(rh) > pos + f64(viewport) {
			pos = top + f64(rh) - f64(viewport)
		}
		state.reveal = false
		if b.slot != nil {b.slot.revealed_frame = cx.frame}
	}
	list_scroll_to(state, pos, rh, extent - f64(viewport))

	// A growing list's first pass has no height yet and builds no row; the
	// layout that gives it one moves its slot's rect, which rebuilds it.
	rows := 0
	if viewport > 0 {
		covered := viewport + state.top_offset
		rows = int(covered / rh)
		if f32(rows) * rh < covered {rows += 1}
	}
	state.visible = {state.top_row, min(count, state.top_row + rows)}
	b.scroll = {0, state.top_offset}
	b.scroll_room = {}
	if list_position(state, rh) > 0 {b.scroll_room += {.Top}}
	if list_position(state, rh) + f64(viewport) < extent - 0.01 {b.scroll_room += {.Bottom}}
	return true
}

@(private)
_uniform_list_end :: proc(
	cx: ^Context,
	state: ^List_State,
	count: int,
	rh: f32,
	scrollbar: List_Scrollbar,
	_: Style,
	id: Id_Source,
	loc: runtime.Source_Code_Location,
	opened: bool,
) {
	if !opened {return}
	f := cx.curr
	at := cx.stack[len(cx.stack) - 1]
	for c := f.boxes[at].first; c != 0; c = f.boxes[c].next {
		if f.boxes[c].float == nil {f.boxes[c].style.h = px(rh)}
	}
	if pressed := cx.routed.pressed[.Left]; pressed != 0 {
		for i in int(at) + 1 ..< len(f.boxes) {
			if f.boxes[i].id != pressed {continue}
			if row_of(f, Box_Index(i), at) {request_focus(cx, f.boxes[at].id, .Explicit)}
			break
		}
	}
	list_scrollbar(cx, state, at, rh, f64(count) * f64(rh), scrollbar, loc)
	close_box(cx)
}

// Whether a press on box `i` focuses list `list`: `i` is inside the list, and
// neither it nor a box between it and the list is a tab stop of its own (a
// text field in a row, a nested list).
@(private = "file")
row_of :: proc(f: ^Frame, i, list: Box_Index) -> bool {
	for p := i; p != 0; p = f.boxes[p].parent {
		if p == list {return true}
		if .Focus in f.boxes[p].senses {return false}
	}
	return false
}

// A key of the List context and how many rows it moves the selection.
@(private = "file")
List_Key :: struct {
	action: Std,
	rows:   int,
}

// The height the rows show in: the list's own when it is fixed, within its
// limits as layout gives it, else the one of the last layout.
@(private = "file")
list_viewport :: proc(b: ^Box) -> f32 {
	h: f32
	if b.style.h.kind == .Fixed {
		h = clamp_size(b.style.h.value, b.style.h)
	} else if b.slot != nil {
		h = b.slot.rect.max.y - b.slot.rect.min.y
	}
	return max(h - pad_sum(&b.style, 1), 0)
}

// The scroll position in px from the top of row 0. f64, which is exact for
// any row count a list can hold.
@(private = "file")
list_position :: proc(state: ^List_State, rh: f32) -> f64 {
	return f64(state.top_row) * f64(rh) + f64(state.top_offset)
}

@(private = "file")
list_scroll_to :: proc(state: ^List_State, pos: f64, rh: f32, max_pos: f64) {
	p := clamp(pos, 0, max(max_pos, 0))
	row := int(p / f64(rh))
	state.top_row = row
	state.top_offset = f32(p - f64(row) * f64(rh))
}

// The thumb over the right edge of list `at`, placed from the list's rect of
// the last layout. Dragging it scrolls the list in proportion.
@(private = "file")
list_scrollbar :: proc(cx: ^Context, state: ^List_State, at: Box_Index, rh: f32, extent: f64, scrollbar: List_Scrollbar, loc: runtime.Source_Code_Location) {
	list := &cx.curr.boxes[at]
	viewport := list_viewport(list)
	if scrollbar.width <= 0 || viewport <= 0 || extent <= f64(viewport) + 0.5 || list.slot == nil {return}
	rect := list.slot.rect
	width := scrollbar.width
	// In a list shorter than two minimum thumbs, the minimum gives way, so the
	// thumb keeps room to travel.
	thumb := clamp(f32(f64(viewport) * f64(viewport) / extent), clamp(scrollbar.min_height, 0, viewport / 2), viewport)
	travel := viewport - thumb
	scrollable := extent - f64(viewport)
	pos := list_position(state, rh)
	corner := Logical{rect.max.x - list.style.pad[1] - width - scrollbar.inset, rect.min.y + list.style.pad[0] + f32(pos / scrollable) * travel}
	look := scrollbar.style
	look.w, look.h = px(width), px(thumb)
	bar := open_box(cx, look, .None, {}, "scrollbar", loc)
	if bar == nil {return}
	defer close_box(cx)
	bar.float = Float_At_Point{corner}
	s := interact(cx, {.Hover, .Drag})
	if s.drag_delta.y != 0 && travel > 0 {list_scroll_to(state, pos + f64(s.drag_delta.y) * scrollable / f64(travel), rh, scrollable)}
}

// Opens a list row with the supplied selection, disabled state, and style.
// Read its input with interact inside the scope.
@(deferred_in_out = _list_item_end)
list_item :: proc(cx: ^Context, selected := false, disabled := false, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	flags: Box_Flags
	if selected {flags += {.Selected}}
	if disabled {flags += {.Disabled}}
	return open_box(cx, style, .List_Item, flags, id, loc) != nil
}

@(private)
_list_item_end :: proc(cx: ^Context, _: bool, _: bool, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Moves the selection by `delta` rows, clamped to [0, count), and asks the next
// build to reveal it. Pure.
list_move :: proc(state: ^List_State, delta: int, count: int) {
	state.selected = clamp(state.selected + delta, 0, max(count - 1, 0))
	state.reveal = true
}

// Back to the top with the first row selected. Pure.
list_reset :: proc(state: ^List_State) {
	state^ = {}
}
