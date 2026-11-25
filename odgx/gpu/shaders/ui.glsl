// The Odgx UI shader for OpenGL 3.3 core (GLSL 330). The contract it implements
// is the header comment of gpu/gpu.odin, and its structure and function names
// follow ui.hlsl. gl_linux.odin embeds this file and compiles it twice at
// startup, once with `#define VERTEX` and once with `#define FRAGMENT` after the
// `#version 330 core` line it puts first.
//
// Units. Every position the fragment shader sees is in target pixels. Target
// pixel row 0 is the framebuffer's row 0, which GL calls the bottom and stores
// first, so gl_FragCoord is already in target pixels, a capture reads the rows
// in order, and the rasterizer, which walks rows in memory order, breaks a tie
// on an edge the way Direct3D's top-left rule does. Only the copy into a
// window's back buffer turns the frame upright.
//
// Color. Instances carry sRGB-encoded straight alpha. The shader premultiplies
// and outputs premultiplied color for the blend ONE, ONE_MINUS_SRC_ALPHA into an
// RGBA8 target with no sRGB conversion, so blending happens in sRGB space. Color
// atlas texels are premultiplied RGBA8.

#define KIND_RECT      0u
#define KIND_SHADOW    1u
#define KIND_GLYPH     2u
#define KIND_GLYPH_SDF 3u
#define KIND_IMAGE     4u
#define KIND_LINE      5u

#define FLAG_BORDER_TOP    1u
#define FLAG_BORDER_RIGHT  2u
#define FLAG_BORDER_BOTTOM 4u
#define FLAG_BORDER_LEFT   8u
#define FLAG_PIXEL_SNAP    16u
#define FLAG_BORDER_SIDES  15u

#ifdef VERTEX

// draw.Instance, 64 bytes, as four per-instance attributes. Words that hold
// integers or packed halves are read as integers, and param's two floats are
// reinterpreted from their bits.
layout(location = 0) in vec4  inst_rect;
layout(location = 1) in vec4  inst_data;
layout(location = 2) in uvec4 inst_color_color2_param; // color, color2, param.x bits, param.y bits
layout(location = 3) in uvec4 inst_indices;            // clip_xform, page_kind_flags, padding

uniform vec2  target_size;
uniform uint  retained;            // a Cmd_Retained: retained_clip_xform replaces each instance's indices
uniform uint  retained_clip_xform; // clip in bits 0..15, xform in bits 16..31
uniform float retained_opacity;    // a Cmd_Retained: fades each instance as draw.fade does

// One texel per entry: a clip is x0, y0, x1, y1; a transform is scale, offset x, offset y, unused.
uniform samplerBuffer clips;
uniform samplerBuffer xforms;

flat out vec4  v_uv_plane; // uv at the target's origin, then uv per target pixel
flat out vec4  v_color;  // premultiplied fill or tint
flat out vec4  v_color2; // premultiplied border color
flat out vec4  v_bounds; // x0, y0, x1, y1 in target pixels. Line: the ends.
flat out vec4  v_radii;  // top left, top right, bottom right, bottom left
flat out vec4  v_border; // top, right, bottom, left widths
flat out vec4  v_param;  // Rect: edge softness. Shadow: sigma. Line: half width. Glyph_Sdf: texel range.
flat out uvec2 v_kind_page;
flat out vec4  v_clip;   // Line: the clip, tested per pixel

vec4 premultiplied(uint word) {
	vec4 c = vec4(word & 0xffu, (word >> 8) & 0xffu, (word >> 16) & 0xffu, word >> 24) / 255.0;
	return vec4(c.rgb * c.a, c.a);
}

// Where the rasterizer puts a corner coordinate at `edge` target pixels, as
// Direct3D does and gpu.reference_render writes out: into clip space as ui.hlsl
// writes it, where y points up, back through the viewport transform, then onto
// the grid of 1/256 pixel, half to even. Emitting the corner already on that
// grid leaves the GL rasterizer nothing to round its own way.
float rasterized(float edge, float size, bool y) {
	float sign = y ? -1.0 : 1.0;
	float clip_space = edge / size * (2.0 * sign) - sign;
	float window = clip_space * (sign * size * 0.5) + size * 0.5;
	return roundEven(window * 256.0) / 256.0;
}

// draw.fade on one packed color: the alpha byte times opacity, truncated.
uint faded(uint word, float opacity) {
	return (word & 0x00ffffffu) | (uint(float(word >> 24) * opacity) << 24);
}

