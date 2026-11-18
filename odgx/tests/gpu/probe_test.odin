// Run from trellis/:  odin run tools/task -collection:trellis=. -- test gpu
//
// Analytic probes: each test renders a small scene with every Renderer and
// compares chosen pixels with colors worked out by hand from the scene. Both
// renderers must draw the same literal values.
package gpu_test

import "core:testing"
import "trellis:draw"

SIZE :: [2]i32{64, 64}

WHITE :: draw.Color{255, 255, 255, 255}
BLACK :: draw.Color{0, 0, 0, 255}
RED :: draw.Color{255, 0, 0, 255}
BLUE :: draw.Color{0, 0, 255, 255}

// A list for one scene of SIZE, cleared to `clear`.
@(private = "file")
scene :: proc(clear: draw.Color) -> draw.List {
	list: draw.List
	draw.list_init(&list, 16)
	draw.list_reset(&list, SIZE, clear)
	return list
}

@(test)
rect_fills_its_interior_and_leaves_the_clear_color_outside :: proc(t: ^testing.T) {
	list := scene(draw.hex(0x102030FF))
	defer draw.list_destroy(&list)
	draw.push(&list, draw.rect_instance({{8, 8}, {40, 24}}, draw.hex(0xC04020FF)))

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 20, 16, {0xC0, 0x40, 0x20, 0xFF})
		expect_pixel(t, p, 8, 8, {0xC0, 0x40, 0x20, 0xFF})
		expect_pixel(t, p, 39, 23, {0xC0, 0x40, 0x20, 0xFF})
		expect_pixel(t, p, 7, 16, {0x10, 0x20, 0x30, 0xFF})
		expect_pixel(t, p, 40, 16, {0x10, 0x20, 0x30, 0xFF})
		expect_pixel(t, p, 20, 24, {0x10, 0x20, 0x30, 0xFF})
		expect_pixel(t, p, 2, 60, {0x10, 0x20, 0x30, 0xFF})
	}
}

@(test)
border_without_side_flags_runs_along_all_four_sides :: proc(t: ^testing.T) {
	list := scene(BLUE)
	defer draw.list_destroy(&list)
	draw.push(&list, draw.rect_instance({{8, 8}, {40, 40}}, WHITE, border = BLACK, border_w = 2))

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		for at in ([][2]int{{8, 20}, {9, 20}, {20, 8}, {20, 9}, {38, 20}, {39, 20}, {20, 38}, {20, 39}}) {
			expect_pixel(t, p, at.x, at.y, {0, 0, 0, 255})
		}
		for at in ([][2]int{{10, 20}, {20, 10}, {37, 20}, {20, 37}, {24, 24}}) {
			expect_pixel(t, p, at.x, at.y, {255, 255, 255, 255})
		}
		expect_pixel(t, p, 7, 20, {0, 0, 255, 255})
	}
}

@(test)
border_flags_choose_the_sides :: proc(t: ^testing.T) {
	list := scene(BLUE)
	defer draw.list_destroy(&list)
	inst := draw.rect_instance({{8, 8}, {40, 40}}, WHITE, border = BLACK, border_w = 2)
	inst.flags = {.Border_Left, .Border_Bottom}
	draw.push(&list, inst)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 9, 20, {0, 0, 0, 255})
		expect_pixel(t, p, 20, 38, {0, 0, 0, 255})
		expect_pixel(t, p, 20, 9, {255, 255, 255, 255})
		expect_pixel(t, p, 38, 20, {255, 255, 255, 255})
		expect_pixel(t, p, 20, 20, {255, 255, 255, 255})
	}
}

