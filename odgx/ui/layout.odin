package ui

// Layout: Clay-style sizing (Fit, Fixed, Grow, Percent, each with min and max)
// on two axes, solved width first, so wrapped text knows its width before it
// reports its height. (RAD measures TextContent on Y with the X dimension; that
// cannot happen here.)
//
// Passes over each layer's tree. The base layer goes first, then overlay layers
// in order, so a menu can anchor to a rect the base layer produced this frame:
//
//   1. Widths, bottom-up. Fit = intrinsic width: a label's shaped width, or the
//      children's sum (main axis) or maximum (cross axis) plus padding and gaps.
//      Clamp to [min, max].
//   2. Widths, top-down. Percent takes a share of the parent's content box. Grow
//      children split the leftover space by weight. On overflow, Fit children
//      shrink toward their min, widest first; a label that shrinks truncates
//      with an ellipsis at paint time.
//   3. Text. Labels with style.wrap are wrapped at their final width
//      (text.wrap); their lines go into Frame.lines.
//   4. Heights, bottom-up: pass 1 on Y, with wrapped heights.
//   5. Heights, top-down: pass 2 on Y.
//   6. Positions, top-down. Flow along `dir` with `gap`, `justify`, and `align`.
//      A scrolling box offsets its children by Box.scroll, which the scrolling
//      widget copied in during the build (a uniform_list writes the offset
//      inside its top row; layout never reaches back into the caller's
//      List_State). Float boxes are placed by their anchor, then flipped to the
//      other side or clamped to stay in the window.
//      Rects stay fractional; paint snaps them to physical pixels.
//   7. Clips: intersect clip rects down the tree; record content extents.
//
// Each pass is a loop over a pre-order index list built once per frame, read
// forwards or backwards: no recursion, no allocation per box. About seven visits
// per box per pass; the workbench has about 3,000 boxes.
//
// After the passes: any box whose `assumed` size (what a widget built against,
// such as a list's viewport height) differs from its final size by more than
// half a pixel sets Frame.size_mismatch, which earns the frame its second build
// pass. Final rects and content extents are copied into the boxes' slots, where
// the next pass's or frame's signals read them.
@(private)
layout :: proc(cx: ^Context, f: ^Frame) {
	unimplemented()
}

// Fills f.routing, the Routing_Snapshot the next frame's input is routed
// against: hit boxes and focus stops in paint order (layer, then pre-order),
// clipped by their ancestors, and the Dispatch boxes with their parent links.
// It copies what routing will need out of each box while the box is valid
// (rect, senses, Scroll_Room, key context), so that `route` never reads a box.
// Also fills Window_Out.regions from boxes with window
// senses and the interactive boxes on top of them. A title bar with more than
// MAX_HIT_REGIONS such boxes is a programmer error (assert): dropping one
// would turn a button into a place that drags the window.
@(private)
collect :: proc(cx: ^Context, f: ^Frame) {
	unimplemented()
}
