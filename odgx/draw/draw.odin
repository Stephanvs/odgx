// Package draw is the vocabulary of pixels: geometry, color, the one GPU
// instance record, and the per-frame draw list that crosses from the UI core
// to a GPU backend.
//
// Pure data and pure procedures. It never touches an OS or a GPU API and holds
// no global state, so any thread may use it: the graph's loader thread builds
// []Instance for retained layers with the constructors below.
//
// Units. Everything in a List is in target pixels (physical), except instances
// whose `xform` maps world units to target pixels at draw time. The ui package
// converts from logical pixels and snaps edges to the pixel grid when it paints.
//
// The boundary this package defines:
//
//     ui paint ──► draw.List ──► gpu.render
//                      ▲
//     text.flush_uploads (atlas pixels)      draw.Retained_Store ──► gpu.retained_sync
package draw

import "core:hash/xxhash"
import "core:mem"

Rect :: struct {
	min, max: [2]f32,
}

// sRGB-encoded, straight alpha, as theme files write it. The zero value is
// fully transparent, and every style field reads zero as "none" or "default".
Color :: distinct [4]u8

// Uniform scale plus translation: p' = p*scale + offset. Rotation cannot be
// expressed: nothing in this product rotates, and axis-aligned instances keep
// exact clipping and crisp edges. Build one with camera_xform or XFORM_IDENTITY;
// a zero scale is rejected where an Xform enters a List.
Xform :: struct {
	scale:  f32,
	offset: [2]f32,
}

XFORM_IDENTITY :: Xform{scale = 1}

Kind :: enum u8 {
	Rect,      // rounded rectangle: fill, border, per-corner radii, analytic anti-aliasing
	Shadow,    // blurred rounded rectangle, closed-form Gaussian (Levien); drawn under its box
	Glyph,     // coverage mask from the mono atlas, tinted by color, gamma and contrast corrected
	Glyph_Sdf, // signed distance field from the mono atlas; any scale without re-rasterizing
	Image,     // RGBA sprite from the color atlas (color glyphs, images)
	Line,      // anti-aliased capsule from rect.xy to rect.zw; width in target pixels
}

Instance_Flag :: enum u8 {
	Border_Top,
	Border_Right,
	Border_Bottom,
	Border_Left, // no border flag set = border on all four sides
	Pixel_Snap, // round edges to whole target pixels (chrome); off for world-space content
}
Instance_Flags :: distinct bit_set[Instance_Flag; u8]

// The one record every primitive is drawn from: 64 bytes, read by the vertex
// shader from a structured buffer (D3D11, Metal) or as four per-instance vec4
// attributes (OpenGL 3.3). A frame is one instanced draw per Cmd_Instances run
// and one per retained layer; atlas pages are texture-array slices and clips and
// transforms are table indices, so nothing else splits a batch and paint order
// is instance order.
//
// Changing this struct changes every shader. Keep the size assertion and the
// field order in sync with gpu/shaders/ui.hlsl, ui.metal, and ui.glsl.
Instance :: struct #align(16) {
	rect:   [4]f32, // x0, y0, x1, y1. Line: p0.x, p0.y, p1.x, p1.y.
	data:   [4]f32, // Rect, Shadow: radii tl, tr, br, bl. Sprites: atlas uv u0, v0, u1, v1.
	color:  Color, // fill, or tint for sprites
	color2: Color, // border color (Rect)
	param:  [2]f32, // Rect: border width px, edge softness. Shadow: sigma, spread. Line: width px. Glyph_Sdf: texel range.
	clip:   u16, // index into List.clips; 0 = the whole target
	xform:  u16, // index into List.xforms; 0 = identity
	page:   u16, // atlas page (texture-array slice) for sprites
	kind:   Kind,
	flags:  Instance_Flags,
	_pad:   [8]u8, // explicit, so the 64 bytes do not depend on trailing alignment padding
}
#assert(size_of(Instance) == 64)

Atlas_Kind :: enum u8 {
	Mono, // R8: coverage and distance-field glyphs, icon-font glyphs
	Color, // RGBA8: color glyphs and images
}

// Pixels to copy into an atlas page before this frame draws. The text system
// appends these when paint rasterized new glyphs; the GPU backend applies them
// first. Pixels point into the text system's CPU page copy and stay valid until
// that system's next frame.
Texture_Upload :: struct {
	atlas:  Atlas_Kind,
	page:   u16,
	rect:   [4]i32, // x, y, w, h in texels
	pixels: []u8, // tightly packed rows: 1 byte per texel (Mono) or 4 (Color)
	stride: int, // bytes between rows in `pixels`
}

Cmd_Instances :: struct {
	first, count: u32, // a range of List.instances
}

Cmd_Retained :: struct {
	layer:        Retained,
	first, count: u32, // a range of the layer's instances
	xform:        u16, // applied on top of each instance's own xform index (which must be 0)
	clip:         u16,
	version:      u64, // the layer's version when recorded: part of the frame hash
}

