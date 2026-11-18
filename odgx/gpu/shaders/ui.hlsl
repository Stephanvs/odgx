// The Trellis UI shader for Direct3D 11 (HLSL 5.0). The contract it implements is
// the header comment of gpu/gpu.odin. Compile it with
//   odin run tools/task -collection:trellis=. -- shaders
// which writes ui_vs.dxbc and ui_ps.dxbc beside it and records this file's hash.
//
// Units. Every position the pixel shader sees is in target pixels. The vertex
// shader moves each instance through its transform once, so the pixel math never
// depends on the transform.
//
// Color. Instances carry sRGB-encoded straight alpha. The shader premultiplies
// and outputs premultiplied color for the blend ONE, INV_SRC_ALPHA into a UNORM
// target, so blending happens in sRGB space. Color atlas texels are
// premultiplied RGBA8.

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

// draw.Xform, 12 bytes.
struct Xform {
	float  scale;
	float2 offset;
};

cbuffer Draw : register(b0) {
	float2 target_size;
	uint   first_instance;
	uint   retained;            // a Cmd_Retained: retained_clip_xform replaces each instance's indices
	uint   retained_clip_xform; // clip in bits 0..15, xform in bits 16..31
	float  retained_opacity;    // a Cmd_Retained: fades each instance as draw.fade does
	uint2  draw_pad;
};

StructuredBuffer<Instance> instances   : register(t0);
StructuredBuffer<float4>   clips       : register(t1);
StructuredBuffer<Xform>    xforms      : register(t2);
Texture2DArray<float>      mono_atlas  : register(t3);
Texture2DArray<float4>     color_atlas : register(t4);
SamplerState               atlas_sampler : register(s0);

// DirectWrite's alpha correction for gamma 1.8 and grayscale enhanced contrast
// 1.0, its defaults, as Windows Terminal and Zed apply them. The ratios are the
// gamma 1.8 row of DirectWrite's table, already scaled for 8-bit coverage.
static const float4 GLYPH_GAMMA_RATIOS = float4(0.1480544, -0.8945945, 1.4759080, -0.3246682);
static const float  GLYPH_ENHANCED_CONTRAST = 1.0;

struct Varyings {
	float4 position : SV_Position;
	float2 uv       : TEXCOORD0;
	nointerpolation float4 color  : COLOR0;    // premultiplied fill or tint
	nointerpolation float4 color2 : COLOR1;    // premultiplied border color
	nointerpolation float4 bounds : TEXCOORD1; // x0, y0, x1, y1 in target pixels. Line: the ends.
	nointerpolation float4 radii  : TEXCOORD2; // top left, top right, bottom right, bottom left
	nointerpolation float4 border : TEXCOORD3; // top, right, bottom, left widths
	nointerpolation float4 param  : TEXCOORD4; // Rect: edge softness. Shadow: sigma. Line: half width. Glyph_Sdf: texel range.
	nointerpolation uint2  kind_page : TEXCOORD5;
	nointerpolation float4 clip   : TEXCOORD6; // Line: the clip, tested per pixel
};

float4 premultiplied(uint packed) {
	float4 c = float4(packed & 0xff, (packed >> 8) & 0xff, (packed >> 16) & 0xff, packed >> 24) / 255.0;
	return float4(c.rgb * c.a, c.a);
}

// draw.fade on one packed color: the alpha byte times opacity, truncated.
uint faded(uint packed, float opacity) {
	return (packed & 0x00ffffff) | (uint(float(packed >> 24) * opacity) << 24);
}

Varyings vs_main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
	Instance inst = instances[first_instance + instance_id];
	uint  kind  = (inst.page_kind_flags >> 16) & 0xff;
	uint  flags = inst.page_kind_flags >> 24;
	uint  clip_xform = retained != 0 ? retained_clip_xform : inst.clip_xform;
	if (retained != 0) {
		inst.color  = faded(inst.color, retained_opacity);
		inst.color2 = faded(inst.color2, retained_opacity);
	}
	Xform xf    = xforms[clip_xform >> 16];
	float4 clip = clips[clip_xform & 0xffff];

	float4 bounds = float4(inst.rect.xy * xf.scale + xf.offset, inst.rect.zw * xf.scale + xf.offset);
	if ((flags & FLAG_PIXEL_SNAP) && kind != KIND_LINE) {
		bounds = round(bounds);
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
		border = width * float4((sides & FLAG_BORDER_TOP) != 0, (sides & FLAG_BORDER_RIGHT) != 0,
		                        (sides & FLAG_BORDER_BOTTOM) != 0, (sides & FLAG_BORDER_LEFT) != 0);
		param.x = max(inst.param.y, 0) + 1;
		grow = param.x;
	} else if (kind == KIND_GLYPH_SDF) {
		param.x = inst.param.x;
	} else if (kind == KIND_SHADOW) {
		float sigma  = max(inst.param.x * xf.scale, 0);
		float spread = inst.param.y * xf.scale;
		bounds += float4(-spread, -spread, spread, spread);
		radii = max(radii + spread * (radii > 0), 0);
		param.x = sigma;
		grow = 3 * sigma + 1;
	}

	float2 corner = float2(vertex_id & 1, vertex_id >> 1);
	float2 p;
	if (kind == KIND_LINE) {
		// Not axis-aligned, so not clamped to the clip: the pixel shader tests it.
		param.x = 0.5 * max(inst.param.x, 0);
		float reach = param.x + 0.5;
		float2 segment = bounds.zw - bounds.xy;
		float  len = length(segment);
		float2 dir = len > 0 ? segment / len : float2(1, 0);
		float2 normal = float2(-dir.y, dir.x);
		p = lerp(bounds.xy - dir * reach, bounds.zw + dir * reach, corner.x) + normal * lerp(-reach, reach, corner.y);
	} else {
		float4 quad = bounds + float4(-grow, -grow, grow, grow);
		quad = float4(max(quad.xy, clip.xy), min(quad.zw, clip.zw));
		quad.zw = max(quad.zw, quad.xy);
		p = lerp(quad.xy, quad.zw, corner);
	}
	float2 along = (p - bounds.xy) / max(bounds.zw - bounds.xy, 1e-6);

	Varyings o;
	o.position  = float4(p / target_size * float2(2, -2) + float2(-1, 1), 0, 1);
	o.uv        = lerp(inst.data.xy, inst.data.zw, along);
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
	return length(max(d, 0)) + min(max(d.x, d.y), 0) - r;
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
	float4 inner_radii = max(v.radii - max(v.border.wxyz, v.border.xyzw), 0);
	float inner = saturate(0.5 - rounded_box_distance(p, inner_box, inner_radii) / aa);
	float4 edge = v.color2 + v.color * (1 - v.color2.a);
	return lerp(edge, v.color, inner) * outer;
}

