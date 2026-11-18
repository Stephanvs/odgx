package gpu

import "core:image"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "trellis:draw"

// The shader contract in plain Odin.
//
// reference_render draws a draw.List on the CPU, pixel by pixel, with the
// formulas listed at the top of gpu.odin, reading the same Instance fields the
// shaders read. It is the fourth implementation of that contract, and the only
// one that is not a shader.
//
// What it is for:
//   drift    The three shader files are written by hand, in three languages.
//            A golden image per backend shows that a backend still draws what
//            it drew before. It cannot show that the three agree, or which one
//            is wrong when they do not. So tests/gpu renders each test list
//            twice, with capture_list and with reference_render, and compares
//            the two within the golden tolerance (2 per channel). Every
//            backend is then measured against this one description.
//   no GPU   A PNG of any headless frame on a machine with no GPU and no
//            software adapter: uitest.last_draw, reference_render, and
//            core:image/png.
//
// What it is not: fast, or part of anything that ships. It visits every pixel
// inside every instance's bounds.
//
// The rules it shares with the backends: instances in list order; clips and
// transforms looked up by index; Pixel_Snap as the vertex stage does it; quad
// corners on the rasterizer's subpixel grid; atlas pages read from the list's
// uploads; coverage, distance, and blending computed in f32; premultiplied
// source-over in sRGB-encoded space; the result stored as 8 bits per channel.

// Draws `list` and returns RGBA8 pixels of list.size_px, laid out like the
// result of `capture`. The list must be self-contained, as for capture_list:
// every atlas page it samples is in its uploads (uitest.last_draw provides
// that), and the pages have the default sizes of Device_Desc. `store` supplies
// the instances of the retained layers the list draws, as a retained_sync just
// before the draw would leave their buffers. A Cmd_Retained whose layer is gone
// draws nothing, and so does every Cmd_Retained when `store` is nil.
reference_render :: proc(list: ^draw.List, store: ^draw.Retained_Store, allocator := context.allocator) -> (image.Image, Error) {
	if list.size_px.x <= 0 || list.size_px.y <= 0 {return {}, .Surface_Failed}
	atlases, atlas_err := reference_atlases(list, allocator)
	defer reference_atlases_destroy(&atlases, allocator)
	if atlas_err != .None {return {}, atlas_err}

	width, height := int(list.size_px.x), int(list.size_px.y)
	pixels, pixels_err := make([dynamic]u8, width * height * 4, allocator)
	if pixels_err != nil {return {}, .Out_Of_Memory}
	clear := premultiplied(list.clear)
	for i := 0; i < len(pixels); i += 4 {
		for c in 0 ..< 4 {pixels[i + c] = unorm8(clear[c])}
	}

	target := Target_Pixels{pixels[:], width, height}
	for cmd in list.cmds {
		switch run in cmd {
		case draw.Cmd_Instances:
			first := min(int(run.first), len(list.instances))
			last := min(first + int(run.count), len(list.instances))
			for inst in list.instances[first:last] {draw_instance(target, list, &atlases, inst)}
		case draw.Cmd_Retained:
			// The store's CPU copy is what a synced layer buffer holds.
			layer := draw.retained_layer(store, run.layer) if store != nil else nil
			if layer == nil {continue}
			first := min(int(run.first), len(layer.instances))
			last := min(first + int(run.count), len(layer.instances))
			for inst in layer.instances[first:last] {
				placed := draw.fade(inst, run.opacity)
				placed.clip, placed.xform = run.clip, run.xform
				draw_instance(target, list, &atlases, placed)
			}
		}
	}
	return image.Image{width = width, height = height, channels = 4, depth = 8, pixels = pixels}, .None
}

@(private = "file")
Target_Pixels :: struct {
	pixels:        []u8, // RGBA8, rows top to bottom
	width, height: int,
}

// Shades every pixel the instance's quad covers and blends it into the target.
@(private = "file")
draw_instance :: proc(target: Target_Pixels, list: ^draw.List, atlases: ^Reference_Atlases, inst: draw.Instance) {
	shade := SHADERS[inst.kind]
	v := vertex(list, inst)
	x0, x1 := covered_pixels(v.raster.x, v.raster.z, target.width)
	y0, y1 := covered_pixels(v.raster.y, v.raster.w, target.height)
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			blend(target.pixels[(y * target.width + x) * 4:][:4], shade(&v, atlases, {f32(x), f32(y)} + 0.5))
		}
	}
}

