package ui

import "base:runtime"

// A general scroll view, and what it shares with the other boxes that scroll.
//
// Who does what:
//   application  owns the position (Scroll_State) and lends it for one call
//   scroll_view  copies the position into its box, applies the wheel, a
//                dragged thumb, and its keys to it, and takes back what layout
//                corrected
//   layout       keeps the children at their measured sizes on the scrolling
//                axes, measures what the view shows, brings the offset inside
//                it, moves it to show a box that asked, places the thumbs, and
//                writes Scroll_Room
//   routing      turns a wheel notch sideways while Shift is held, holds a
//                run of scrolls over a view that scrolls both ways to one
//                axis, and moves focus by Tab, which the views around the
//                newly focused box answer by showing it (see `route`)
//
// Layout runs after the build has handed the application's state back. So
// layout corrects the offset in every pass, which keeps the frame that is
// shown inside the content whatever the build saw, and the corrected offset
// reaches the application's state in the frame's next pass (Scroll_Record).

// A layout axis. X is 0 and Y is 1, as everywhere a Logical is indexed.
Axis :: enum u8 {
	X,
	Y,
}
Axes :: distinct bit_set[Axis; u8]

// How far one press of an arrow key moves a scroll view that has focus, in
// logical px. A page key moves it by the view's length less one of these, and
// by no less than one of these.
SCROLL_LINE :: 40

// An offset past the end of any content. scroll_to_end writes it, and layout
// brings it back to the end of the content as it measures it in that frame, so
// content that grew in the same frame is followed to its new end.
SCROLL_END :: f32(3.0e38)

// A scroll view's position, owned by the application. The zero value is
// scrolled to the start on both axes.
//
// Each view needs a state of its own. Two views that scroll together get one
// each, and the application copies one offset into the other before it builds
// the second view.
Scroll_State :: struct {
	// How far the content is scrolled on each axis, in logical px from its
	// start. The application may write it at any time. An offset outside the
	// content is shown brought back inside it, and the view writes that value
	// here in the next pass of the same frame. On an axis the view does not
	// scroll, the offset goes back to 0.
	offset:     Logical,
	// Written by scroll_view from the last layout, for the application to
	// read: the largest offset the content allows (0 on an axis whose content
	// fits, and on one the view does not scroll), and the size of the view.
	max_offset: Logical,
	viewport:   Logical,
}

// Geometry and paint of one draggable thumb, for scroll_view and uniform_list.
// A thickness of zero or less leaves the thumb out.
//
// The thumb lies over the content at the far edge of its axis: the right edge
// for a thumb that runs down, the bottom edge for one that runs across,
// `inset` px inside the box's padding. It takes no room, shows only while the
// content overflows, and dragging it scrolls in proportion. Its length is the
// share of the content that is in view, at least `min_length`. In a track
// shorter than two minimum lengths the minimum gives way, so the thumb keeps
// room to travel.
//
// `style` gives the thumb's paint and its looks. The box that scrolls sets
// the thumb's size and place, so `w`, `h`, and `float` of the style are not
// used, and a margin in it adds to the inset on its side.
Scrollbar :: struct {
	thickness:  f32,
	min_length: f32,
	inset:      f32,
	style:      Style,
}

// The thumbs of a scroll view: `x` runs along the bottom edge and `y` down
// the right edge. An axis the view does not scroll has no thumb. While both
// show, each track stops short of the other thumb, so the corner stays free.
Scrollbars :: struct {
	x, y: Scrollbar,
}

