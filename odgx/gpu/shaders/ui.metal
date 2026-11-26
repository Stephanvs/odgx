// The Odgx UI shader for Metal (MSL 2.4). The contract it implements is the
// header comment of gpu/gpu.odin, and it follows ui.hlsl function by function.
// Compile it on macOS with
//   odin run tools/task -collection:odgx=. -- shaders
// which writes ui.metallib beside it and records this file's hash in ui_metal.hash.
//
// Units. Every position the fragment shader sees is in target pixels, with the
// center of pixel (x, y) at (x + 0.5, y + 0.5), as in Direct3D.
//
// Color. Instances carry sRGB-encoded straight alpha. The shader premultiplies
// and outputs premultiplied color for the blend ONE, ONE_MINUS_SOURCE_ALPHA into
// a UNORM target, so blending happens in sRGB space. Color atlas texels are
// premultiplied RGBA8.
//
// Precision. Direct3D 11 fixes what Metal leaves to the GPU: the rasterizer
// puts each corner on a grid of 1/256 pixel, a pixel's uv comes from the plane
// through the corners evaluated from the target's origin in f32 (as WARP does),
// and the sampler truncates each bilinear weight to 8 bits.
// gpu.reference_render follows these rules, and a distance-field edge drawn
// near one texel per pixel moves by up to 8 of 255 without them. So this
// shader applies them itself: snap_to_grid and uv_plane in the vertex stage,
// and sample_bilinear in place of a sampler. Metal then draws what Direct3D
// draws, not only something near it.

#include <metal_stdlib>
using namespace metal;

#define KIND_RECT      0
#define KIND_SHADOW    1
#define KIND_GLYPH     2
#define KIND_GLYPH_SDF 3
#define KIND_IMAGE     4
#define KIND_LINE      5

#define FLAG_BORDER_TOP    1
#define FLAG_BORDER_RIGHT  2
#define FLAG_BORDER_BOTTOM 4
#define FLAG_BORDER_LEFT   8
#define FLAG_PIXEL_SNAP    16
#define FLAG_BORDER_SIDES  15

// draw.Instance, 64 bytes. The u16 and u8 fields are read as packed words.
struct Instance {
	float4 rect;
	float4 data;
	uint   color;
	uint   color2;
	float2 param;
	uint   clip_xform;      // clip in bits 0..15, xform in bits 16..31
	uint   page_kind_flags; // page in bits 0..15, kind in 16..23, flags in 24..31
	uint2  pad;
};
static_assert(sizeof(Instance) == 64, "draw.Instance is 64 bytes");

// draw.Xform, 12 bytes: the offset is packed, so it does not move to 8.
struct Xform {
	float         scale;
	packed_float2 offset;
};
static_assert(sizeof(Xform) == 12, "draw.Xform is 12 bytes");

// Draw_Constants of gpu/metal_darwin.odin, set before each instanced draw.
struct Draw {
	float2 target_size;
	uint   first_instance;
	uint   retained;            // a Cmd_Retained: retained_clip_xform replaces each instance's indices
	uint   retained_clip_xform; // clip in bits 0..15, xform in bits 16..31
	float  retained_opacity;    // a Cmd_Retained: fades each instance as draw.fade does
	uint2  draw_pad;
};

// DirectWrite's alpha correction for gamma 1.8 and grayscale enhanced contrast
// 1.0, as ui.hlsl applies it.
constant float4 GLYPH_GAMMA_RATIOS = float4(0.1480544, -0.8945945, 1.4759080, -0.3246682);
constant float  GLYPH_ENHANCED_CONTRAST = 1.0;

// The grid Direct3D 11 rasterizes on, and the steps of its filter weights.
constant float SUBPIXEL_STEPS = 256;
constant float SUBTEXEL_STEPS = 256;

struct Varyings {
	float4 position [[position]];
	float4 uv_plane [[flat]]; // the uv at the target's origin, then its change per target pixel
	float4 color  [[flat]]; // premultiplied fill or tint
	float4 color2 [[flat]]; // premultiplied border color
	float4 bounds [[flat]]; // x0, y0, x1, y1 in target pixels. Line: the ends.
	float4 radii  [[flat]]; // top left, top right, bottom right, bottom left
	float4 border [[flat]]; // top, right, bottom, left widths
	float4 param  [[flat]]; // Rect: edge softness. Shadow: sigma. Line: half width. Glyph_Sdf: texel range.
	uint2  kind_page [[flat]];
	float4 clip   [[flat]]; // Line: the clip, tested per pixel
};

