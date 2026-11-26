package gpu_test

import "core:testing"
import "odgx:draw"
import "odgx:gpu"

// On OpenGL the first surface makes the device's context and every object in
// it. A first surface that fails leaves the device as it was before, so the same
// call again does the whole work again and fails the way the first did. A mono
// atlas wider than any driver allows makes it fail.
@(test)
a_failed_first_surface_leaves_the_device_as_it_was :: proc(t: ^testing.T) {
	d, err := gpu.device_create({adapter = .Software, mono_page_size = 99_999})
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	_, first := gpu.surface_create(d, gpu.Offscreen_Target{{2, 2}}, {2, 2})
	_, retry := gpu.surface_create(d, gpu.Offscreen_Target{{2, 2}}, {2, 2})
	testing.expectf(t, first != .None, "the first surface was made, with a mono atlas of 99,999 texels a side")
	testing.expect_value(t, retry, first)
}

// A first surface whose framebuffer fails, one wider than any driver allows,
// leaves the device as it was too: the atlas upload given before it is still
// kept, and a first surface after it draws that upload.
@(test)
a_failed_first_framebuffer_keeps_the_work_given_before_it :: proc(t: ^testing.T) {
	d, err := gpu.device_create({adapter = .Software, color_page_size = 8, color_pages = 1, max_instances = 8})
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	list: draw.List
	draw.list_init(&list, 8)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {1, 1}, {255, 0, 0, 255})
	green := [4]u8{0, 255, 0, 255}
	append(&list.uploads, draw.Texture_Upload{atlas = .Color, page = 0, rect = {7, 7, 1, 1}, pixels = green[:], stride = 4})
	if !testing.expect_value(t, gpu.upload(d, &list), gpu.Status.Ok) {return}

	_, wide := gpu.surface_create(d, gpu.Offscreen_Target{{100_000, 1}}, {100_000, 1})
	testing.expect(t, wide != .None, "a framebuffer 100,000 pixels wide was made")
	surface, retry := gpu.surface_create(d, gpu.Offscreen_Target{{1, 1}}, {1, 1})
	if !testing.expect_value(t, retry, gpu.Error.None) {return}

	draw.list_reset(&list, {1, 1}, {255, 0, 0, 255})
	draw.push(&list, draw.sprite_instance({{0, 0}, {1, 1}}, {7.0 / 8, 7.0 / 8, 1, 1}, 0, {255, 255, 255, 255}, .Image))
	if !testing.expect_value(t, gpu.render(d, surface, &list), gpu.Status.Ok) {return}
	img, capture_err := gpu.capture(d, surface)
	if !testing.expect_value(t, capture_err, gpu.Error.None) {return}
	defer delete(img.pixels)
	testing.expect_value(t, [4]u8{img.pixels[0], img.pixels[1], img.pixels[2], img.pixels[3]}, green)
}
