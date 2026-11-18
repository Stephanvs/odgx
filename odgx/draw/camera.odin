package draw

// A 2D camera for canvases: world units to canvas pixels (logical).
//
// Zoom is stored as log2, so the zero Camera is the identity and zooming by a
// factor is an addition clamped in log space. Pure procedures over a value the
// application owns; the framework never keeps a camera.
Camera :: struct {
	offset:    [2]f32, // canvas pixels: where world (0, 0) lands
	zoom_log2: f32, // 0 is 1:1
}

camera_scale :: proc(c: Camera) -> f32 {
	// return exp2(c.zoom_log2)
	unimplemented()
}

// World units to canvas pixels. Paint composes it with the canvas origin and the
// window's DPI scale before it enters a List, so applications never see either.
camera_xform :: proc(c: Camera) -> Xform {
	// return {scale = camera_scale(c), offset = c.offset}
	unimplemented()
}

camera_to_world :: proc(c: Camera, canvas_point: [2]f32) -> [2]f32 {
	unimplemented()
}

camera_to_canvas :: proc(c: Camera, world_point: [2]f32) -> [2]f32 {
	unimplemented()
}

// Zooms by 2^delta_log2 keeping the world point under `pivot` (canvas pixels)
// fixed on screen, then clamps zoom_log2 to [min_log2, max_log2].
camera_zoom_at :: proc(c: ^Camera, pivot: [2]f32, delta_log2: f32, min_log2: f32 = -8, max_log2: f32 = 8) {
	// world := camera_to_world(c^, pivot)
	// c.zoom_log2 = clamp(c.zoom_log2 + delta_log2, min_log2, max_log2)
	// c.offset = pivot - world * camera_scale(c^)
	unimplemented()
}

// The world-space rectangle visible in a canvas of `viewport` size (canvas pixels).
camera_visible :: proc(c: Camera, viewport: [2]f32) -> Rect {
	unimplemented()
}
