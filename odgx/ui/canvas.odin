package ui

import "base:runtime"
import "trellis:draw"
import "trellis:text"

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

Canvas_Item :: union {
	Canvas_Instance,
	Canvas_Retained,
	Canvas_Text,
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
// A canvas records at most Limits.max_instances items per frame; past that,
// the policy on Limits applies (Limit.Instances).

// A rounded rectangle. With xf, the rect and radius scale with zoom; the border
// width stays in screen pixels, so outlines stay crisp at every zoom.
draw_rect :: proc(cx: ^Context, r: draw.Rect, fill: Color, radius: f32 = 0, border := Color{}, border_w: f32 = 0, xf: Maybe(draw.Xform) = nil) {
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

@(private = "file")
record :: proc(cx: ^Context, rec: ^Canvas_Rec, item: Canvas_Item) {
	if len(rec.items) >= cx.limits.max_instances {
		limit_hit(cx, .Instances)
		return
	}
	if _, err := append(&rec.items, item); err != nil {limit_hit(cx, .Instances)}
}