@(test)
rounded_corners_leave_their_outside_pixels_clear :: proc(t: ^testing.T) {
	list := scene(BLUE)
	defer draw.list_destroy(&list)
	inst := draw.rect_instance({{8, 8}, {40, 40}}, RED)
	inst.data = {8, 0, 8, 0} // top left and bottom right rounded, the other two square
	draw.push(&list, inst)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		// The corner pixel of a radius-8 corner lies 2.6 px outside the arc.
		expect_pixel(t, p, 8, 8, {0, 0, 255, 255})
		expect_pixel(t, p, 39, 39, {0, 0, 255, 255})
		expect_pixel(t, p, 39, 8, {255, 0, 0, 255})
		expect_pixel(t, p, 8, 39, {255, 0, 0, 255})
		// The straight edge between two corners is fully covered.
		expect_pixel(t, p, 8, 24, {255, 0, 0, 255})
		expect_pixel(t, p, 24, 8, {255, 0, 0, 255})
	}
}

@(test)
shadow_falls_off_monotonically_and_symmetrically :: proc(t: ^testing.T) {
	list := scene(WHITE)
	defer draw.list_destroy(&list)
	draw.push(&list, draw.shadow_instance({{16, 16}, {48, 48}}, radius = 0, sigma = 2, spread = 0, color = BLACK))

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		// Mid-edge, the blur is one-dimensional: alpha = 0.5 * (1 - erf(d / (2 * sqrt(2))))
		// at distance d outside the edge, so d = 0.5 gives 0.401 and d = -0.5 gives 0.599.
		expect_pixel(t, p, 32, 32, {0, 0, 0, 255})
		expect_pixel(t, p, 15, 32, {153, 153, 153, 255})
		expect_pixel(t, p, 16, 32, {102, 102, 102, 255})
		expect_pixel(t, p, 48, 32, {153, 153, 153, 255})
		expect_pixel(t, p, 47, 32, {102, 102, 102, 255})
		expect_pixel(t, p, 2, 32, {255, 255, 255, 255})

		for k in 0 ..< 32 {
			right, left := pixel(p, 32 + k, 32), pixel(p, 31 - k, 32)
			below, above := pixel(p, 32, 32 + k), pixel(p, 32, 31 - k)
			testing.expectf(t, abs(int(right.r) - int(left.r)) <= 1, "%v: row not symmetric at offset %d: %v and %v", renderer, k, left, right)
			testing.expectf(t, abs(int(below.r) - int(above.r)) <= 1, "%v: column not symmetric at offset %d: %v and %v", renderer, k, above, below)
			testing.expectf(t, abs(int(right.r) - int(below.r)) <= 1, "%v: row and column differ at offset %d: %v and %v", renderer, k, right, below)
			if k > 0 {
				testing.expectf(t, right.r >= pixel(p, 31 + k, 32).r, "%v: shadow darkens outward at x = %d", renderer, 32 + k)
			}
		}
	}
}

// A box 96 px long and 2 px tall, far thinner than its blur. The blur of a
// sharp box is separable: alpha = G(x; 16, 112) * G(y; 63, 65), where
// G(t; lo, hi) = 0.5 * (erf((t - lo) / (8 * sqrt 2)) - erf((t - hi) / (8 * sqrt 2))).
// Mid-box G(x) is 1 and G(64.5) is 0.0994, so white shows through as 230. Half
// a pixel past either end G(x) is 0.475, so alpha is 0.0472 and white shows as 243.
@(test)
thin_shadow_fades_at_its_ends_as_the_exact_gaussian_does :: proc(t: ^testing.T) {
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {128, 128}, WHITE)
	draw.push(&list, draw.shadow_instance({{16, 63}, {112, 65}}, radius = 0, sigma = 8, spread = 0, color = BLACK))

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 64, 64, {230, 230, 230, 255})
		expect_pixel(t, p, 112, 64, {243, 243, 243, 255}, tolerance = 2)
		expect_pixel(t, p, 15, 64, {243, 243, 243, 255}, tolerance = 2)

		for k in 0 ..< 64 {
			right, left := pixel(p, 64 + k, 64), pixel(p, 63 - k, 64)
			testing.expectf(t, abs(int(right.r) - int(left.r)) <= 1, "%v: row not symmetric at offset %d: %v and %v", renderer, k, left, right)
			if k > 0 {
				testing.expectf(t, right.r >= pixel(p, 63 + k, 64).r, "%v: shadow darkens outward at x = %d", renderer, 64 + k)
			}
		}
		for k in 0 ..< 32 {
			below, above := pixel(p, 64, 64 + k), pixel(p, 64, 63 - k)
			testing.expectf(t, abs(int(below.r) - int(above.r)) <= 1, "%v: column not symmetric at offset %d: %v and %v", renderer, k, above, below)
			if k > 0 {
				testing.expectf(t, below.r >= pixel(p, 64, 63 + k).r, "%v: shadow darkens outward at y = %d", renderer, 64 + k)
			}
		}
	}
}

