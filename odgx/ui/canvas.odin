package ui

import "base:runtime"
import "odgx:draw"
import "odgx:text"

// Custom drawing.
//
// A canvas is a box (role Canvas) whose content the application records during
// the build, in canvas coordinates (logical px from the canvas's top-left) or
// in world units through an Xform. Paint splices the recording in at the
// canvas's place in paint order, composing each transform with the canvas
// origin (known only after layout) and the window's scale. So recording needs
// no final geometry, and the application never sees physical pixels or DPI.
//
// No callback is involved: the recording is data (Canvas_Item), which is how
// custom drawing works without closures.
//
// Children of a canvas are ordinary boxes, laid out inside it and painted
// above its content (a toolbar, a legend).
//
// Units. The recording procedures take plain draw geometry ([2]f32 and
// draw.Rect), in the units of their transform: world units with `xf`, canvas
// pixels without. That is the same rule draw.Instance follows. A value read
// from a Signal is a Logical, in window space, and the compiler will not take
// it here as it is. For world units, pass it through draw.camera_to_world. To
// draw in canvas pixels, subtract the canvas origin (`s.pointer - s.rect.min`)
// and convert with `[2]f32(p)`.

Canvas_Retained :: struct {
	layer: draw.Retained,
	xform: draw.Xform,
}

// An index into one canvas's own transform table (Canvas_Rec.xforms). Not a
// draw.Xform_Index: that one indexes the List's table, which does not exist
// until paint. Two types, so an index from one table cannot be used in the
// other.
Canvas_Xform_Index :: distinct u16 // 0 = canvas coordinates

Canvas_Text :: struct {
	run:    ^text.Shaped_Run, // must stay valid until this frame's paint
	origin: [2]f32, // baseline start
	size:   f32, // em size, in the units of the xform
	color:  Color,
	xform:  Canvas_Xform_Index,
}

// One instance recorded on a canvas, with the transform it was recorded under.
// The instance's own `clip` and `xform` stay 0 while it is recorded. Paint
// fills both in when it splices the instance into the List: the clip of the
// canvas, and the List index of this transform composed with the canvas origin
// and the window scale.
Canvas_Instance :: struct {
	instance: draw.Instance,
	xform:    Canvas_Xform_Index,
}

// A picture recorded on a canvas, in the units of its transform. Paint asks
// the text system for its level and its place on the atlas, so the recording
// holds the handle and never an atlas slot.
Canvas_Picture :: struct {
	picture: text.Picture,
	rect:    draw.Rect, // canvas pixels, or world units under the transform
	crop:    [4]f32, // u0, v0, u1, v1 of the picture; zero = all of it
	tint:    Color,
	xform:   Canvas_Xform_Index,
}

Canvas_Item :: union {
	Canvas_Instance,
	Canvas_Retained,
	Canvas_Text,
	Canvas_Picture,
}

Canvas_Rec :: struct {
	box:    Box_Index,
	items:  [dynamic]Canvas_Item, // in call order, which is paint order
	xforms: [dynamic]draw.Xform, // [0] = canvas coordinates
}

// Opens a canvas. Read its input with ui.interact inside; Signal.rect is the
// canvas's last laid-out rect, so `s.pointer - s.rect.min` is the pointer in
// canvas coordinates. The canvas records the size it was built against; if
// this frame's layout gives it another size, the frame is rebuilt once before
// it is shown.
//
// The canvas clips its content and its children to its rect, whatever
// style.clip says.
@(deferred_in_out = _canvas_end)
canvas :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	st := style
	st.clip = true
	b := open_box(cx, st, .Canvas, {}, id, loc)
	if b == nil {return false}
	// The slot holds the rect of the last layout. Layout flags a slot whose
	// rect changed (Frame.moved), which is what rebuilds a resized canvas.
	register(cx, b)
	f := cx.curr
	index := len(f.canvases)
	hint := 64
	if index < len(cx.prev.canvases) {hint = max(hint, len(cx.prev.canvases[index].items))}
	// As long as the last frame's recording, where the arena has room for that.
	if hint > recording_room(f) {hint = 0}
	rec := Canvas_Rec {
		box    = Box_Index(len(f.boxes) - 1),
		items  = make([dynamic]Canvas_Item, 0, hint, f.allocator),
		xforms = make([dynamic]draw.Xform, 0, 8, f.allocator),
	}
	append(&rec.xforms, draw.XFORM_IDENTITY)
	append(&f.canvases, rec)
	b.canvas = Canvas_Index(index)
	return true
}