// erf to within 5e-4 (Abramowitz and Stegun 7.1.27).
float erf_approx(float x) {
	float a = abs(x);
	float t = 1 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)));
	t *= t;
	return sign(x) * (1 - 1 / (t * t));
}

// Raph Levien's closed form for a Gaussian-blurred rounded box: the 1D blur of a
// box along the distance to a superellipse corner, scaled for boxes narrower than
// the blur. erf arguments are distances over sigma * sqrt(2).
float blurred_box_coverage(float2 p, float4 box, float4 radii, float sigma) {
	float2 size = box.zw - box.xy;
	float2 q = p - 0.5 * (box.xy + box.zw);
	float r = pick_corner(q, radii);
	float s = max(sigma, 1e-4) * 1.4142136;
	float min_edge = min(size.x, size.y);
	float r_max = 0.5 * min_edge;
	// A blurred corner reads rounder than the sharp one, so the corner becomes a
	// superellipse that grows with the blur.
	float r0 = min(sqrt(r * r + 1.3225 * s * s), r_max);
	float r1 = min(sqrt(r * r + 4 * s * s), r_max);
	float exponent = 2 * r1 / max(r0, 1e-4);
	// A box much thinner than its blur would fade too late at its long ends, so
	// they are pulled in.
	float2 half_size_over_s = 0.5 * size / s;
	float2 pull = exp(-half_size_over_s * half_size_over_s);
	float delta = 1.25 * s * (pull.x - pull.y);
	size += float2(min(delta, 0), -max(delta, 0));
	float2 inside = abs(q) - (0.5 * size - r1);
	float2 outside = max(inside, 0);
	float d_pos = pow(pow(outside.x, exponent) + pow(outside.y, exponent), 1 / exponent);
	float d_neg = min(max(inside.x, inside.y), 0);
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

float4 shade_glyph(Varyings v) {
	float coverage = mono_atlas.Sample(atlas_sampler, float3(v.uv, v.kind_page.y));
	float3 tint = v.color.a > 0 ? v.color.rgb / v.color.a : 0;
	return v.color * glyph_alpha(coverage, tint);
}

// The field is 128 / 255 on the outline and changes by 128 / 255 every
// param.x texels, rising inward. fwidth(uv) gives the texels one target pixel
// spans, so the edge is one target pixel wide at every scale.
float4 shade_glyph_sdf(Varyings v) {
	float field = mono_atlas.Sample(atlas_sampler, float3(v.uv, v.kind_page.y));
	float texels = (field * 255 - 128) * v.param.x / 128;
	float page_width, page_height, pages;
	mono_atlas.GetDimensions(page_width, page_height, pages);
	float2 texels_per_px = fwidth(v.uv) * float2(page_width, page_height);
	float d = texels / max(0.5 * (texels_per_px.x + texels_per_px.y), 1e-6);
	return v.color * smoothstep(-0.5, 0.5, d);
}

float4 shade_image(Varyings v) {
	return color_atlas.Sample(atlas_sampler, float3(v.uv, v.kind_page.y)) * v.color;
}

// A capsule: coverage falls from 1 to 0 over the pixel around the distance
// half width from the segment, so the width is the same at every angle.
float4 shade_line(Varyings v) {
	float2 p = v.position.xy;
	if (any(p < v.clip.xy) || any(p >= v.clip.zw)) {
		discard;
		return 0;
	}
	float2 a = v.bounds.xy;
	float2 segment = v.bounds.zw - a;
	float t = saturate(dot(p - a, segment) / max(dot(segment, segment), 1e-12));
	float d = length(p - a - segment * t);
	return v.color * saturate(v.param.x + 0.5 - d);
}

float4 ps_main(Varyings v) : SV_Target {
	switch (v.kind_page.x) {
	case KIND_RECT:   return shade_rect(v);
	case KIND_SHADOW: return shade_shadow(v);
	case KIND_GLYPH:  return shade_glyph(v);
	case KIND_GLYPH_SDF: return shade_glyph_sdf(v);
	case KIND_IMAGE:  return shade_image(v);
	case KIND_LINE:   return shade_line(v);
	default:          return 0;
	}
}
