package ui_test

import "core:testing"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

Nothing :: struct {}

// x, y, width, height in logical px.
Box :: [4]f32

// Runs `build` once in a 400 x 300 window and returns the rects of every box
// with `role`, in paint order.
layout_of :: proc(build: proc(cx: ^ui.Context, _: ^Nothing), role: ui.Role, scale: f32 = 1) -> []Box {
	h: uitest.Harness
	fixtures.init(&h, {size = {400, 300}, scale = scale})
	defer uitest.destroy(&h)
	nothing: Nothing
	uitest.run(&h, &nothing, build)
	return rects_of(&h, role)
}

rects_of :: proc(h: ^uitest.Harness, role: ui.Role) -> []Box {
	nodes := uitest.find_all(h, {role = role})
	out := make([]Box, len(nodes), context.temp_allocator)
	for n, i in nodes {out[i] = {n.rect.min.x, n.rect.min.y, n.rect.max.x - n.rect.min.x, n.rect.max.y - n.rect.min.y}}
	return out
}

expect_boxes :: proc(t: ^testing.T, got: []Box, want: []Box, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "%d boxes, want %d: %v", len(got), len(want), got, loc = loc) {return}
	for g, i in got {
		for k in 0 ..< 4 {
			if abs(g[k] - want[i][k]) > 0.01 {
				testing.expectf(t, false, "box %d is %v, want %v", i, g, want[i], loc = loc)
				break
			}
		}
	}
}