void main() {
	uint color  = inst_color_color2_param.x;
	uint color2 = inst_color_color2_param.y;
	vec2 inst_param = uintBitsToFloat(inst_color_color2_param.zw);
	uint page_kind_flags = inst_indices.y;
	uint kind  = (page_kind_flags >> 16) & 0xffu;
	uint flags = page_kind_flags >> 24;
	uint clip_xform = retained != 0u ? retained_clip_xform : inst_indices.x;
	if (retained != 0u) {
		color  = faded(color, retained_opacity);
		color2 = faded(color2, retained_opacity);
	}
	vec4 xf   = texelFetch(xforms, int(clip_xform >> 16));
	vec4 clip = texelFetch(clips, int(clip_xform & 0xffffu));
	float xf_scale = xf.x;
	vec2  xf_offset = xf.yz;

	vec4 bounds = vec4(inst_rect.xy * xf_scale + xf_offset, inst_rect.zw * xf_scale + xf_offset);
	if ((flags & FLAG_PIXEL_SNAP) != 0u && kind != KIND_LINE) {
		bounds = roundEven(bounds);
	}

	vec4  radii  = inst_data * xf_scale;
	vec4  border = vec4(0.0);
	vec4  param  = vec4(0.0);
	float grow   = 0.0;
	if (kind == KIND_RECT) {
		uint sides = flags & FLAG_BORDER_SIDES;
		if (sides == 0u) {
			sides = FLAG_BORDER_SIDES;
		}
		float width = inst_param.x * xf_scale;
		border = width * vec4((sides & FLAG_BORDER_TOP) != 0u, (sides & FLAG_BORDER_RIGHT) != 0u,
		                      (sides & FLAG_BORDER_BOTTOM) != 0u, (sides & FLAG_BORDER_LEFT) != 0u);
		param.x = max(inst_param.y, 0.0) + 1.0;
		grow = param.x;
	} else if (kind == KIND_GLYPH_SDF) {
		param.x = inst_param.x;
	} else if (kind == KIND_SHADOW) {
		float sigma  = max(inst_param.x * xf_scale, 0.0);
		float spread = inst_param.y * xf_scale;
		bounds += vec4(-spread, -spread, spread, spread);
		radii = max(radii + spread * vec4(greaterThan(radii, vec4(0.0))), 0.0);
		param.x = sigma;
		grow = 3.0 * sigma + 1.0;
	}

	vec2 corner = vec2(uint(gl_VertexID) & 1u, uint(gl_VertexID) >> 1);
	vec2 p;
	vec4 uv_plane = vec4(0.0);
	if (kind == KIND_LINE) {
		// Not axis-aligned, so not clamped to the clip: the fragment shader tests it.
		param.x = 0.5 * max(inst_param.x, 0.0);
		float reach = param.x + 0.5;
		vec2  segment = bounds.zw - bounds.xy;
		float len = length(segment);
		vec2  dir = len > 0.0 ? segment / len : vec2(1.0, 0.0);
		vec2  normal = vec2(-dir.y, dir.x);
		p = mix(bounds.xy - dir * reach, bounds.zw + dir * reach, corner.x) + normal * mix(-reach, reach, corner.y);
	} else {
		vec4 quad = bounds + vec4(-grow, -grow, grow, grow);
		quad = vec4(max(quad.xy, clip.xy), min(quad.zw, clip.zw));
		// The uv at each corner of the quad, linear across bounds, so a quad that
		// was clipped or grown keeps the mapping of the whole sprite.
		vec2 size = max(bounds.zw - bounds.xy, vec2(1e-6));
		vec2 uv0 = inst_data.xy;
		vec2 uv1 = inst_data.zw;
		vec2 uv_first = uv0 + (quad.xy - bounds.xy) / size * (uv1 - uv0);
		vec2 uv_last  = uv0 + (quad.zw - bounds.xy) / size * (uv1 - uv0);
		vec4 raster = vec4(rasterized(quad.x, target_size.x, false), rasterized(quad.y, target_size.y, true),
		                   rasterized(quad.z, target_size.x, false), rasterized(quad.w, target_size.y, true));
		raster.zw = max(raster.zw, raster.xy);
		// The plane through the uv of the corners as the rasterizer places them,
		// evaluated from the target's origin, as Direct3D interpolates it.
		vec2 slope = (uv_last - uv_first) / max(raster.zw - raster.xy, vec2(1e-6));
		uv_plane = vec4(uv_first - slope * raster.xy, slope);
		p = mix(raster.xy, raster.zw, corner);
	}

	gl_Position = vec4(p / target_size * 2.0 - 1.0, 0.0, 1.0);
	v_uv_plane  = uv_plane;
	v_color     = premultiplied(color);
	v_color2    = premultiplied(color2);
	v_bounds    = bounds;
	v_radii     = radii;
	v_border    = border;
	v_param     = param;
	v_kind_page = uvec2(kind, page_kind_flags & 0xffffu);
	v_clip      = clip;
}

#endif

#ifdef FRAGMENT

uniform sampler2DArray mono_atlas;
uniform sampler2DArray color_atlas;

