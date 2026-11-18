package gpu

import "core:image"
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
// transforms looked up by index; Pixel_Snap as the vertex stage does it; atlas
// pages read from the list's uploads; coverage, distance, and blending computed
// in f32; premultiplied source-over in sRGB-encoded space; the result stored as
// 8 bits per channel.

// Draws `list` and returns RGBA8 pixels of list.size_px, laid out like the
// result of `capture`. The list must be self-contained, as for capture_list:
// every atlas page it samples is in its uploads (uitest.last_draw provides
// that). `store` supplies the instances of the retained layers the list draws.
// It may be nil when the list holds no Cmd_Retained.
reference_render :: proc(list: ^draw.List, store: ^draw.Retained_Store, allocator := context.allocator) -> (image.Image, Error) {
	unimplemented()
}