// Opens a box whose content scrolls on `axes`, at the position in `state`.
// Its children are built in full in every frame. For long uniform data use
// uniform_list, which builds only the rows in view.
//
// Layout. The view clips its children. On a scrolling axis they keep their
// measured sizes and are never shrunk to fit. A Grow child still fills a view
// that is larger than its content, and a Percent child takes its share of the
// view. Only space that is left over is spread by `justify` and `align`
// there. Size the view like any box: grow() fills the parent, and
// fit(max = n) is as large as the content up to n px and scrolls beyond that.
//
// What scrolls is everything the view shows: its children in the flow with
// their margins and the view's padding around them, and whatever a child
// shows past its own rect. A child that clips counts as its rect. A floating
// child takes no part: it stays where its placement puts it, so a Float_Pin
// child stays in view while the content moves under it.
//
// Position. `state.offset` is the application's, and writing it jumps there.
// The view never shows an offset outside the content. Layout brings it back
// inside in every pass, and the view writes the corrected value into `state`
// in the next pass of the same frame, unless the application wrote another
// offset in between. So content that shrinks is not shown scrolled past its
// end, not even for one frame. scroll_to_end jumps to the end, and
// scroll_into_view, called inside a child, brings that child into view.
//
// Input. The view senses Scroll and moves by the routed delta on its axes. A
// delta along an axis it does not scroll is not applied, and a vertical wheel
// is not turned sideways for a view that scrolls only sideways: it goes to a
// view around it that can still move that way. Nested views chain as lists
// do: a run of scrolls goes to the innermost view under the pointer that can
// still move that way (Scroll_Room). Shift turns a wheel notch sideways. A
// run of scrolls over a view that scrolls both ways holds to the axis it
// began on, and turns only for a scroll that clearly leads the other way
// (see `route`).
//
// Keyboard. A view that holds no tab stop is a tab stop itself, so that the
// keyboard can reach all of what it shows: Tab gives it focus, and it names
// the key context CTX_SCROLL. With focus, the arrow keys move it by
// SCROLL_LINE, the page keys by its length less one line and by no less than
// a line, and Home and End to its start and its end. The page keys, Home, and
// End move it up and down, or sideways when it scrolls only sideways. A key
// along an axis the view does not scroll does nothing. A view that holds a
// tab stop is none: Tab moves between the stops inside it. Which of the two
// it is, is decided in every frame as its scope ends, from the boxes of its
// own layer that were built inside it. A press does not focus a view.
//
// A view that is a tab stop needs a name, as every control does: call
// set_accessible_name inside it. A checking build reports one without a name
// as an Unnamed_Control. Its `focused` look shows while the keyboard is on it.
//
// Focus. When keyboard focus moves to a box inside the view, the view scrolls
// that box into view as scroll_into_view does: by Tab or Shift+Tab, by a key
// that moves between the options of a group or the tabs of a strip, or to the
// first control of a dialog that opens while the focus look shows. Every view
// around the box does so, and none past a floating box. Focus that a press or
// take_focus moved scrolls nothing.
//
// Tab moves focus before the frame is built, so that frame shows the box and
// `state` holds the new offset. A request moves focus after a build, and the
// build after it scrolls. That is the frame's last build when the request
// came out of its first, so the frame that is shown shows the box, and
// `state` holds the new offset one frame later. A request that came out of a
// frame's last build is answered by the next frame, which it asks for.
//
// Thumbs. `bars` adds a draggable thumb per scrolling axis (see Scrollbar).
//
// Wrapping. A view whose style says dir = .Row_Wrap breaks its children into
// lines at its own width and scrolls the lines up and down. It cannot scroll
// along its lines as well: they would have no width left to break at. So .X
// in `axes` of such a view is a programmer error. A debug build stops at it,
// at the call site, and a release build scrolls the view up and down only,
// whatever `axes` says.
//
// `axes` must not be empty (assert).
@(deferred_in_out = _scroll_view_end)
scroll_view :: proc(
	cx: ^Context,
	state: ^Scroll_State,
	axes: Axes,
	style := Style{},
	bars := Scrollbars{},
	id: Id_Source = nil,
	loc := #caller_location,
) -> bool {
	assert(axes != {}, "ui.scroll_view: a scroll view scrolls on one axis or on both")
	scrolled := axes
	if style.dir == .Row_Wrap && .X in axes {
		when ODIN_DEBUG {
			panic("ui.scroll_view: a view that wraps its children scrolls up and down only; take .X out of its axes", loc)
		}
		scrolled = {.Y}
	}
	st := style
	st.clip = true
	b := open_box(cx, st, .Scroll_View, {}, id, loc)
	if b == nil {return false}
	b.scrolls = scrolled
	s := interact(cx, {.Scroll})
	if b.slot != nil {
		rec := &b.slot.scroll
		if rec.measured && state.offset == rec.requested {state.offset = rec.applied}
		state.max_offset, state.viewport = rec.max, rec.viewport
	}
	for axis in scrolled {state.offset[int(axis)] += s.scroll[int(axis)]}
	// Not clamped here: layout does that, against the content of this pass.
	b.scroll = state.offset
	return true
}