// What the vertex stage hands the pixel stage for one instance, as in ui.hlsl.
// Every position is in target pixels.
@(private = "file")
Varyings :: struct {
	quad:   [4]f32, // the quad the vertex stage emits: x0, y0, x1, y1
	raster: [4]f32, // the quad as the rasterizer covers it: corners on its subpixel grid
	bounds: [4]f32, // x0, y0, x1, y1. Line: the ends.
	radii:  [4]f32, // top left, top right, bottom right, bottom left
	border: [4]f32, // top, right, bottom, left widths
	param:  f32, // Rect: edge softness. Shadow: sigma. Line: half width. Glyph_Sdf: texel range.
	uv:     [4]f32, // u0, v0, u1, v1 at the corners of quad
	color:  [4]f32, // premultiplied fill or tint
	color2: [4]f32, // premultiplied border color
	page:   int,
}

@(private = "file")
Shader :: #type proc(v: ^Varyings, atlases: ^Reference_Atlases, p: [2]f32) -> [4]f32

// What each kind draws.
@(private = "file", rodata)
SHADERS := [draw.Kind]Shader {
	.Rect      = shade_rect,
	.Shadow    = shade_shadow,
	.Glyph     = shade_glyph,
	.Glyph_Sdf = shade_glyph_sdf,
	.Image     = shade_image,
	.Line      = shade_line,
}

@(private = "file")
BORDER_SIDES :: draw.Instance_Flags{.Border_Top, .Border_Right, .Border_Bottom, .Border_Left}

@(private = "file")
vertex :: proc(list: ^draw.List, inst: draw.Instance) -> Varyings {
	xf := list.xforms[inst.xform]
	clip := list.clips[inst.clip]
	v := Varyings {
		bounds = {inst.rect.x, inst.rect.y, inst.rect.z, inst.rect.w} * xf.scale + {xf.offset.x, xf.offset.y, xf.offset.x, xf.offset.y},
		radii  = inst.data * xf.scale,
		color  = premultiplied(inst.color),
		color2 = premultiplied(inst.color2),
		page   = int(inst.page),
	}
	if .Pixel_Snap in inst.flags && inst.kind != .Line {
		for &edge in v.bounds {edge = round_half_even(edge)}
	}

	grow: f32
	switch inst.kind {
	case .Rect:
		sides := inst.flags & BORDER_SIDES
		if sides == {} {sides = BORDER_SIDES}
		width := inst.param.x * xf.scale
		for side, i in ([4]draw.Instance_Flag{.Border_Top, .Border_Right, .Border_Bottom, .Border_Left}) {
			if side in sides {v.border[i] = width}
		}
		v.param = max(inst.param.y, 0) + 1
		grow = v.param
	case .Shadow:
		sigma := max(inst.param.x * xf.scale, 0)
		spread := inst.param.y * xf.scale
		v.bounds += {-spread, -spread, spread, spread}
		for &radius in v.radii {radius = max(radius + spread if radius > 0 else radius, 0)}
		v.param = sigma
		grow = 3 * sigma + 1
	case .Line:
		v.param = 0.5 * max(inst.param.x, 0)
	case .Glyph_Sdf:
		v.param = inst.param.x
	case .Glyph, .Image:
	}

	quad := v.bounds + {-grow, -grow, grow, grow}
	if inst.kind == .Line {
		// The backend covers an oriented quad and discards outside the clip.
		// Every pixel of the capsule's bounding box outside that quad has zero
		// coverage, so the box cut by the clip shades the same pixels.
		reach := v.param + 0.5
		quad = {min(v.bounds.x, v.bounds.z) - reach, min(v.bounds.y, v.bounds.w) - reach, max(v.bounds.x, v.bounds.z) + reach, max(v.bounds.y, v.bounds.w) + reach}
	}
	v.quad = {max(quad.x, clip.min.x), max(quad.y, clip.min.y), min(quad.z, clip.max.x), min(quad.w, clip.max.y)}
	// The uv at each corner of the quad, linear across bounds, so a quad that
	// was clipped or grown keeps the mapping of the whole sprite.
	size := [2]f32{max(v.bounds.z - v.bounds.x, 1e-6), max(v.bounds.w - v.bounds.y, 1e-6)}
	uv0, uv1 := [2]f32{inst.data.x, inst.data.y}, [2]f32{inst.data.z, inst.data.w}
	first := uv0 + ([2]f32{v.quad.x, v.quad.y} - {v.bounds.x, v.bounds.y}) / size * (uv1 - uv0)
	last := uv0 + ([2]f32{v.quad.z, v.quad.w} - {v.bounds.x, v.bounds.y}) / size * (uv1 - uv0)
	v.uv = {first.x, first.y, last.x, last.y}
	// A Line's pixels are tested against the exact clip, and its coverage is
	// already zero at the edges of its quad, so the grid moves none of them.
	v.raster = v.quad
	if inst.kind != .Line {
		target := [2]f32{f32(list.size_px.x), f32(list.size_px.y)}
		for &edge, i in v.raster {edge = rasterized(edge, target[i % 2], i % 2 == 1)}
	}
	return v
}

