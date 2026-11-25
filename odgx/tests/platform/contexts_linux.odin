package platform_test

// The GL contexts of two devices in one thread: a window device draws through
// the platform's context and an offscreen device through one of its own. Each
// test reads back what the window drew.

import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:platform"

@(private = "file")
RED :: [4]u8{255, 0, 0, 255}
@(private = "file")
GREEN :: [4]u8{0, 255, 0, 255}
@(private = "file")
BLUE :: [4]u8{0, 0, 255, 255}

@(private = "file")
Window_Device :: struct {
	device:  ^gpu.Device,
	surface: gpu.Surface,
	size_px: [2]i32,
}

@(private = "file")
window_size_px :: proc(f: ^Fixture) -> [2]i32 {
	info := platform.window_info(&f.p, f.w)
	size := draw.to_target(info.size, info.scale)
	return {i32(size.x + 0.5), i32(size.y + 0.5)}
}

// The RGBA of the first pixel of the window's last frame.
@(private = "file")
first_pixel :: proc(t: ^testing.T, device: ^gpu.Device, surface: gpu.Surface) -> [4]u8 {
	img, err := gpu.capture(device, surface)
	if !testing.expect_value(t, err, gpu.Error.None) {return {}}
	defer delete(img.pixels)
	return {img.pixels[0], img.pixels[1], img.pixels[2], img.pixels[3]}
}

// A window frame, a capture on another device, a window frame, and a readback
// of the second window frame: once with the other device still alive at the
// second frame, and once with it destroyed before, as capture_list does.
@(test)
a_capture_on_another_device_leaves_the_window_drawing :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	device, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(device)
	size_px := window_size_px(&f)
	surface, surface_err := gpu.surface_create(device, platform.surface_target(&f.p, f.w), size_px)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	list, small: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	draw.list_init(&small, 4)
	defer draw.list_destroy(&small)

	for keep_other_device in ([2]bool{true, false}) {
		draw.list_reset(&list, size_px, draw.Color(RED))
		testing.expect_value(t, gpu.render(device, surface, &list), gpu.Status.Ok)

		draw.list_reset(&small, {2, 2}, draw.Color(BLUE))
		other: ^gpu.Device
		captured: [4]u8
		if keep_other_device {
			err: gpu.Error
			other, err = gpu.device_create({adapter = .Software})
			if !testing.expect_value(t, err, gpu.Error.None) {return}
			s, other_err := gpu.surface_create(other, gpu.Offscreen_Target{{2, 2}}, {2, 2})
			testing.expect_value(t, other_err, gpu.Error.None)
			if other_err == .None {
				testing.expect_value(t, gpu.render(other, s, &small), gpu.Status.Ok)
				captured = first_pixel(t, other, s)
			}
		} else {
			img, err := gpu.capture_list(&small, nil)
			testing.expect_value(t, err, gpu.Error.None)
			if err == .None {
				captured = {img.pixels[0], img.pixels[1], img.pixels[2], img.pixels[3]}
				delete(img.pixels)
			}
		}
		testing.expectf(t, captured == BLUE, "keep the other device %v: the capture read %v", keep_other_device, captured)

		draw.list_reset(&list, size_px, draw.Color(GREEN))
		testing.expect_value(t, gpu.render(device, surface, &list), gpu.Status.Ok)
		got := first_pixel(t, device, surface)
		testing.expectf(t, got == GREEN, "keep the other device %v: the window frame after the capture reads %v", keep_other_device, got)
		if other != nil {gpu.device_destroy(other)}
	}
}

// What the Direct3D backend allows before a first surface, the OpenGL one
// allows too: a retained layer synced and an atlas upload made before the
// window's surface exists draw in that surface's first frame.
@(test)
work_before_the_first_surface_draws_in_the_window :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	device, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(device)

	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, layer_err := draw.retained_create(&store, 1)
	if !testing.expect_value(t, layer_err, draw.Error.None) {return}
	draw.retained_write(&store, layer, 0, []draw.Instance{draw.rect_instance({{0, 0}, {4, 4}}, draw.Color(GREEN))})
	testing.expect_value(t, gpu.retained_sync(device, &store), gpu.Status.Ok)

	texel := BLUE
	uploads: draw.List
	draw.list_init(&uploads, 1)
	defer draw.list_destroy(&uploads)
	draw.list_reset(&uploads, {1, 1}, draw.Color(RED))
	append(&uploads.uploads, draw.Texture_Upload{atlas = .Color, page = 0, rect = {0, 0, 1, 1}, pixels = texel[:], stride = 4})
	testing.expect_value(t, gpu.upload(device, &uploads), gpu.Status.Ok)

	size_px := window_size_px(&f)
	surface, surface_err := gpu.surface_create(device, platform.surface_target(&f.p, f.w), size_px)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, size_px, draw.Color(RED))
	draw.push_retained(&list, &store, layer, 0, 0)
	draw.push(&list, draw.sprite_instance({{8, 0}, {9, 1}}, {0, 0, 1.0 / 1024, 1.0 / 1024}, 0, {255, 255, 255, 255}, .Image))
	testing.expect_value(t, gpu.render(device, surface, &list), gpu.Status.Ok)

	img, err := gpu.capture(device, surface)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	at :: proc(pixels: []u8, width, x, y: int) -> [4]u8 {
		i := (y * width + x) * 4
		return {pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]}
	}
	testing.expectf(t, at(img.pixels[:], img.width, 1, 1) == GREEN, "the retained layer drew %v", at(img.pixels[:], img.width, 1, 1))
	testing.expectf(t, at(img.pixels[:], img.width, 8, 0) == BLUE, "the uploaded texel drew %v", at(img.pixels[:], img.width, 8, 0))
	testing.expectf(t, at(img.pixels[:], img.width, 12, 0) == RED, "the clear color is %v", at(img.pixels[:], img.width, 12, 0))
}

// A first surface whose framebuffer fails leaves the device unbound, so a
// window surface after it binds the device to the platform's context and
// draws, as it would on a fresh device.
@(test)
a_failed_first_framebuffer_leaves_the_device_free_for_a_window :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	device, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(device)
	_, wide := gpu.surface_create(device, gpu.Offscreen_Target{{100_000, 1}}, {100_000, 1})
	testing.expect(t, wide != .None, "a framebuffer 100,000 pixels wide was made")

	size_px := window_size_px(&f)
	surface, surface_err := gpu.surface_create(device, platform.surface_target(&f.p, f.w), size_px)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, size_px, draw.Color(GREEN))
	testing.expect_value(t, gpu.render(device, surface, &list), gpu.Status.Ok)
	testing.expect_value(t, first_pixel(t, device, surface), GREEN)
}