@(private)
_canvas_end :: proc(cx: ^Context, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// The procedures below record into the innermost open canvas; calling one
// outside a canvas is a programmer error (assert). With `xf`, coordinates are
// world units mapped by xf; without it, canvas coordinates.
//
// A canvas records at most Limits.max_instances items per frame, and no more
// than the frame arena holds beside its reserve (RECORDING_ARENA_RESERVE);
// past either, the policy on Limits applies (Limit.Instances).

// A rounded rectangle, with a radius per corner (top left, top right, bottom
// right, bottom left) or one scalar for all four. With xf, the rect and radii
// scale with zoom; the border width stays in screen pixels, so outlines stay
// crisp at every zoom.
draw_rect :: proc(cx: ^Context, r: draw.Rect, fill: Color, radius: Corners = 0, border := Color{}, border_w: f32 = 0, xf: Maybe(draw.Xform) = nil) {
	rec := innermost_canvas(cx)
	index, ok := canvas_xform(cx, rec, xf)
	if !ok {return}
	// The shader scales the border width with the transform; dividing by the
	// world scale here leaves it border_w logical px on screen.
	inst := draw.rect_instance(r, fill, radius, border, border_w / rec.xforms[index].scale)
	record(cx, rec, Canvas_Instance{instance = inst, xform = index})
}

// A segment whose width is in screen pixels at every zoom.
draw_line :: proc(cx: ^Context, a, b: [2]f32, width_px: f32, color: Color, xf: Maybe(draw.Xform) = nil) {
	rec := innermost_canvas(cx)
	// A Line instance's width is in target pixels and ignores the transform.
	inst := draw.line_instance(a, b, width_px * cx.input.scale, color)
	index, ok := canvas_xform(cx, rec, xf)
	if !ok {return}
	record(cx, rec, Canvas_Instance{instance = inst, xform = index})
}

// A shaped run. With xf it draws distance-field glyphs, so a continuous zoom
// reuses the same atlas entries; without it, coverage glyphs at the exact
// physical size, like chrome text.
draw_text_run :: proc(cx: ^Context, run: ^text.Shaped_Run, origin: [2]f32, size: f32, color: Color, xf: Maybe(draw.Xform) = nil) {
	rec := innermost_canvas(cx)
	index, ok := canvas_xform(cx, rec, xf)
	if !ok {return}
	record(cx, rec, Canvas_Text{run = run, origin = origin, size = size, color = color, xform = index})
}

// Picture `p` stretched over `r`, in canvas pixels, or in world units under
// xf. `crop` is the part of the picture drawn, u0, v0, u1, v1 from 0 to 1, and
// zero draws all of it; `tint` multiplies its texels. Its level is chosen at
// paint from the size `r` lands at on screen (its size times the transform's
// scale and the window's), so a continuous zoom moves through the levels and
// reuses each one that is resident. Its corners are square, and a handle that
// names no live picture draws nothing.
//
// A picture cannot go into a retained layer: where it sits on the atlas
// changes when its page is reset, and a layer's instances are written once.
draw_picture :: proc(cx: ^Context, p: text.Picture, r: draw.Rect, tint := Color{255, 255, 255, 255}, crop := [4]f32{}, xf: Maybe(draw.Xform) = nil) {
	rec := innermost_canvas(cx)
	index, ok := canvas_xform(cx, rec, xf)
	if !ok {return}
	record(cx, rec, Canvas_Picture{picture = p, rect = r, crop = crop, tint = tint, xform = index})
}

// A whole retained layer under one transform: the cost of the frame is one
// command, whatever the layer holds.
draw_retained :: proc(cx: ^Context, layer: draw.Retained, xf: draw.Xform) {
	assert(cx.desc.store != nil, "ui.draw_retained: the Context has no Retained_Store (Context_Desc.store)")
	assert(xf.scale > 0, "ui.draw_retained: an Xform must be built, not zero-initialized")
	record(cx, innermost_canvas(cx), Canvas_Retained{layer = layer, xform = xf})
}

@(private = "file")
innermost_canvas :: proc(cx: ^Context) -> ^Canvas_Rec {
	f := cx.curr
	#reverse for i in cx.stack {
		if c := f.boxes[i].canvas; c != 0 {return &f.canvases[c]}
	}
	panic("ui: a canvas drawing procedure was called outside ui.canvas")
}

// Canvas coordinates are index 0. A transform equal to the one recorded just
// before shares its index, so a thousand labels under one camera add one entry.
// An explicit XFORM_IDENTITY gets an index of its own: text under it is drawn
// as distance-field glyphs, text at index 0 is not.
//
// The table holds as many entries as a Canvas_Xform_Index counts. Past that
// the policy on Limits applies (Limit.Transforms): false, and the item that
// asked is not recorded.
@(private = "file")
canvas_xform :: proc(cx: ^Context, rec: ^Canvas_Rec, xf: Maybe(draw.Xform)) -> (Canvas_Xform_Index, bool) {
	x, world := xf.?
	if !world {return 0, true}
	assert(x.scale > 0, "ui: an Xform must be built, not zero-initialized")
	last := len(rec.xforms) - 1
	if last > 0 && rec.xforms[last] == x {return Canvas_Xform_Index(last), true}
	if len(rec.xforms) >= int(max(Canvas_Xform_Index)) {
		limit_hit(cx, .Transforms)
		return 0, false
	}
	append(&rec.xforms, x)
	return Canvas_Xform_Index(last + 1), true
}

// A recording stops while this share of the frame arena is still free: one
// eighth. The rest of the frame takes its room there after the build: layout,
// the routing snapshot, and paint each make an array or more per box, and
// every pass of a frame shares the one arena. A recording that took the
// arena's last bytes would leave the pass nothing to lay its boxes out in.
@(private = "file")
RECORDING_ARENA_RESERVE :: 8

// How many items a recording in the arena of `f` can hold now, with the
// reserve left free. It counts the whole recording, because one that grows
// may be moved, which takes room for both for a moment.
@(private = "file")
recording_room :: proc(f: ^Frame) -> int {
	free := f.arena.total_reserved - f.arena.total_used
	kept := f.arena.total_reserved / RECORDING_ARENA_RESERVE
	if free <= kept {return 0}
	return int((free - kept) / size_of(Canvas_Item))
}

// Appends `item` to the recording. A recording that is full grows to twice its
// length, or to what the arena has room for when that is less.
@(private = "file")
record :: proc(cx: ^Context, rec: ^Canvas_Rec, item: Canvas_Item) {
	if len(rec.items) >= cx.limits.max_instances {
		limit_hit(cx, .Instances)
		return
	}
	if len(rec.items) == cap(rec.items) {
		grown := min(max(2 * cap(rec.items), 64), recording_room(cx.curr))
		if grown <= cap(rec.items) || reserve(&rec.items, grown) != nil {
			limit_hit(cx, .Instances)
			return
		}
	}
	append(&rec.items, item)
}