float4 premultiplied(uint packed) {
	float4 c = float4(float(packed & 0xff), float((packed >> 8) & 0xff), float((packed >> 16) & 0xff), float(packed >> 24)) / 255.0;
	return float4(c.rgb * c.a, c.a);
}

// draw.fade on one packed color: the alpha byte times opacity, truncated.
uint faded(uint packed, float opacity) {
	return (packed & 0x00ffffff) | (uint(float(packed >> 24) * opacity) << 24);
}

// Clip space for a point in target pixels, where y points up.
float2 to_clip(float2 p, float2 size) {
	return p / size * float2(2, -2) + float2(-1, 1);
}

// Where Direct3D's rasterizer puts the point p: into clip space, back through
// the viewport transform, then onto the 1/256 pixel grid, a half to the even
// step. Each step in f32, as gpu.reference_render's `rasterized` does.
float2 snap_to_grid(float2 p, float2 size) {
	float2 window = to_clip(p, size) * (float2(1, -1) * size * 0.5) + size * 0.5;
	return rint(window * SUBPIXEL_STEPS) / SUBPIXEL_STEPS;
}

vertex Varyings vs_main(
	uint vertex_id [[vertex_id]],
	uint instance_id [[instance_id]],
	const device Instance* instances [[buffer(0)]],
	const device float4* clips [[buffer(1)]],
	const device Xform* xforms [[buffer(2)]],
	constant Draw& draw [[buffer(3)]]
) {
	Instance inst = instances[draw.first_instance + instance_id];
	uint  kind  = (inst.page_kind_flags >> 16) & 0xff;
	uint  flags = inst.page_kind_flags >> 24;
	uint  clip_xform = draw.retained != 0 ? draw.retained_clip_xform : inst.clip_xform;
	if (draw.retained != 0) {
		inst.color  = faded(inst.color, draw.retained_opacity);
		inst.color2 = faded(inst.color2, draw.retained_opacity);
	}
	Xform  xf   = xforms[clip_xform >> 16];
	float4 clip = clips[clip_xform & 0xffff];
	float2 offset = float2(xf.offset);

	float4 bounds = float4(inst.rect.xy * xf.scale + offset, inst.rect.zw * xf.scale + offset);
	if ((flags & FLAG_PIXEL_SNAP) != 0 && kind != KIND_LINE) {
		// rint rounds a half to the even neighbor, as HLSL's round does.
		bounds = rint(bounds);
	}

	float4 radii  = inst.data * xf.scale;
	float4 border = 0;
	float4 param  = 0;
	float  grow   = 0;
	if (kind == KIND_RECT) {
		uint sides = flags & FLAG_BORDER_SIDES;
		if (sides == 0) {
			sides = FLAG_BORDER_SIDES;
		}
		float width = inst.param.x * xf.scale;
		border = width * float4(float((sides & FLAG_BORDER_TOP) != 0), float((sides & FLAG_BORDER_RIGHT) != 0),
		                        float((sides & FLAG_BORDER_BOTTOM) != 0), float((sides & FLAG_BORDER_LEFT) != 0));
		param.x = max(inst.param.y, 0.0) + 1;
		grow = param.x;
	} else if (kind == KIND_GLYPH_SDF) {
		param.x = inst.param.x;
	} else if (kind == KIND_SHADOW) {
		float sigma  = max(inst.param.x * xf.scale, 0.0);
		float spread = inst.param.y * xf.scale;
		bounds += float4(-spread, -spread, spread, spread);
		radii = max(radii + spread * float4(radii > 0), 0.0);
		param.x = sigma;
		grow = 3 * sigma + 1;
	}

	float2 corner = float2(float(vertex_id & 1), float(vertex_id >> 1));
	float2 p;
	float4 quad = bounds + float4(-grow, -grow, grow, grow);
	quad = float4(max(quad.xy, clip.xy), min(quad.zw, clip.zw));
	if (kind == KIND_LINE) {
		// Not axis-aligned, so not clamped to the clip: the fragment shader tests it.
		param.x = 0.5 * max(inst.param.x, 0.0);
		float reach = param.x + 0.5;
		float2 segment = bounds.zw - bounds.xy;
		float  len = length(segment);
		float2 dir = len > 0 ? segment / len : float2(1, 0);
		float2 normal = float2(-dir.y, dir.x);
		p = mix(bounds.xy - dir * reach, bounds.zw + dir * reach, corner.x) + normal * mix(-reach, reach, corner.y);
	} else {
		p = mix(quad.xy, max(quad.zw, quad.xy), corner);
	}
	// A line's coverage is zero at the edges of its quad, so it keeps its corners.
	float2 raster = kind == KIND_LINE ? p : snap_to_grid(p, draw.target_size);

	// The uv at the quad's corners, linear across bounds, so a quad that was
	// clipped or grown keeps the mapping of the whole sprite. The corners as
	// computed carry it; the rasterizer spreads it between the snapped ones.
	float2 size = max(bounds.zw - bounds.xy, 1e-6);
	float2 uv_first = inst.data.xy + (quad.xy - bounds.xy) / size * (inst.data.zw - inst.data.xy);
	float2 uv_last = inst.data.xy + (quad.zw - bounds.xy) / size * (inst.data.zw - inst.data.xy);
	float2 raster_first = snap_to_grid(quad.xy, draw.target_size);
	float2 raster_last = snap_to_grid(quad.zw, draw.target_size);
	float2 slope = (uv_last - uv_first) / max(raster_last - raster_first, 1e-6);

	Varyings o;
	o.position  = float4(to_clip(raster, draw.target_size), 0, 1);
	o.uv_plane  = float4(uv_first - slope * raster_first, slope);
	o.color     = premultiplied(inst.color);
	o.color2    = premultiplied(inst.color2);
	o.bounds    = bounds;
	o.radii     = radii;
	o.border    = border;
	o.param     = param;
	o.kind_page = uint2(kind, inst.page_kind_flags & 0xffff);
	o.clip      = clip;
	return o;
}