// Direct3D 11 rasterizes vertex positions converted to fixed point with
// D3D11_SUBPIXEL_FRACTIONAL_BIT_COUNT fractional bits, which is 8.
@(private = "file")
SUBPIXEL_STEPS :: 256

// Where the rasterizer puts a corner coordinate that the vertex stage computed
// at `edge` target pixels: into clip space as ui.hlsl writes it, where y
// points up, back through the viewport transform, both in f32, then onto the
// subpixel grid, half to even. The round trip moves a coordinate by up to
// 1/100 of a grid step, which decides an edge that lies almost halfway.
@(private = "file")
rasterized :: proc(edge, size: f32, y: bool) -> f32 {
	sign: f32 = -1 if y else 1
	clip_space := edge / size * (2 * sign) - sign
	window := clip_space * (sign * size * 0.5) + size * 0.5
	return round_half_even(window * SUBPIXEL_STEPS) / SUBPIXEL_STEPS
}

// The pixels [first, last) whose centers lie in [lo, hi): the top-left fill
// rule of the rasterizer, for an axis-aligned quad.
@(private = "file")
covered_pixels :: proc(lo, hi: f32, size: int) -> (first, last: int) {
	return clamp(int(math.ceil(lo - 0.5)), 0, size), clamp(int(math.ceil(hi - 0.5)), 0, size)
}

// HLSL round() compiles to round_ne: halfway cases go to the even neighbor.
@(private = "file")
round_half_even :: proc(x: f32) -> f32 {
	r := math.floor(x + 0.5)
	if r - x == 0.5 && math.mod(r, 2) != 0 {r -= 1}
	return r
}

@(private = "file")
premultiplied :: proc(color: draw.Color) -> [4]f32 {
	c := [4]f32{f32(color.r), f32(color.g), f32(color.b), f32(color.a)} / 255
	return {c.r * c.a, c.g * c.a, c.b * c.a, c.a}
}

// The UNORM conversion of Direct3D: clamp, scale, add one half, truncate.
@(private = "file")
unorm8 :: proc(x: f32) -> u8 {
	return u8(clamp(x, 0, 1) * 255 + 0.5)
}

// Blend ONE, INV_SRC_ALPHA into an 8-bit target, on every channel.
@(private = "file")
blend :: proc(dst: []u8, src: [4]f32) {
	source := [4]f32{clamp(src.r, 0, 1), clamp(src.g, 0, 1), clamp(src.b, 0, 1), clamp(src.a, 0, 1)}
	for c in 0 ..< 4 {dst[c] = unorm8(source[c] + f32(dst[c]) / 255 * (1 - source.a))}
}

@(private = "file")
saturate :: proc(x: f32) -> f32 {
	return clamp(x, 0, 1)
}

// The radius of the corner whose quadrant q falls in, q relative to the center.
@(private = "file")
pick_corner :: proc(q: [2]f32, radii: [4]f32) -> f32 {
	if q.x < 0 {return radii[0] if q.y < 0 else radii[3]}
	return radii[1] if q.y < 0 else radii[2]
}

