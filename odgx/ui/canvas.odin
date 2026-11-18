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

Canvas_Retained :: struct {
	layer: draw.Retained,
	xform: draw.Xform,
}

Canvas_Text :: struct {
	run:    ^text.Shaped_Run, // must stay valid until this frame's paint
	origin: [2]f32, // baseline start
	size:   f32, // em size, in the units of the xform
	color:  Color,
	xform:  u16, // into Canvas_Rec.xforms; 0 = canvas coordinates
}

// An Instance's own xform field indexes Canvas_Rec.xforms here; paint remaps
// it into the List's table.
Canvas_Item :: union {
	draw.Instance,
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
draw_rect :: proc(cx: ^Context, r: Rect, fill: Color, radius: f32 = 0, border := Color{}, border_w: f32 = 0, xf: Maybe(draw.Xform) = nil) {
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