// The content is built by now, so the view can tell whether it holds a tab
// stop. With none it is one itself, and takes its keys.
//
// The thumbs are built last, so they paint and take the pointer above the
// content. Each is built whenever its Scrollbar asks for one, also while
// nothing overflows: layout hides it then, and shows it in the very layout
// where the content first overflows.
@(private)
_scroll_view_end :: proc(
	cx: ^Context,
	state: ^Scroll_State,
	_: Axes,
	_: Style,
	bars: Scrollbars,
	_: Id_Source,
	loc: runtime.Source_Code_Location,
	opened: bool,
) {
	if !opened {return}
	at := cx.stack[len(cx.stack) - 1]
	// The axes the view scrolls on, which a view that wraps does not take as
	// they were passed (see scroll_view).
	axes := cx.curr.boxes[at].scrolls
	pad := cx.curr.boxes[at].style.pad
	rec: Scroll_Record
	if slot := cx.curr.boxes[at].slot; slot != nil {rec = slot.scroll}

	if !holds_tab_stop(cx.curr, at) {scroll_by_keys(cx, state, axes, rec.viewport)}

	asked := [Axis]Scrollbar{.X = bars.x, .Y = bars.y}
	looks: [Axis]Style
	built: [Axis]bool
	for axis in Axis {
		built[axis] = axis in axes && asked[axis].thickness > 0
		if built[axis] {looks[axis] = thumb_style(pad, asked[axis], axis)}
	}
	for axis in Axis {
		if !built[axis] {continue}
		if open_box(cx, looks[axis], .None, {.Thumb}, THUMB_IDS[axis], loc) == nil {continue}
		drag := interact(cx, {.Hover, .Drag}).drag_delta[int(axis)]
		close_box(cx)
		// The drag was routed against the frame that was shown, so the record
		// of that frame's layout says how far the thumb could travel in it.
		a, other := int(axis), Axis(1 - int(axis))
		if drag == 0 || rec.max[a] <= THUMB_MIN_OVERFLOW {continue}
		both := built[other] && rec.max[int(other)] > THUMB_MIN_OVERFLOW
		track := thumb_track(pad, rec.viewport[a], a, &looks[other] if both else nil)
		_, length := thumb_span(asked[axis].min_length, track, f64(rec.viewport[a]), f64(rec.viewport[a] + rec.max[a]), 0)
		if travel := track - length; travel > 0 {state.offset[a] += drag * rec.max[a] / travel}
	}
	cx.curr.boxes[at].scroll = state.offset
	close_box(cx)
}

// Whether box `at`, a scroll view whose content is built, holds a tab stop: a
// box built since it opened, in its own layer, that senses Focus. The boxes of
// an overlay that was opened inside the view are in a layer above it, and are
// not inside it. Costs one visit per box of the view.
@(private = "file")
holds_tab_stop :: proc(f: ^Frame, at: Box_Index) -> bool {
	layer := f.boxes[at].layer
	for &b in f.boxes[int(at) + 1:] {
		if b.layer == layer && .Focus in b.senses {return true}
	}
	return false
}

// A key that moves a scroll view which is a tab stop: its action, the axis it
// moves the view along, and how far, in logical px.
@(private = "file")
Scroll_Key :: struct {
	action: Std,
	axis:   Axis,
	by:     f32,
}