// The radius of the corner whose quadrant p falls in, p relative to the center.
float pick_corner(float2 p, float4 radii) {
	return p.x < 0 ? (p.y < 0 ? radii.x : radii.w) : (p.y < 0 ? radii.y : radii.z);
}

// Signed distance from p to a rounded box: negative inside.
float rounded_box_distance(float2 p, float4 box, float4 radii) {
	float2 half_size = 0.5 * (box.zw - box.xy);
	float2 q = p - 0.5 * (box.xy + box.zw);
	float r = min(pick_corner(q, radii), min(half_size.x, half_size.y));
	float2 d = abs(q) - half_size + r;
	return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
}

float4 shade_rect(Varyings v) {
	float2 p = v.position.xy;
	float aa = v.param.x;
	float outer = saturate(0.5 - rounded_box_distance(p, v.bounds, v.radii) / aa);
	if (all(v.border == 0)) {
		return v.color * outer;
	}
	// border is top, right, bottom, left; each inner corner shrinks by its wider side.
	float4 inner_box = v.bounds + float4(v.border.w, v.border.x, -v.border.y, -v.border.z);
	float4 inner_radii = max(v.radii - max(v.border.wxyz, v.border.xyzw), 0.0);
	float inner = saturate(0.5 - rounded_box_distance(p, inner_box, inner_radii) / aa);
	float4 edge = v.color2 + v.color * (1 - v.color2.a);
	return mix(edge, v.color, inner) * outer;
}

// erf to within 5e-4 (Abramowitz and Stegun 7.1.27).
float erf_approx(float x) {
	float a = abs(x);
	float t = 1 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)));
	t *= t;
	return sign(x) * (1 - 1 / (t * t));
}

// Raph Levien's closed form for a Gaussian-blurred rounded box, as ui.hlsl
// writes it.
float blurred_box_coverage(float2 p, float4 box, float4 radii, float sigma) {
	float2 size = box.zw - box.xy;
	float2 q = p - 0.5 * (box.xy + box.zw);
	float r = pick_corner(q, radii);
	float s = max(sigma, 1e-4) * 1.4142136;
	float min_edge = min(size.x, size.y);
	float r_max = 0.5 * min_edge;
	float r0 = min(sqrt(r * r + 1.3225 * s * s), r_max);
	float r1 = min(sqrt(r * r + 4 * s * s), r_max);
	float exponent = 2 * r1 / max(r0, 1e-4);
	float2 half_size_over_s = 0.5 * size / s;
	float2 pull = exp(-half_size_over_s * half_size_over_s);
	float delta = 1.25 * s * (pull.x - pull.y);
	size += float2(min(delta, 0.0), -max(delta, 0.0));
	float2 inside = abs(q) - (0.5 * size - r1);
	float2 outside = max(inside, 0.0);
	float d_pos = pow(pow(outside.x, exponent) + pow(outside.y, exponent), 1 / exponent);
	float d_neg = min(max(inside.x, inside.y), 0.0);
	float d = d_pos + d_neg - r1;
	float far = 0.5 * erf_approx(0.5 * (max(size.x, size.y) - 0.5 * r) / s);
	return far * (erf_approx((min_edge + d) / s) - erf_approx(d / s));
}

