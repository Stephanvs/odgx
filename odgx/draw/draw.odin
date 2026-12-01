// Package draw is the vocabulary of pixels: geometry, color, the one GPU
// instance record, and the per-frame draw list that crosses from the UI core
// to a GPU backend.
//
// Pure data and pure procedures. It never touches an OS or a GPU API and holds
// no global state, so any thread may use it: the graph's loader thread builds
// []Instance for retained layers with the constructors below.
//
// Units. Three spaces meet in this library:
//   target pixels   what a List holds: the physical pixels of the render
//                   target. Plain [2]f32 and Rect.
//   world units     canvas content, mapped to target pixels by an Xform at
//                   draw time. Also plain [2]f32 and Rect: an instance is in
//                   whatever unit its xform expects.
//   logical pixels  what layout, input, styles, and cameras use: target pixels
//                   divided by the window's scale. The distinct types Logical
//                   and Logical_Rect.
// A logical value cannot reach a List by accident. Logical is a different type
// from [2]f32, so the compiler refuses it wherever target pixels or world
// units are expected, and to_target is the one procedure that converts. ui
// paint calls it and then snaps edges to the pixel grid.
//
// The boundary this package defines:
//
//     ui paint ──► draw.List ──► gpu.render
//                      ▲
//     text.flush_uploads (atlas pixels)      draw.Retained_Store ──► gpu.retained_sync
package draw

import "core:hash/xxhash"
import "core:mem"

// A point, a size, or a distance in logical pixels: 1 logical pixel is 1 target
// pixel at 100% scale and 1.5 at 150%. `distinct` makes this a type of its own
// with the layout and the arithmetic of [2]f32 (a + b, a * 2, a.x), so code
// reads the same. What changes is that a Logical and a plain [2]f32 do not mix:
// forgetting to multiply by the scale is a compile error, not a blurry edge
// that only shows on a 150% monitor.
Logical :: distinct [2]f32

// A rectangle with corners of type Point. `$Point` is a type parameter, like
// Rect<P> in C# or Rust. Rect and Logical_Rect are the two this library uses.
Rect_Of :: struct($Point: typeid) {
	min, max: Point,
}

// Target pixels, or world units under an Xform.
Rect :: Rect_Of([2]f32)

// Logical pixels. The ui package calls this ui.Rect.
Logical_Rect :: Rect_Of(Logical)

// sRGB-encoded, straight alpha, as theme files write it. The zero value is
// fully transparent, and every style field reads zero as "none" or "default".
Color :: distinct [4]u8

// The radii of the four corners of a rounded rectangle: top left, top right,
// bottom right, bottom left, the order Instance.data holds them in. A scalar
// gives all four, so `radius = 6` is four corners of 6. The zero value is
// four square corners. The Rect and Shadow kinds clamp each radius on its own
// to half the shorter side of their rectangle.
Corners :: distinct [4]f32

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

// Indices into a List's tables and into the atlas arrays. Each is its own type
// (`distinct` makes a new type with the same bits), so the compiler refuses a
// clip index where a transform index is expected. All three are 16 bits wide,
// and a swapped pair would otherwise compile and draw in the wrong place.
Clip_Index :: distinct u16 // into List.clips; 0 = the whole target
Xform_Index :: distinct u16 // into List.xforms; 0 = identity
Page_Index :: distinct u16 // an atlas page: one slice of the Mono or the Color texture array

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
	clip:   Clip_Index,
	xform:  Xform_Index,
	page:   Page_Index, // for sprites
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
	page:   Page_Index,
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
	xform:        Xform_Index, // applied on top of each instance's own xform index (which must be 0)
	clip:         Clip_Index,
	// 0 to 1: each instance is drawn as `fade` leaves it at this opacity. The
	// layer's buffer stays as written; the opacity travels with the draw.
	opacity:      f32,
	_:            u32, // explicit, so the hash never reads padding
	version:      u64, // the layer's version when recorded: part of the frame hash
}
#assert(size_of(Cmd_Retained) == 32)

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
	// A count that changes whenever the texels behind an atlas slot may have
	// changed: text.flush_uploads writes the text system's generation here,
	// which grows each time a page of either atlas is reset. A list that
	// samples no atlas leaves it 0, which list_reset sets. list_hash covers
	// it, so a frame drawn after a page reset is never taken for one drawn
	// before it, even when its instances are the same bytes.
	atlas_generation: u64,
}