// Makes the open scroll view a tab stop with the key context CTX_SCROLL, and
// moves `state` by the key that was routed to it. `viewport` is the view's
// size in the layout that key was routed against, which gives the length of a
// page. The view declares every key, also one along an axis that is not in
// `axes`: it takes such a key and does nothing with it.
@(private = "file")
scroll_by_keys :: proc(cx: ^Context, state: ^Scroll_State, axes: Axes, viewport: Logical) {
	interact(cx, {.Focus})
	key_context(cx, CTX_SCROLL)
	// The page keys, Home, and End move up and down, or sideways in a view
	// that scrolls only sideways.
	paged := Axis.Y if .Y in axes else Axis.X
	page := max(viewport[int(paged)] - SCROLL_LINE, SCROLL_LINE)
	keys := [?]Scroll_Key {
		{.Scroll_Up, .Y, -SCROLL_LINE},
		{.Scroll_Down, .Y, SCROLL_LINE},
		{.Scroll_Left, .X, -SCROLL_LINE},
		{.Scroll_Right, .X, SCROLL_LINE},
		{.Page_Up, paged, -page},
		{.Page_Down, paged, page},
	}
	for key in keys {
		if declare_action(cx, action_of(key.action)) && key.axis in axes {state.offset[int(key.axis)] += key.by}
	}
	if declare_action(cx, action_of(Std.Select_First)) {state.offset[int(paged)] = 0}
	if declare_action(cx, action_of(Std.Select_Last)) {state.offset[int(paged)] = SCROLL_END}
}

// Scrolls every scroll view around the current box until the box is in view,
// in this frame's layout: by the least movement that shows all of it, or to
// its start when it is larger than the view. Nested views do so innermost
// first. The box comes to lie inside the view's padding. Each view takes its
// new offset into its Scroll_State in the frame's next pass, so the frame
// that is shown already shows the box.
//
// Call it inside the box's scope, in the frame the box should be revealed:
// once, when it was selected or created. Called in every frame, it keeps the
// view from being scrolled away from the box. With no scroll view around the
// box it does nothing. A box that floats is not revealed, and a box inside a
// floating box is revealed only in the views inside that floating box: a
// floating box is not part of what the views around it scroll. The last call
// inside a view wins.
//
// It is a request, not a description, so the settle check does not compare
// it. A request that moved a view makes its pass unsettled, and one that
// moved nothing leaves the window as it was. So an application may clear its
// own "reveal this" flag in the same pass that called this.
scroll_into_view :: proc(cx: ^Context) {
	f := cx.curr
	target := cx.stack[len(cx.stack) - 1]
	for k := len(cx.stack) - 1; k > 0; k -= 1 {
		inner := &f.boxes[cx.stack[k]]
		if inner.style.float != nil || inner.parent == 0 {break}
		if outer := &f.boxes[cx.stack[k - 1]]; outer.scrolls != {} {outer.reveal = target}
	}
}

// Moves `state` to the end of its content on `axes`, as layout measures it in
// the next frame that builds the view. Pure: it writes SCROLL_END, which
// layout brings back to the content's end. For the start, write zero to
// state.offset.
scroll_to_end :: proc(state: ^Scroll_State, axes := Axes{.Y}) {
	for axis in axes {state.offset[int(axis)] = SCROLL_END}
}

