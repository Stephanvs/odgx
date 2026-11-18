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
@(deferred_in_out = _canvas_end)
canvas :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	unimplemented()
}

@(private)
_canvas_end :: proc(cx: ^Context, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	unimplemented()
}

// The procedures below record into the innermost open canvas; calling one
// outside a canvas is a programmer error (assert). With `xf`, coordinates are
// world units mapped by xf; without it, canvas coordinates.

// A rounded rectangle. With xf, the rect and radius scale with zoom; the border
// width stays in screen pixels, so outlines stay crisp at every zoom.
draw_rect :: proc(cx: ^Context, r: draw.Rect, fill: Color, radius: f32 = 0, border := Color{}, border_w: f32 = 0, xf: Maybe(draw.Xform) = nil) {
	unimplemented()
}

// A segment whose width is in screen pixels at every zoom.
draw_line :: proc(cx: ^Context, a, b: [2]f32, width_px: f32, color: Color, xf: Maybe(draw.Xform) = nil) {
	unimplemented()
}

// A shaped run. With xf it draws distance-field glyphs, so a continuous zoom
// reuses the same atlas entries; without it, coverage glyphs at the exact
// physical size, like chrome text.
draw_text_run :: proc(cx: ^Context, run: ^text.Shaped_Run, origin: [2]f32, size: f32, color: Color, xf: Maybe(draw.Xform) = nil) {
	unimplemented()
}

// A whole retained layer under one transform: the cost of the frame is one
// command, whatever the layer holds.
draw_retained :: proc(cx: ^Context, layer: draw.Retained, xf: draw.Xform) {
	unimplemented()
}
