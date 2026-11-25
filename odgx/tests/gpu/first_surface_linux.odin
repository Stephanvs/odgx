package gpu_test

import "core:testing"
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