flat in vec4  v_uv_plane;
flat in vec4  v_color;
flat in vec4  v_color2;
flat in vec4  v_bounds;
flat in vec4  v_radii;
flat in vec4  v_border;
flat in vec4  v_param;
flat in uvec2 v_kind_page;
flat in vec4  v_clip;

out vec4 out_color;

// DirectWrite's alpha correction for gamma 1.8 and grayscale enhanced contrast
// 1.0, its defaults, as Windows Terminal and Zed apply them. The ratios are the
// gamma 1.8 row of DirectWrite's table, already scaled for 8-bit coverage.
const vec4  GLYPH_GAMMA_RATIOS = vec4(0.1480544, -0.8945945, 1.4759080, -0.3246682);
const float GLYPH_ENHANCED_CONTRAST = 1.0;

float saturate(float x) {
	return clamp(x, 0.0, 1.0);
}

// The radius of the corner whose quadrant p falls in, p relative to the center.
float pick_corner(vec2 p, vec4 radii) {
	return p.x < 0.0 ? (p.y < 0.0 ? radii.x : radii.w) : (p.y < 0.0 ? radii.y : radii.z);
}

// Signed distance from p to a rounded box: negative inside.
float rounded_box_distance(vec2 p, vec4 box, vec4 radii) {
	vec2 half_size = 0.5 * (box.zw - box.xy);
	vec2 q = p - 0.5 * (box.xy + box.zw);
	float r = min(pick_corner(q, radii), min(half_size.x, half_size.y));
	vec2 d = abs(q) - half_size + r;
	return length(max(d, vec2(0.0))) + min(max(d.x, d.y), 0.0) - r;
}

vec4 shade_rect() {
	vec2 p = gl_FragCoord.xy;
	float aa = v_param.x;
	float outer = saturate(0.5 - rounded_box_distance(p, v_bounds, v_radii) / aa);
	if (all(equal(v_border, vec4(0.0)))) {
		return v_color * outer;
	}
	// border is top, right, bottom, left; each inner corner shrinks by its wider side.
	vec4 inner_box = v_bounds + vec4(v_border.w, v_border.x, -v_border.y, -v_border.z);
	vec4 inner_radii = max(v_radii - max(v_border.wxyz, v_border.xyzw), vec4(0.0));
	float inner = saturate(0.5 - rounded_box_distance(p, inner_box, inner_radii) / aa);
	vec4 edge = v_color2 + v_color * (1.0 - v_color2.a);
	return mix(edge, v_color, inner) * outer;
}

// erf to within 5e-4 (Abramowitz and Stegun 7.1.27).
float erf_approx(float x) {
	float a = abs(x);
	float t = 1.0 + a * (0.278393 + a * (0.230389 + a * (0.000972 + a * 0.078108)));
	t *= t;
	return sign(x) * (1.0 - 1.0 / (t * t));
}

// Raph Levien's closed form for a Gaussian-blurred rounded box: the 1D blur of a
// box along the distance to a superellipse corner, scaled for boxes narrower than
// the blur. erf arguments are distances over sigma * sqrt(2).
float blurred_box_coverage(vec2 p, vec4 box, vec4 radii, float sigma) {
	vec2 size = box.zw - box.xy;
	vec2 q = p - 0.5 * (box.xy + box.zw);
	float r = pick_corner(q, radii);
	float s = max(sigma, 1e-4) * 1.4142136;
	float min_edge = min(size.x, size.y);
	float r_max = 0.5 * min_edge;
	// A blurred corner reads rounder than the sharp one, so the corner becomes a
	// superellipse that grows with the blur.
	float r0 = min(sqrt(r * r + 1.3225 * s * s), r_max);
	float r1 = min(sqrt(r * r + 4.0 * s * s), r_max);
	float exponent = 2.0 * r1 / max(r0, 1e-4);
	// A box much thinner than its blur would fade too late at its long ends, so
	// they are pulled in.
	vec2 half_size_over_s = 0.5 * size / s;
	vec2 pull = exp(-half_size_over_s * half_size_over_s);
	float delta = 1.25 * s * (pull.x - pull.y);
	size += vec2(min(delta, 0.0), -max(delta, 0.0));
	vec2 inside = abs(q) - (0.5 * size - r1);
	vec2 outside = max(inside, vec2(0.0));
	float d_pos = pow(pow(outside.x, exponent) + pow(outside.y, exponent), 1.0 / exponent);
	float d_neg = min(max(inside.x, inside.y), 0.0);
	float d = d_pos + d_neg - r1;
	float far = 0.5 * erf_approx(0.5 * (max(size.x, size.y) - 0.5 * r) / s);
	return far * (erf_approx((min_edge + d) / s) - erf_approx(d / s));
}