Error :: enum u8 {
	None,
	Out_Of_Memory,
	Too_Many_Layers,
}

// The clip and transform tables are indexed by u16 and hold at most this many entries.
@(private)
TABLE_LIMIT :: 65_535

// A list holds at most this many commands. Every retained draw is one command,
// and so is every run of instances between two retained draws.
MAX_CMDS :: 4096

// The uploads table starts at this capacity and grows: the text system appends to it.
@(private)
UPLOADS_RESERVE :: 64

// Allocates every buffer the list will use: room for max_instances instances,
// MAX_CMDS commands, and full clip and transform tables, so a frame never grows
// them. Afterwards the list is empty, sized 0 x 0, ready for list_reset. On an
// error the list holds nothing and list_destroy is still safe to call.
list_init :: proc(l: ^List, max_instances: int, allocator := context.allocator) -> mem.Allocator_Error {
	l^ = {max_instances = max_instances}
	err: mem.Allocator_Error
	l.cmds, err = make([dynamic]Cmd, 0, MAX_CMDS, allocator)
	if err == nil {l.instances, err = make([dynamic]Instance, 0, max_instances, allocator)}
	if err == nil {l.clips, err = make([dynamic]Rect, 0, TABLE_LIMIT, allocator)}
	if err == nil {l.xforms, err = make([dynamic]Xform, 0, TABLE_LIMIT, allocator)}
	if err == nil {l.uploads, err = make([dynamic]Texture_Upload, 0, UPLOADS_RESERVE, allocator)}
	if err != nil {
		list_destroy(l)
		return err
	}
	list_reset(l, {}, {})
	return nil
}

// Frees every buffer and leaves the zero List.
list_destroy :: proc(l: ^List) {
	delete(l.cmds)
	delete(l.instances)
	delete(l.clips)
	delete(l.xforms)
	delete(l.uploads)
	l^ = {}
}

// Empties the list for a new frame and keeps its capacity. Re-adds clips[0] (the
// whole target) and xforms[0] (identity) so index 0 always means "none".
list_reset :: proc(l: ^List, size_px: [2]i32, clear: Color) {
	resize(&l.cmds, 0)
	resize(&l.instances, 0)
	resize(&l.clips, 0)
	resize(&l.xforms, 0)
	resize(&l.uploads, 0)
	append(&l.clips, Rect{max = {f32(size_px.x), f32(size_px.y)}})
	append(&l.xforms, XFORM_IDENTITY)
	l.clear = clear
	l.size_px = size_px
	l.atlas_generation = 0
}

// Returns the index for `r` (target pixels). Consecutive equal clips share an
// index. The table holds at most 65,535 entries; more is a programmer error.
push_clip :: proc(l: ^List, r: Rect) -> Clip_Index {
	last := len(l.clips) - 1
	if l.clips[last] == r {return Clip_Index(last)}
	ensure(len(l.clips) < TABLE_LIMIT, "draw.List holds at most 65,535 clips")
	append(&l.clips, r)
	return Clip_Index(last + 1)
}

// Returns the index for `xf`. Consecutive equal transforms share an index, so
// pushing XFORM_IDENTITY first returns 0. A scale that is not positive means the
// Xform was zero-initialized, not built: a programmer error. The table holds at
// most 65,535 entries; more is a programmer error.
push_xform :: proc(l: ^List, xf: Xform) -> Xform_Index {
	ensure(xf.scale > 0, "an Xform must be built, not zero-initialized")
	last := len(l.xforms) - 1
	if l.xforms[last] == xf {return Xform_Index(last)}
	ensure(len(l.xforms) < TABLE_LIMIT, "draw.List holds at most 65,535 transforms")
	append(&l.xforms, xf)
	return Xform_Index(last + 1)
}