// Signed distance from p to a rounded box: negative inside.
@(private = "file")
rounded_box_distance :: proc(p: [2]f32, box, radii: [4]f32) -> f32 {
	half_size := 0.5 * ([2]f32{box.z, box.w} - {box.x, box.y})
	q := p - 0.5 * ([2]f32{box.x, box.y} + {box.z, box.w})
	r := min(pick_corner(q, radii), min(half_size.x, half_size.y))
	d := [2]f32{abs(q.x), abs(q.y)} - half_size + r
	return math.sqrt(max(d.x, 0) * max(d.x, 0) + max(d.y, 0) * max(d.y, 0)) + min(max(d.x, d.y), 0) - r
}

@(private = "file")
shade_rect :: proc(v: ^Varyings, _: ^Reference_Atlases, p: [2]f32) -> [4]f32 {
	aa := v.param
	outer := saturate(0.5 - rounded_box_distance(p, v.bounds, v.radii) / aa)
	if v.border == {} {return v.color * outer}
	// border is top, right, bottom, left; each inner corner shrinks by its wider side.
	inner_box := v.bounds + {v.border[3], v.border[0], -v.border[1], -v.border[2]}
	wider := [4]f32{max(v.border[3], v.border[0]), max(v.border[0], v.border[1]), max(v.border[1], v.border[2]), max(v.border[2], v.border[3])}
	inner_radii := v.radii - wider
	for &radius in inner_radii {radius = max(radius, 0)}
	inner := saturate(0.5 - rounded_box_distance(p, inner_box, inner_radii) / aa)
	edge := v.color2 + v.color * (1 - v.color2.a)
	return (edge + (v.color - edge) * inner) * outer
}

// erf to within 5e-4 (Abramowitz and Stegun 7.1.27).
@(private = "file")
erf_approx :: proc(x: f32) -> f32 {
	a := abs(x)
	t := 1 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)))
	t *= t
	sign: f32 = 1 if x > 0 else -1 if x < 0 else 0
	return sign * (1 - 1 / (t * t))
}

// Raph Levien's closed form for a Gaussian-blurred rounded box, as ui.hlsl
// writes it: the corner becomes a superellipse that grows with the blur, and
// the long ends of a box much thinner than its blur are pulled in.
@(private = "file")
blurred_box_coverage :: proc(p: [2]f32, box, radii: [4]f32, sigma: f32) -> f32 {
	size := [2]f32{box.z, box.w} - {box.x, box.y}
	q := p - 0.5 * ([2]f32{box.x, box.y} + {box.z, box.w})
	r := pick_corner(q, radii)
	s := max(sigma, 1e-4) * 1.4142136
	min_edge := min(size.x, size.y)
	r_max := 0.5 * min_edge
	r0 := min(math.sqrt(r * r + 1.3225 * s * s), r_max)
	r1 := min(math.sqrt(r * r + 4 * s * s), r_max)
	exponent := 2 * r1 / max(r0, 1e-4)
	half_size_over_s := 0.5 * size / s
	pull := [2]f32{math.exp(-half_size_over_s.x * half_size_over_s.x), math.exp(-half_size_over_s.y * half_size_over_s.y)}
	delta := 1.25 * s * (pull.x - pull.y)
	size += {min(delta, 0), -max(delta, 0)}
	inside := [2]f32{abs(q.x), abs(q.y)} - (0.5 * size - r1)
	outside := [2]f32{max(inside.x, 0), max(inside.y, 0)}
	d_pos := math.pow(math.pow(outside.x, exponent) + math.pow(outside.y, exponent), 1 / exponent)
	d_neg := min(max(inside.x, inside.y), 0)
	d := d_pos + d_neg - r1
	far := 0.5 * erf_approx(0.5 * (max(size.x, size.y) - 0.5 * r) / s)
	return far * (erf_approx((min_edge + d) / s) - erf_approx(d / s))
}

@(private = "file")
shade_shadow :: proc(v: ^Varyings, _: ^Reference_Atlases, p: [2]f32) -> [4]f32 {
	return v.color * saturate(blurred_box_coverage(p, v.bounds, v.radii, v.param))
}