float4 shade_shadow(Varyings v) {
	return v.color * saturate(blurred_box_coverage(v.position.xy, v.bounds, v.radii, v.param.x));
}

float glyph_alpha(float coverage, float3 tint) {
	float brightness = dot(tint, float3(0.30, 0.59, 0.11));
	float contrast = GLYPH_ENHANCED_CONTRAST * saturate(4 * (0.75 - brightness));
	float a = coverage * (contrast + 1) / (coverage * contrast + 1);
	float4 g = GLYPH_GAMMA_RATIOS;
	float correction = (g.x * brightness + g.y) * a + (g.z * brightness + g.w);
	return saturate(a + a * (1 - a) * correction);
}

// Bilinear filtering with clamped addressing on one page, each weight
// truncated to SUBTEXEL_STEPS, as a Direct3D 11 sampler filters.
float4 sample_bilinear(texture2d_array<float> atlas, float2 uv, uint page) {
	float2 size = float2(atlas.get_width(), atlas.get_height());
	float2 t = uv * size - 0.5;
	float2 base = floor(t);
	float2 f = floor((t - base) * SUBTEXEL_STEPS) / SUBTEXEL_STEPS;
	int2 last = int2(size) - 1;
	int2 at = int2(base);
	float4 top_left     = atlas.read(uint2(clamp(at, int2(0), last)), page);
	float4 top_right    = atlas.read(uint2(clamp(at + int2(1, 0), int2(0), last)), page);
	float4 bottom_left  = atlas.read(uint2(clamp(at + int2(0, 1), int2(0), last)), page);
	float4 bottom_right = atlas.read(uint2(clamp(at + int2(1, 1), int2(0), last)), page);
	float4 top = top_left * (1 - f.x) + top_right * f.x;
	float4 bottom = bottom_left * (1 - f.x) + bottom_right * f.x;
	return top * (1 - f.y) + bottom * f.y;
}

// The uv at the pixel center p.
float2 uv_at(Varyings v) {
	return v.uv_plane.xy + v.uv_plane.zw * v.position.xy;
}

float4 shade_glyph(Varyings v, texture2d_array<float> mono_atlas) {
	float coverage = sample_bilinear(mono_atlas, uv_at(v), v.kind_page.y).r;
	float3 tint = v.color.a > 0 ? v.color.rgb / v.color.a : float3(0);
	return v.color * glyph_alpha(coverage, tint);
}

// The field is 128 / 255 on the outline and changes by 128 / 255 every
// param.x texels, rising inward. The uv plane's slope gives the texels one
// target pixel spans, as fwidth(uv) does in ui.hlsl, so the edge is one target
// pixel wide at every scale.
float4 shade_glyph_sdf(Varyings v, texture2d_array<float> mono_atlas) {
	float field = sample_bilinear(mono_atlas, uv_at(v), v.kind_page.y).r;
	float texels = (field * 255 - 128) * v.param.x / 128;
	float2 texels_per_px = abs(v.uv_plane.zw) * float2(mono_atlas.get_width(), mono_atlas.get_height());
	float d = texels / max(0.5 * (texels_per_px.x + texels_per_px.y), 1e-6);
	return v.color * smoothstep(-0.5, 0.5, d);
}

float4 shade_image(Varyings v, texture2d_array<float> color_atlas) {
	return sample_bilinear(color_atlas, uv_at(v), v.kind_page.y) * v.color;
}

// A capsule: coverage falls from 1 to 0 over the pixel around the distance
// half width from the segment, so the width is the same at every angle.
float4 shade_line(Varyings v) {
	float2 p = v.position.xy;
	if (any(p < v.clip.xy) || any(p >= v.clip.zw)) {
		discard_fragment();
		return 0;
	}
	float2 a = v.bounds.xy;
	float2 segment = v.bounds.zw - a;
	float t = saturate(dot(p - a, segment) / max(dot(segment, segment), 1e-12));
	float d = length(p - a - segment * t);
	return v.color * saturate(v.param.x + 0.5 - d);
}

fragment float4 ps_main(
	Varyings v [[stage_in]],
	texture2d_array<float> mono_atlas [[texture(0)]],
	texture2d_array<float> color_atlas [[texture(1)]]
) {
	switch (v.kind_page.x) {
	case KIND_RECT:      return shade_rect(v);
	case KIND_SHADOW:    return shade_shadow(v);
	case KIND_GLYPH:     return shade_glyph(v, mono_atlas);
	case KIND_GLYPH_SDF: return shade_glyph_sdf(v, mono_atlas);
	case KIND_IMAGE:     return shade_image(v, color_atlas);
	case KIND_LINE:      return shade_line(v);
	default:             return 0;
	}
}
