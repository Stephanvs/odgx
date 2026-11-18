package gpu_test

import "core:image"
import "core:log"
import "core:testing"
import "trellis:draw"
import "trellis:gpu"

// The two implementations of the shader contract that every probe runs
// through: this OS's backend on the software adapter, and the CPU reference.
Renderer :: enum {
	Capture_List,
	Reference_Render,
}

@(rodata)
RENDER := [Renderer]proc(list: ^draw.List, store: ^draw.Retained_Store) -> (image.Image, gpu.Error) {
	.Capture_List = proc(list: ^draw.List, store: ^draw.Retained_Store) -> (image.Image, gpu.Error) {return gpu.capture_list(list, store)},
	.Reference_Render = proc(list: ^draw.List, store: ^draw.Retained_Store) -> (image.Image, gpu.Error) {return gpu.reference_render(list, store)},
}

// One renderer's picture of a list. Pixel (x, y) has its center at (x + 0.5, y + 0.5).
Picture :: struct {
	renderer: Renderer,
	img:      image.Image,
}

// Draws `list` with `renderer`, its retained layers from `store`. The caller
// deletes the pixels.
render :: proc(t: ^testing.T, renderer: Renderer, list: ^draw.List, store: ^draw.Retained_Store = nil, loc := #caller_location) -> Picture {
	img, err := RENDER[renderer](list, store)
	testing.expectf(t, err == .None, "%v failed: %v", renderer, err, loc = loc)
	size := [2]int{img.width, img.height}
	testing.expectf(t, size == {int(list.size_px.x), int(list.size_px.y)}, "%v drew %v pixels for a list of %v", renderer, size, list.size_px, loc = loc)
	return {renderer, img}
}

// The RGBA of pixel (x, y).
pixel :: proc(p: Picture, x, y: int) -> [4]u8 {
	i := (y * p.img.width + x) * 4
	return {p.img.pixels[i], p.img.pixels[i + 1], p.img.pixels[i + 2], p.img.pixels[i + 3]}
}

// Passes when every channel is within `tolerance` of the expected value: blend
// units round differently between adapters.
expect_pixel :: proc(t: ^testing.T, p: Picture, x, y: int, expected: [4]u8, tolerance := 1, loc := #caller_location) {
	got := pixel(p, x, y)
	close := true
	for c in 0 ..< 4 {close &&= abs(int(got[c]) - int(expected[c])) <= tolerance}
	testing.expectf(t, close, "%v: pixel (%d, %d) is %v, expected %v", p.renderer, x, y, got, expected, loc = loc)
}

// Renders `list` with both renderers and expects every channel of every pixel
// to agree within GOLDEN_TOLERANCE. Logs the largest difference.
expect_renderers_agree :: proc(t: ^testing.T, scene: string, list: ^draw.List, store: ^draw.Retained_Store = nil, loc := #caller_location) {
	backend := render(t, .Capture_List, list, store, loc)
	defer delete(backend.img.pixels)
	reference := render(t, .Reference_Render, list, store, loc)
	defer delete(reference.img.pixels)
	if len(backend.img.pixels) != len(reference.img.pixels) || len(backend.img.pixels) == 0 {
		testing.expectf(t, false, "%s: the renderers return %d and %d bytes", scene, len(backend.img.pixels), len(reference.img.pixels), loc = loc)
		return
	}

	worst, worst_at, differing := 0, 0, 0
	for i in 0 ..< len(backend.img.pixels) {
		delta := abs(int(backend.img.pixels[i]) - int(reference.img.pixels[i]))
		if delta > worst {worst, worst_at = delta, i}
		if delta > GOLDEN_TOLERANCE {differing += 1}
	}
	x, y := worst_at / 4 % backend.img.width, worst_at / 4 / backend.img.width
	log.infof("%s: largest difference %d, at pixel (%d, %d): capture_list %v, reference_render %v", scene, worst, x, y, pixel(backend, x, y), pixel(reference, x, y))
	testing.expectf(
		t,
		differing == 0,
		"%s: %d channels differ by more than %d; the largest, %d, at pixel (%d, %d): capture_list %v, reference_render %v",
		scene,
		differing,
		GOLDEN_TOLERANCE,
		worst,
		x,
		y,
		pixel(backend, x, y),
		pixel(reference, x, y),
		loc = loc,
	)
}