// DirectWrite's alpha correction for gamma 1.8 and grayscale enhanced contrast
// 1.0, as ui.hlsl applies it.
@(private = "file")
GLYPH_GAMMA_RATIOS :: [4]f32{0.1480544, -0.8945945, 1.4759080, -0.3246682}
@(private = "file")
GLYPH_ENHANCED_CONTRAST :: 1.0

@(private = "file")
glyph_alpha :: proc(coverage: f32, tint: [3]f32) -> f32 {
	brightness := tint.r * 0.30 + tint.g * 0.59 + tint.b * 0.11
	contrast := GLYPH_ENHANCED_CONTRAST * saturate(4 * (0.75 - brightness))
	a := coverage * (contrast + 1) / (coverage * contrast + 1)
	g := GLYPH_GAMMA_RATIOS
	correction := (g[0] * brightness + g[1]) * a + (g[2] * brightness + g[3])
	return saturate(a + a * (1 - a) * correction)
}

@(private = "file")
shade_glyph :: proc(v: ^Varyings, atlases: ^Reference_Atlases, p: [2]f32) -> [4]f32 {
	coverage := sample(&atlases[.Mono], v.page, uv_at(v, p)).r
	tint := v.color.rgb / v.color.a if v.color.a > 0 else 0
	return v.color * glyph_alpha(coverage, tint)
}

// The field is 128 / 255 on the outline and changes by 128 / 255 every
// param texels, rising inward. The backend takes the texels one target pixel
// spans from fwidth(uv), which is the slope of the interpolated uv.
@(private = "file")
shade_glyph_sdf :: proc(v: ^Varyings, atlases: ^Reference_Atlases, p: [2]f32) -> [4]f32 {
	atlas := &atlases[.Mono]
	field := sample(atlas, v.page, uv_at(v, p)).r
	texels := (field * 255 - 128) * v.param / 128
	slope := uv_slope(v)
	texels_per_px := [2]f32{abs(slope.x), abs(slope.y)} * f32(atlas.page_size)
	d := texels / max(0.5 * (texels_per_px.x + texels_per_px.y), 1e-6)
	return v.color * smoothstep(-0.5, 0.5, d)
}

// HLSL smoothstep: Hermite interpolation of x between edge0 and edge1.
@(private = "file")
smoothstep :: proc(edge0, edge1, x: f32) -> f32 {
	t := saturate((x - edge0) / (edge1 - edge0))
	return t * t * (3 - 2 * t)
}

@(private = "file")
shade_image :: proc(v: ^Varyings, atlases: ^Reference_Atlases, p: [2]f32) -> [4]f32 {
	return sample(&atlases[.Color], v.page, uv_at(v, p)) * v.color
}

// A capsule: coverage falls from 1 to 0 over the pixel around the distance
// half width from the segment, so the width is the same at every angle.
@(private = "file")
shade_line :: proc(v: ^Varyings, _: ^Reference_Atlases, p: [2]f32) -> [4]f32 {
	a := [2]f32{v.bounds.x, v.bounds.y}
	segment := [2]f32{v.bounds.z, v.bounds.w} - a
	t := saturate(linalg.dot(p - a, segment) / max(linalg.dot(segment, segment), 1e-12))
	d := linalg.length(p - a - segment * t)
	return v.color * saturate(v.param + 0.5 - d)
}

// The uv the rasterizer interpolates at p: the plane through the uv of the
// quad's corners, placed at the corners as it covers them. WARP's samples
// match that plane evaluated from the target's origin in f32. Its rounding
// grows with the distance from the origin, and where a sample lies within a
// hundredth of a filter weight step, it decides the step.
@(private = "file")
uv_at :: proc(v: ^Varyings, p: [2]f32) -> [2]f32 {
	slope := uv_slope(v)
	at_origin := [2]f32{v.uv.x, v.uv.y} - slope * {v.raster.x, v.raster.y}
	return at_origin + slope * p
}

// How far uv moves per target pixel on each axis.
@(private = "file")
uv_slope :: proc(v: ^Varyings) -> [2]f32 {
	size := [2]f32{max(v.raster.z - v.raster.x, 1e-6), max(v.raster.w - v.raster.y, 1e-6)}
	return ([2]f32{v.uv.z, v.uv.w} - {v.uv.x, v.uv.y}) / size
}