// Appends an instance to the open Cmd_Instances run, opening one when the last
// cmd is a retained draw. Returns false, appending nothing, once the list holds
// max_instances: the caller (ui paint) records the overflow and keeps going, so
// a frame that asks for too much draws what fit instead of stopping the program.
push :: proc(l: ^List, inst: Instance) -> bool {
	if len(l.instances) >= l.max_instances {return false}
	assert(int(inst.clip) < len(l.clips) && int(inst.xform) < len(l.xforms), "the instance refers to a clip or transform this list does not hold")
	run: ^Cmd_Instances
	if len(l.cmds) > 0 {run, _ = &l.cmds[len(l.cmds) - 1].(Cmd_Instances)}
	if run != nil {
		run.count += 1
	} else {
		// push_retained keeps this slot spare, so a run can always open.
		assert(len(l.cmds) < cap(l.cmds))
		append(&l.cmds, Cmd_Instances{first = u32(len(l.instances)), count = 1})
	}
	append(&l.instances, inst)
	return true
}

// Appends a retained draw, closing the open immediate run so order is kept.
// It draws the whole layer as it is now: its count and version are recorded.
// `opacity`, from 0 to 1, fades every instance of the draw as `fade` does.
// A stale handle is a programmer error. Returns false, appending nothing, when
// the command table is full: it holds MAX_CMDS commands, less one slot that
// stays spare so an instance pushed after this draw can still open its run. The
// caller records the overflow and keeps going, as with `push`.
push_retained :: proc(l: ^List, store: ^Retained_Store, layer: Retained, xform: Xform_Index, clip: Clip_Index, opacity: f32 = 1) -> bool {
	rl := retained_layer(store, layer)
	ensure(rl != nil, "stale retained handle")
	assert(int(clip) < len(l.clips), "push_retained: no such clip in this list")
	assert(opacity >= 0 && opacity <= 1, "push_retained: an opacity lies in 0 ..= 1")
	assert(
		rl.extent * l.xforms[xform].scale <= RETAINED_COORD_LIMIT,
		"retained layer too far from the world origin for this zoom: see retained.odin",
	)
	if len(l.cmds) + 2 > cap(l.cmds) {return false}
	append(&l.cmds, Cmd_Retained{layer = layer, count = u32(rl.count), xform = xform, clip = clip, opacity = opacity, version = rl.version})
	return true
}

// `inst` as it paints at `opacity`, from 0 to 1: the alpha of its color and of
// its color2 multiplied by it and truncated to a whole step. ui paint fades the
// instances of an overlay that is opening with this rule, and the GPU applies
// the same rule to the instances of a Cmd_Retained, so content looks the same
// whether it was recorded this frame or retained.
fade :: proc(inst: Instance, opacity: f32) -> Instance {
	out := inst
	out.color.a = u8(f32(inst.color.a) * opacity)
	out.color2.a = u8(f32(inst.color2.a) * opacity)
	return out
}

@(private)
Hash_Header :: struct {
	counts:           [4]u32, // cmds, instances, clips, xforms: keeps the table boundaries in the hash
	size_px:          [2]i32,
	clear:            Color,
	_:                u32, // explicit, so the hash never reads padding
	atlas_generation: u64,
}

