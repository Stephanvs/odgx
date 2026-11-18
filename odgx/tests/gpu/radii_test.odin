package gpu_test

import "core:testing"
import "trellis:draw"
import "trellis:gpu"

// A 24 px top-left radius on the 32 px square (8, 8) to (40, 40) is clamped to
// 16, half the shorter side, so the corner is the circle of radius 16 around
// (24, 24). Unclamped, it would be the circle of radius 24 around (32, 32).
// Each probed pixel center lies at least 1 px from both arcs.
@(test)
corner_radius_is_clamped_to_half_the_shorter_side :: proc(t: ^testing.T) {
	list: draw.List
	draw.list_init(&list, 16)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {64, 64}, {0, 0, 255, 255})
	inst := draw.rect_instance({{8, 8}, {40, 40}}, {255, 0, 0, 255})
	inst.data = {24, 0, 0, 0}
	draw.push(&list, inst)
	img, err := gpu.capture_list(&list, nil)
	testing.expect_value(t, err, gpu.Error.None)
	if err != .None {return}
	defer delete(img.pixels)

	Probe :: struct {
		x, y:     int,
		expected: [4]u8,
	}
	probes := [?]Probe {
		// Inside the radius-16 arc, outside the radius-24 one.
		{13, 13, {255, 0, 0, 255}},
		{20, 9, {255, 0, 0, 255}},
		// Outside the radius-16 arc.
		{10, 10, {0, 0, 255, 255}},
		{9, 14, {0, 0, 255, 255}},
		// The three square corners.
		{39, 8, {255, 0, 0, 255}},
		{39, 39, {255, 0, 0, 255}},
		{8, 39, {255, 0, 0, 255}},
	}
	for probe in probes {
		i := (probe.y * img.width + probe.x) * 4
		got := [4]u8{img.pixels[i], img.pixels[i + 1], img.pixels[i + 2], img.pixels[i + 3]}
		close := true
		for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(probe.expected[c])) <= 1}
		testing.expectf(t, close, "pixel (%d, %d) is %v, expected %v", probe.x, probe.y, got, probe.expected)
	}
}