// One atlas array as uploads leave it: each page page_size texels square, and
// nil until an upload touches it. A texel no upload wrote reads as zero.
@(private = "file")
Reference_Atlas :: struct {
	page_size:   int,
	texel_bytes: int,
	pages:       [][]u8,
}

@(private = "file")
Reference_Atlases :: [draw.Atlas_Kind]Reference_Atlas

// Rebuilds the atlas pages from list.uploads, on pages of the default Device_Desc
// sizes, the ones capture_list draws with. The uploads keep the rules of `upload`.
@(private = "file")
reference_atlases :: proc(list: ^draw.List, allocator := context.allocator) -> (atlases: Reference_Atlases, err: Error) {
	for &atlas, kind in atlases {
		page_size, pages := atlas_shape(DEVICE_DEFAULTS, kind)
		alloc_err: mem.Allocator_Error
		atlas.page_size, atlas.texel_bytes = int(page_size), ATLAS_TEXEL_BYTES[kind]
		atlas.pages, alloc_err = make([][]u8, pages, allocator)
		if alloc_err != nil {return atlases, .Out_Of_Memory}
	}
	for u in list.uploads {
		check_upload(DEVICE_DEFAULTS, u)
		atlas := &atlases[u.atlas]
		x, y, w, h := int(u.rect.x), int(u.rect.y), int(u.rect.z), int(u.rect.w)
		if w == 0 || h == 0 {continue}
		page := &atlas.pages[u.page]
		if page^ == nil {
			alloc_err: mem.Allocator_Error
			page^, alloc_err = make([]u8, atlas.page_size * atlas.page_size * atlas.texel_bytes, allocator)
			if alloc_err != nil {return atlases, .Out_Of_Memory}
		}
		row_bytes := w * atlas.texel_bytes
		for row in 0 ..< h {
			copy(page[((y + row) * atlas.page_size + x) * atlas.texel_bytes:][:row_bytes], u.pixels[row * u.stride:][:row_bytes])
		}
	}
	return atlases, .None
}

@(private = "file")
reference_atlases_destroy :: proc(atlases: ^Reference_Atlases, allocator := context.allocator) {
	for &atlas in atlases {
		for page in atlas.pages {delete(page, allocator)}
		delete(atlas.pages, allocator)
	}
}

// The steps of a filter weight between two texels. A Direct3D 11 sampler
// truncates each weight to D3D11_SUBTEXEL_FRACTIONAL_BIT_COUNT bits, which is 8.
@(private = "file")
SUBTEXEL_STEPS :: 256

// Bilinear filtering with clamped addressing on one page, as the backend's
// sampler does, weights truncated to SUBTEXEL_STEPS. Mono texels read into .r.
// The truncation matters for distance fields: drawn near one texel per pixel,
// a field 1/1000 off moves an edge pixel by about 3 of 255.
@(private = "file")
sample :: proc(atlas: ^Reference_Atlas, page: int, uv: [2]f32) -> [4]f32 {
	if page >= len(atlas.pages) || atlas.pages[page] == nil {return 0}
	texels := atlas.pages[page]
	t := uv * f32(atlas.page_size) - 0.5
	base := [2]f32{math.floor(t.x), math.floor(t.y)}
	f := t - base
	f = {math.floor(f.x * SUBTEXEL_STEPS), math.floor(f.y * SUBTEXEL_STEPS)} / SUBTEXEL_STEPS
	fetch :: proc(atlas: ^Reference_Atlas, texels: []u8, x, y: int) -> [4]f32 {
		last := atlas.page_size - 1
		at := (clamp(y, 0, last) * atlas.page_size + clamp(x, 0, last)) * atlas.texel_bytes
		out: [4]f32
		for c in 0 ..< atlas.texel_bytes {out[c] = f32(texels[at + c]) / 255}
		return out
	}
	x, y := int(base.x), int(base.y)
	top := fetch(atlas, texels, x, y) * (1 - f.x) + fetch(atlas, texels, x + 1, y) * f.x
	bottom := fetch(atlas, texels, x, y + 1) * (1 - f.x) + fetch(atlas, texels, x + 1, y + 1) * f.x
	return top * (1 - f.y) + bottom * f.y
}