// XXH3 over cmds (with each retained layer's version), instances, clips, xforms,
// clear color, size, and the atlas generation. Equal hashes mean the frame
// would draw identical pixels, so the host can skip the submit and the present
// (the whole-painter skip described for Blick).
//
// Uploads are deliberately not hashed. They are not what a frame looks like:
// the same frame is drawn with or without them once the glyphs and pictures
// are resident, and they are applied whether or not the frame is presented.
// What makes the claim hold is the atlas's own rule: the texels behind an
// atlas slot change only when its page is reset, and every reset changes
// atlas_generation. A glyph or a picture whose pixels change takes a new slot
// instead (text.picture_replace), so its instances change. Between two resets
// equal instances sample equal texels; across a reset the generation differs,
// and so does the hash.
list_hash :: proc(l: ^List) -> u64 {
	state: xxhash.XXH3_state
	xxhash.XXH3_init_state(&state)
	xxhash.XXH3_64_reset(&state)

	header := Hash_Header {
		counts           = {u32(len(l.cmds)), u32(len(l.instances)), u32(len(l.clips)), u32(len(l.xforms))},
		size_px          = l.size_px,
		clear            = l.clear,
		atlas_generation = l.atlas_generation,
	}
	xxhash.XXH3_64_update(&state, mem.ptr_to_bytes(&header))

	// Each command is hashed as a Cmd_Retained, which has no implicit padding,
	// so the union's unused bytes never reach the hash. Live layer handles are
	// never 0, so an immediate run cannot collide with a retained draw.
	for cmd in l.cmds {
		record: Cmd_Retained
		switch c in cmd {
		case Cmd_Instances:
			record = {first = c.first, count = c.count}
		case Cmd_Retained:
			record = c
		}
		xxhash.XXH3_64_update(&state, mem.ptr_to_bytes(&record))
	}
	xxhash.XXH3_64_update(&state, mem.slice_to_bytes(l.instances[:]))
	xxhash.XXH3_64_update(&state, mem.slice_to_bytes(l.clips[:]))
	xxhash.XXH3_64_update(&state, mem.slice_to_bytes(l.xforms[:]))
	return xxhash.XXH3_64_digest(&state)
}

// ---------------------------------------------------------------------------
// Instance constructors. Pure; any thread. Units are whatever the instance's
// xform expects: target pixels for immediate chrome, world units for layers.
// ---------------------------------------------------------------------------

// A rounded rectangle with a radius per corner, and a border on all four sides
// when border_w > 0. A scalar radius rounds every corner alike. Clip,
// transform, and flags are 0: set them on the result.
rect_instance :: proc(r: Rect, fill: Color, radius: Corners = 0, border: Color = {}, border_w: f32 = 0) -> Instance {
	return {
		kind = .Rect,
		rect = {r.min.x, r.min.y, r.max.x, r.max.y},
		data = cast([4]f32)radius,
		color = fill,
		color2 = border,
		param = {border_w, 0},
	}
}

// A capsule from a to b, width_px wide in target pixels at every zoom.
line_instance :: proc(a, b: [2]f32, width_px: f32, color: Color) -> Instance {
	return {kind = .Line, rect = {a.x, a.y, b.x, b.y}, color = color, param = {width_px, 0}}
}

// The blurred shadow of a rounded rectangle: sigma is the Gaussian's standard
// deviation and spread grows the box before the blur. Each quarter of the
// shadow takes the radius of its own corner, and spread grows every corner
// that is rounded. A scalar radius rounds every corner alike.
shadow_instance :: proc(r: Rect, radius: Corners, sigma, spread: f32, color: Color) -> Instance {
	return {
		kind = .Shadow,
		rect = {r.min.x, r.min.y, r.max.x, r.max.y},
		data = cast([4]f32)radius,
		color = color,
		param = {sigma, spread},
	}
}

// The kinds that sample an atlas page. sprite_instance takes this, not Kind,
// so a Rect, a Shadow, or a Line cannot be asked for: the compiler rejects the
// call, where an assertion would only fail on the day that line ran.
Sprite_Kind :: enum u8 {
	Glyph, // coverage mask from the mono atlas
	Glyph_Sdf, // distance field from the mono atlas
	Image, // RGBA from the color atlas
}