// What layout did with a box it scrolls (Box.scrolls) in its last pass, kept
// in the box's Slot. A visual leftover like the rest of a Slot: losing it
// costs one more pass, in which the widget sends the offset it has and layout
// brings it inside the content again.
//
// The compare-and-adopt rule of scroll_view. The view takes `applied` as the
// application's offset only while that offset still equals `requested`, the
// value the view sent into the layout that produced `applied`. So an offset
// the application wrote since (a jump to the start) is never overwritten, and
// adopting twice changes nothing. The comparison is exact: an offset that
// differs by any amount is the application's own.
//
// Layout sets Frame.scroll_adjusted when it applied another offset than the
// one requested, or when `max` or `viewport` differ from what this record
// held while the pass was built, or when it held nothing yet. Those
// comparisons are exact too. So in a settled pass the build sent the offset
// layout kept and read the geometry layout found, and building again
// describes the same window. An offset that the application wrote, or that a
// key or the wheel moved, and that layout kept as it came is settled at once:
// the view adopts the same value the next time it is built.
Scroll_Record :: struct {
	measured:  bool, // a layout has filled this record in since its slot was made
	requested: Logical, // Box.scroll as the build sent it into that layout
	applied:   Logical, // Box.scrolled: what that layout shifted the children by
	max:       Logical, // the largest offset the content allowed; 0 on an axis the box does not scroll
	viewport:  Logical, // the box's size
}

// Content that passes its view by no more than this many logical px shows no
// thumb: nothing a person could scroll to.
@(private)
THUMB_MIN_OVERFLOW :: 0.5

@(private = "file", rodata)
THUMB_IDS := [Axis]string {
	.X = "scrollbar-x",
	.Y = "scrollbar-y",
}

// The style scroll_view builds its thumb on `axis` with, in a view with
// padding `pad`. It is also how the thumb is described to layout: pinned
// `bar.inset` px inside the view's padding at the far edge across its axis,
// `bar.thickness` thick, and at least `bar.min_length` long. Layout adds what
// only it knows, the thumb's length and where on its track it starts.
@(private = "file")
thumb_style :: proc(pad: Edges, bar: Scrollbar, axis: Axis) -> Style {
	look := bar.style
	if axis == .Y {
		look.w, look.h = px(bar.thickness), fit(min = bar.min_length)
		look.float = Float_Pin{right = pad[1] + bar.inset}
	} else {
		look.w, look.h = fit(min = bar.min_length), px(bar.thickness)
		look.float = Float_Pin{bottom = pad[2] + bar.inset}
	}
	return look
}

// The axis the thumb with style `thumb` (thumb_style) runs along: 1 for the
// one pinned at its view's right edge, which runs down, else 0.
@(private)
thumb_axis :: proc(thumb: ^Style) -> int {
	pin, _ := thumb.float.(Float_Pin)
	return 1 if pin.right != nil else 0
}

// The length of the track of the thumb along `axis`, in a view `length` px
// long there with padding `pad`: the view less its padding, and less the
// thumb of the other axis while that one shows too. `other` is that thumb's
// style (thumb_style), or nil while it does not show.
@(private)
thumb_track :: proc(pad: Edges, length: f32, axis: int, other: ^Style) -> f32 {
	start, far := pad[3], pad[1]
	if axis == 1 {start, far = pad[0], pad[2]}
	if other != nil {
		// The track ends where the other thumb begins: its inset, its margin,
		// and its thickness in from the view's far edge.
		pin, _ := other.float.(Float_Pin)
		if axis == 0 {
			far = (pin.right.? or_else 0) + other.margin[1] + other.w.value
		} else {
			far = (pin.bottom.? or_else 0) + other.margin[2] + other.h.value
		}
	}
	return max(length - start - far, 0)
}

// The thumb of a box that shows `viewport` px of content `extent` px long,
// from `position` on, along a track `track` px long: how far from the track's
// start the thumb begins, and how long it is. Scroll views, whose thumbs
// layout places, and uniform_list, which places its own, share it.
//
// The length is the share of the content that is in view, taken of the
// track, at least `min_length` and at most the track. In a track shorter than
// two minimum lengths the minimum gives way, so the thumb keeps room to
// travel.
@(private)
thumb_span :: proc(min_length, track: f32, viewport, extent, position: f64) -> (start, length: f32) {
	if extent <= 0 {return 0, track}
	length = clamp(f32(f64(track) * viewport / extent), clamp(min_length, 0, track / 2), track)
	if scrollable := extent - viewport; scrollable > 0 {start = f32(position / scrollable * f64(track - length))}
	return
}