vec4 shade_shadow() {
	return v_color * saturate(blurred_box_coverage(gl_FragCoord.xy, v_bounds, v_radii, v_param.x));
}

float glyph_alpha(float coverage, vec3 tint) {
	float brightness = dot(tint, vec3(0.30, 0.59, 0.11));
	float contrast = GLYPH_ENHANCED_CONTRAST * saturate(4.0 * (0.75 - brightness));
	float a = coverage * (contrast + 1.0) / (coverage * contrast + 1.0);
	vec4 g = GLYPH_GAMMA_RATIOS;
	float correction = (g.x * brightness + g.y) * a + (g.z * brightness + g.w);
	return saturate(a + a * (1.0 - a) * correction);
}

vec2 uv_here() {
	return v_uv_plane.xy + v_uv_plane.zw * gl_FragCoord.xy;
}

// Bilinear filtering with clamped addressing on one page, each weight truncated
// to 8 bits as a Direct3D 11 sampler does (D3D11_SUBTEXEL_FRACTIONAL_BIT_COUNT).
// Written out, because GL leaves the precision of its filter to the driver, and
// a distance field drawn near one texel per pixel shows a weight off by one
// step as about 3 of 255.
vec4 sample_atlas(sampler2DArray atlas, vec2 uv, uint page) {
	ivec2 size = textureSize(atlas, 0).xy;
	vec2 t = uv * vec2(size) - 0.5;
	vec2 base = floor(t);
	vec2 f = floor((t - base) * 256.0) / 256.0;
	ivec2 last = size - 1;
	ivec2 at = ivec2(base);
	int layer = int(page);
	vec4 t00 = texelFetch(atlas, ivec3(clamp(at, ivec2(0), last), layer), 0);
	vec4 t10 = texelFetch(atlas, ivec3(clamp(at + ivec2(1, 0), ivec2(0), last), layer), 0);
	vec4 t01 = texelFetch(atlas, ivec3(clamp(at + ivec2(0, 1), ivec2(0), last), layer), 0);
	vec4 t11 = texelFetch(atlas, ivec3(clamp(at + ivec2(1, 1), ivec2(0), last), layer), 0);
	vec4 top = t00 * (1.0 - f.x) + t10 * f.x;
	vec4 bottom = t01 * (1.0 - f.x) + t11 * f.x;
	return top * (1.0 - f.y) + bottom * f.y;
}

vec4 shade_glyph() {
	float coverage = sample_atlas(mono_atlas, uv_here(), v_kind_page.y).r;
	vec3 tint = v_color.a > 0.0 ? v_color.rgb / v_color.a : vec3(0.0);
	return v_color * glyph_alpha(coverage, tint);
}

// The field is 128 / 255 on the outline and changes by 128 / 255 every
// param.x texels, rising inward. The uv plane's slope is what fwidth(uv) gives
// for an axis-aligned quad: the texels one target pixel spans, so the edge is
// one target pixel wide at every scale.
vec4 shade_glyph_sdf() {
	float field = sample_atlas(mono_atlas, uv_here(), v_kind_page.y).r;
	float texels = (field * 255.0 - 128.0) * v_param.x / 128.0;
	vec2 page_size = vec2(textureSize(mono_atlas, 0).xy);
	vec2 texels_per_px = abs(v_uv_plane.zw) * page_size;
	float d = texels / max(0.5 * (texels_per_px.x + texels_per_px.y), 1e-6);
	return v_color * smoothstep(-0.5, 0.5, d);
}

vec4 shade_image() {
	return sample_atlas(color_atlas, uv_here(), v_kind_page.y) * v_color;
}

// A capsule: coverage falls from 1 to 0 over the pixel around the distance
// half width from the segment, so the width is the same at every angle.
vec4 shade_line() {
	vec2 p = gl_FragCoord.xy;
	if (any(lessThan(p, v_clip.xy)) || any(greaterThanEqual(p, v_clip.zw))) {
		discard;
	}
	vec2 a = v_bounds.xy;
	vec2 segment = v_bounds.zw - a;
	float t = saturate(dot(p - a, segment) / max(dot(segment, segment), 1e-12));
	float d = length(p - a - segment * t);
	return v_color * saturate(v_param.x + 0.5 - d);
}

void main() {
	switch (v_kind_page.x) {
	case KIND_RECT:      out_color = shade_rect(); break;
	case KIND_SHADOW:    out_color = shade_shadow(); break;
	case KIND_GLYPH:     out_color = shade_glyph(); break;
	case KIND_GLYPH_SDF: out_color = shade_glyph_sdf(); break;
	case KIND_IMAGE:     out_color = shade_image(); break;
	case KIND_LINE:      out_color = shade_line(); break;
	default:             out_color = vec4(0.0); break;
	}
}

#endif
