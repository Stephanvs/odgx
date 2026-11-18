package draw_test

import "core:testing"
import "trellis:draw"

expect_near :: proc(t: ^testing.T, got, want: [2]f32, loc := #caller_location) {
	d := got - want
	testing.expectf(t, abs(d.x) < 1e-3 && abs(d.y) < 1e-3, "got %v, want %v", got, want, loc = loc)
}

@(test)
the_zero_camera_is_the_identity :: proc(t: ^testing.T) {
	testing.expect_value(t, draw.camera_scale({}), f32(1))
	testing.expect_value(t, draw.camera_xform({}), draw.Xform{scale = 1})
	testing.expect_value(t, draw.camera_to_canvas({}, {12, -7}), draw.Logical{12, -7})
}

@(test)
zoom_log2_is_a_power_of_two_scale :: proc(t: ^testing.T) {
	testing.expect_value(t, draw.camera_scale({zoom_log2 = 3}), f32(8))
	testing.expect_value(t, draw.camera_scale({zoom_log2 = -1}), f32(0.5))
	testing.expect_value(t, draw.camera_xform({offset = {4, 5}, zoom_log2 = 1}), draw.Xform{scale = 2, offset = {4, 5}})
}

@(test)
world_and_canvas_points_round_trip :: proc(t: ^testing.T) {
	c := draw.Camera{offset = {10, 20}, zoom_log2 = 1}
	testing.expect_value(t, draw.camera_to_canvas(c, {3, 4}), draw.Logical{16, 28})
	testing.expect_value(t, draw.camera_to_world(c, {16, 28}), [2]f32{3, 4})

	odd := draw.Camera{offset = {-123.25, 456.5}, zoom_log2 = 0.37}
	for p in ([][2]f32{{0, 0}, {1000, -250}, {-31.5, 77.25}}) {
		expect_near(t, draw.camera_to_world(odd, draw.camera_to_canvas(odd, p)), p)
		expect_near(t, cast([2]f32)draw.camera_to_canvas(odd, draw.camera_to_world(odd, draw.Logical(p))), p)
	}
}

@(test)
zoom_at_keeps_the_point_under_the_pivot :: proc(t: ^testing.T) {
	c := draw.Camera{offset = {100, 50}}
	pivot := draw.Logical{300, 200} // over world (200, 150)

	draw.camera_zoom_at(&c, pivot, 1)
	testing.expect_value(t, c, draw.Camera{offset = {-100, -100}, zoom_log2 = 1})
	testing.expect_value(t, draw.camera_to_world(c, pivot), [2]f32{200, 150})

	draw.camera_zoom_at(&c, pivot, -0.75)
	testing.expect_value(t, c.zoom_log2, f32(0.25))
	expect_near(t, draw.camera_to_world(c, pivot), {200, 150})
}

@(test)
zoom_at_clamps_and_still_keeps_the_pivot :: proc(t: ^testing.T) {
	c := draw.Camera{offset = {100, 50}}
	draw.camera_zoom_at(&c, {300, 200}, 20, min_log2 = -6, max_log2 = 3)
	testing.expect_value(t, c, draw.Camera{offset = {-1300, -1000}, zoom_log2 = 3})

	draw.camera_zoom_at(&c, {300, 200}, -50, min_log2 = -6, max_log2 = 3)
	testing.expect_value(t, c.zoom_log2, f32(-6))
	expect_near(t, draw.camera_to_world(c, {300, 200}), {200, 150})
}

@(test)
visible_is_the_viewport_in_world_units :: proc(t: ^testing.T) {
	c := draw.Camera{offset = {-100, -100}, zoom_log2 = 1}
	testing.expect_value(t, draw.camera_visible(c, {800, 600}), draw.Rect{{50, 50}, {450, 350}})
}