@(test)
clip_cuts_a_rectangle :: proc(t: ^testing.T) {
	list := scene(BLUE)
	defer draw.list_destroy(&list)
	inst := draw.rect_instance({{8, 8}, {40, 40}}, RED)
	inst.clip = draw.push_clip(&list, {{0, 0}, {24, 64}})
	draw.push(&list, inst)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 8, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 23, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 24, 20, {0, 0, 255, 255})
		expect_pixel(t, p, 39, 20, {0, 0, 255, 255})
	}
}

@(test)
transform_scales_and_moves_an_instance :: proc(t: ^testing.T) {
	list := scene(BLUE)
	defer draw.list_destroy(&list)
	inst := draw.rect_instance({{0, 0}, {8, 4}}, RED)
	inst.xform = draw.push_xform(&list, {scale = 2, offset = {10, 6}}) // the rect lands on (10, 6) to (26, 14)
	draw.push(&list, inst)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 10, 6, {255, 0, 0, 255})
		expect_pixel(t, p, 25, 13, {255, 0, 0, 255})
		expect_pixel(t, p, 9, 10, {0, 0, 255, 255})
		expect_pixel(t, p, 26, 10, {0, 0, 255, 255})
		expect_pixel(t, p, 18, 5, {0, 0, 255, 255})
		expect_pixel(t, p, 18, 14, {0, 0, 255, 255})
	}
}

@(test)
pixel_snap_rounds_each_edge_to_the_nearest_pixel_and_halves_to_even :: proc(t: ^testing.T) {
	list := scene(BLUE)
	defer draw.list_destroy(&list)
	inst := draw.rect_instance({{8.4, 10.5}, {20.5, 21.6}}, RED)
	inst.flags = {.Pixel_Snap} // the edges land on (8, 10) to (20, 22): 10.5 and 20.5 round to even
	draw.push(&list, inst)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 8, 15, {255, 0, 0, 255})
		expect_pixel(t, p, 14, 10, {255, 0, 0, 255})
		expect_pixel(t, p, 19, 21, {255, 0, 0, 255})
		expect_pixel(t, p, 7, 15, {0, 0, 255, 255})
		expect_pixel(t, p, 14, 9, {0, 0, 255, 255})
		expect_pixel(t, p, 20, 15, {0, 0, 255, 255})
		expect_pixel(t, p, 14, 22, {0, 0, 255, 255})
	}
}

@(test)
half_transparent_overlay_blends_in_srgb_space :: proc(t: ^testing.T) {
	list := scene(BLUE)
	defer draw.list_destroy(&list)
	draw.push(&list, draw.rect_instance({{0, 0}, {32, 64}}, draw.hex(0xFF000080)))
	draw.push(&list, draw.rect_instance({{32, 0}, {64, 64}}, WHITE))
	draw.push(&list, draw.rect_instance({{32, 0}, {64, 64}}, draw.hex(0x00000080)))

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		// Premultiplied source over: out = src * 128/255 + dst * 127/255, per channel.
		expect_pixel(t, p, 16, 32, {128, 0, 127, 255})
		expect_pixel(t, p, 48, 32, {127, 127, 127, 255})
	}
}
