package gpu_test

import "core:testing"
import "trellis:draw"

// A 64 x 64 list cleared to blue holding `lines`.
@(private = "file")
line_scene :: proc(lines: ..draw.Instance) -> draw.List {
	list: draw.List
	draw.list_init(&list, 16)
	draw.list_reset(&list, {64, 64}, BLUE)
	for line in lines {draw.push(&list, line)}
	return list
}

// Coverage is 1 - (d - half width - 0.5) at distance d from the segment,
// clamped to [0, 1]. A 2 px line along y = 20.5 covers row 20 fully and rows
// 19 and 21 half; its round caps reach 1 px past each end.
@(test)
line_covers_a_capsule_around_its_segment :: proc(t: ^testing.T) {
	list := line_scene(draw.line_instance({8, 20.5}, {56, 20.5}, 2, RED))
	defer draw.list_destroy(&list)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 30, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 30, 19, {128, 0, 128, 255})
		expect_pixel(t, p, 30, 21, {128, 0, 128, 255})
		expect_pixel(t, p, 30, 18, {0, 0, 255, 255})
		expect_pixel(t, p, 30, 22, {0, 0, 255, 255})
		expect_pixel(t, p, 7, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 6, 20, {0, 0, 255, 255})
		expect_pixel(t, p, 56, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 57, 20, {0, 0, 255, 255})
	}
}

// A 4 px line along y = x. Pixel (31, 29) is 1.41 px from it: covered. Pixel
// (32, 29) is 2.12 px from it, so coverage is 0.379: 97 red over 158 blue.
// Mirrored across the line, (29, 32) is the same.
@(test)
diagonal_line_has_the_width_of_a_straight_one :: proc(t: ^testing.T) {
	list := line_scene(draw.line_instance({10, 10}, {50, 50}, 4, RED))
	defer draw.list_destroy(&list)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 30, 30, {255, 0, 0, 255})
		expect_pixel(t, p, 31, 29, {255, 0, 0, 255})
		expect_pixel(t, p, 32, 29, {97, 0, 158, 255})
		expect_pixel(t, p, 29, 32, {97, 0, 158, 255})
		expect_pixel(t, p, 33, 27, {0, 0, 255, 255})
	}
}

// Under a 4x transform the ends move to (8, 20.5) and (40, 20.5), and the width
// stays 2 target pixels. The clip, which the backend tests per pixel, cuts the
// line at x = 24.
@(test)
line_width_is_in_target_pixels_and_its_clip_cuts_it :: proc(t: ^testing.T) {
	list := line_scene()
	defer draw.list_destroy(&list)
	line := draw.line_instance({2, 5}, {10, 5}, 2, RED)
	line.xform = draw.push_xform(&list, {scale = 4, offset = {0, 0.5}})
	line.clip = draw.push_clip(&list, {{0, 0}, {24, 64}})
	draw.push(&list, line)

	for renderer in Renderer {
		p := render(t, renderer, &list)
		defer delete(p.img.pixels)
		expect_pixel(t, p, 8, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 23, 20, {255, 0, 0, 255})
		expect_pixel(t, p, 23, 19, {128, 0, 128, 255})
		expect_pixel(t, p, 23, 18, {0, 0, 255, 255})
		expect_pixel(t, p, 24, 20, {0, 0, 255, 255})
		expect_pixel(t, p, 39, 20, {0, 0, 255, 255})
	}
}