// The Kind each Sprite_Kind is drawn as. An array indexed by an enum must name
// every value of that enum, so a Sprite_Kind added later cannot be left without
// its Kind.
@(private, rodata)
sprite_kinds := [Sprite_Kind]Kind {
	.Glyph     = .Glyph,
	.Glyph_Sdf = .Glyph_Sdf,
	.Image     = .Image,
}

// The distance a Glyph_Sdf field spans on each side of the outline, in texels
// of the atlas: the outline is 128, and each texel outward subtracts
// 128 / SDF_RANGE_TEXELS, each texel inward adds it, clamped to 0 and 255. The
// rasterizer that writes the field and the shader that reads it (param.x) both
// follow this one value.
SDF_RANGE_TEXELS :: 4

// An atlas sprite: uv is u0, v0, u1, v1 on atlas page `page`. A Glyph_Sdf
// carries SDF_RANGE_TEXELS in param.x, which the shader needs to turn the field
// into coverage.
sprite_instance :: proc(r: Rect, uv: [4]f32, page: Page_Index, tint: Color, kind: Sprite_Kind) -> Instance {
	inst := Instance{kind = sprite_kinds[kind], rect = {r.min.x, r.min.y, r.max.x, r.max.y}, data = uv, color = tint, page = page}
	if kind == .Glyph_Sdf {inst.param.x = SDF_RANGE_TEXELS}
	return inst
}

// ---------------------------------------------------------------------------
// Crossing between logical and target pixels. These are the only procedures
// that turn one into the other.
// ---------------------------------------------------------------------------

// Logical pixels to target pixels: p * scale, where `scale` is the window's
// (1, 1.25, 1.5, 2, ...). The result is not snapped to whole pixels.
to_target :: proc(p: Logical, scale: f32) -> [2]f32 {
	return cast([2]f32)p * scale
}

rect_to_target :: proc(r: Logical_Rect, scale: f32) -> Rect {
	return {to_target(r.min, scale), to_target(r.max, scale)}
}

// Target pixels to logical pixels: p / scale. The platform layer calls it
// where an OS reports physical pixels (pointer positions and client sizes on
// Windows).
to_logical :: proc(p: [2]f32, scale: f32) -> Logical {
	return Logical(p / scale)
}

// ---------------------------------------------------------------------------
// Geometry and color helpers. The rect helpers are generic over the corner
// type: each serves Rect and Logical_Rect, and none can hand back the other.
// ---------------------------------------------------------------------------

rect_size :: proc(r: Rect_Of($Point)) -> Point {
	return r.max - r.min
}

// Half-open: min is inside, max is not, so rectangles that share an edge never
// both contain a point on it.
rect_contains :: proc(r: Rect_Of($Point), p: Point) -> bool {
	return p.x >= r.min.x && p.y >= r.min.y && p.x < r.max.x && p.y < r.max.y
}

// An empty result has min >= max on some axis.
rect_intersect :: proc(a: Rect_Of($Point), b: Rect_Of(Point)) -> Rect_Of(Point) {
	return {
		min = {max(a.min.x, b.min.x), max(a.min.y, b.min.y)},
		max = {min(a.max.x, b.max.x), min(a.max.y, b.max.y)},
	}
}

rect_offset :: proc(r: Rect_Of($Point), d: Point) -> Rect_Of(Point) {
	return {r.min + d, r.max + d}
}

// 0xRRGGBBAA, the way theme files write colors.
hex :: proc(rgba: u32) -> Color {
	return {u8(rgba >> 24), u8(rgba >> 16), u8(rgba >> 8), u8(rgba)}
}

// Component-wise interpolation in sRGB space, the space the renderer blends in.
// t is clamped to [0, 1]; each component rounds to the nearest value.
color_lerp :: proc(a, b: Color, t: f32) -> Color {
	amount := clamp(t, 0, 1)
	out: Color
	for i in 0 ..< 4 {
		out[i] = u8(f32(a[i]) + (f32(b[i]) - f32(a[i])) * amount + 0.5)
	}
	return out
}