// A paint-ordered run of drawing.
Cmd :: union {
	Cmd_Instances,
	Cmd_Retained,
}

// Everything one window's frame asks of a GPU backend, in order. Built by ui
// paint, read by gpu.render, rebuilt every frame. Plain data: no OS or GPU
// handles. The backend may read it only until the window's next frame begins.
List :: struct {
	cmds:          [dynamic]Cmd,
	instances:     [dynamic]Instance,
	clips:         [dynamic]Rect, // target pixels; [0] is the whole target
	xforms:        [dynamic]Xform, // [0] is identity
	uploads:       [dynamic]Texture_Upload,
	clear:         Color,
	size_px:       [2]i32,
	max_instances: int, // a limit, not a hint: `push` refuses instances past it
}

Error :: enum u8 {
	None,
	Out_Of_Memory,
	Too_Many_Layers,
}

list_init :: proc(l: ^List, max_instances: int, allocator := context.allocator) -> mem.Allocator_Error {
	unimplemented()
}

list_destroy :: proc(l: ^List) {
	unimplemented()
}

// Empties the list for a new frame and keeps its capacity. Re-adds clips[0] (the
// whole target) and xforms[0] (identity) so index 0 always means "none".
list_reset :: proc(l: ^List, size_px: [2]i32, clear: Color) {
	unimplemented()
}

// Returns the index for `r` (target pixels). Consecutive equal clips share an
// index. The table holds at most 65,535 entries; more is a programmer error.
push_clip :: proc(l: ^List, r: Rect) -> u16 {
	unimplemented()
}

push_xform :: proc(l: ^List, xf: Xform) -> u16 {
	// ensure(xf.scale > 0, "an Xform must be built, not zero-initialized")
	unimplemented()
}

// Appends an instance to the open Cmd_Instances run, opening one when the last
// cmd is a retained draw. Returns false, appending nothing, once the list holds
// max_instances: the caller (ui paint) records the overflow and keeps going, so
// a frame that asks for too much draws what fit instead of stopping the program.
push :: proc(l: ^List, inst: Instance) -> bool {
	unimplemented()
}

// Appends a retained draw, closing the open immediate run so order is kept.
push_retained :: proc(l: ^List, store: ^Retained_Store, layer: Retained, xform, clip: u16) {
	// assert(layer.extent * l.xforms[xform].scale <= RETAINED_COORD_LIMIT,
	//        "retained layer too far from the world origin for this zoom: see retained.odin")
	unimplemented()
}

// XXH3 over cmds (with each retained layer's version), instances, clips, xforms,
// clear color, and size. Equal hashes mean the frame would draw identical
// pixels, so the host can skip the submit and the present (the whole-painter
// skip described for Blick).
//
// Uploads are deliberately not hashed. They are not what a frame looks like:
// the same frame is drawn with or without them once the glyphs are resident,
// and they are applied whether or not the frame is presented. What makes the
// claim hold is the atlas's own rule: the pixels behind an Atlas_Slot never
// change while any cached glyph maps to it (a page reset bumps its generation,
// which invalidates every glyph on it), so equal instances sample equal texels.
list_hash :: proc(l: ^List) -> u64 {
	// h := xxhash.XXH3_64_with_seed(mem.slice_to_bytes(l.instances[:]), 0) ... fold the rest
	_ = xxhash.XXH3_64_default
	unimplemented()
}

// ---------------------------------------------------------------------------
// Instance constructors. Pure; any thread. Units are whatever the instance's
// xform expects: target pixels for immediate chrome, world units for layers.
// ---------------------------------------------------------------------------

rect_instance :: proc(r: Rect, fill: Color, radius: f32 = 0, border: Color = {}, border_w: f32 = 0) -> Instance {
	unimplemented()
}

line_instance :: proc(a, b: [2]f32, width_px: f32, color: Color) -> Instance {
	unimplemented()
}

shadow_instance :: proc(r: Rect, radius, sigma, spread: f32, color: Color) -> Instance {
	unimplemented()
}

sprite_instance :: proc(r: Rect, uv: [4]f32, page: u16, tint: Color, kind: Kind) -> Instance {
	// assert(kind == .Glyph || kind == .Glyph_Sdf || kind == .Image)
	unimplemented()
}

// ---------------------------------------------------------------------------
// Geometry and color helpers.
// ---------------------------------------------------------------------------

rect_size :: proc(r: Rect) -> [2]f32 {
	unimplemented()
}

rect_contains :: proc(r: Rect, p: [2]f32) -> bool {
	unimplemented()
}

// An empty result has min >= max on some axis.
rect_intersect :: proc(a, b: Rect) -> Rect {
	unimplemented()
}

rect_offset :: proc(r: Rect, d: [2]f32) -> Rect {
	unimplemented()
}

// 0xRRGGBBAA, the way theme files write colors.
hex :: proc(rgba: u32) -> Color {
	unimplemented()
}

// Component-wise interpolation in sRGB space, the space the renderer blends in.
color_lerp :: proc(a, b: Color, t: f32) -> Color {
	unimplemented()
}
