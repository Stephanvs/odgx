package gpu_test

import "core:log"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"

// A frame whose command buffer failed on the GPU, which Metal reports only
// when the CPU next waits for it, cannot be captured. The capture reports the
// lost device, as a capture on Direct3D 11 does once its device is removed,
// and the loss stays for the next render to report too.
@(test)
a_capture_of_a_frame_that_failed_reports_the_loss :: proc(t: ^testing.T) {
	if !gpu.SIMULATE_DEVICE_LOSS {
		log.info("skipped: needs -define:ODGX_SIMULATE_DEVICE_LOSS=true")
		return
	}
	d, device_err := gpu.device_create({adapter = .Software})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	s, surface_err := gpu.surface_create(d, gpu.Offscreen_Target{{8, 8}}, {8, 8})
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {8, 8}, draw.hex(0x204060FF))
	testing.expect_value(t, gpu.upload(d, &list), gpu.Status.Ok)
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)

	when gpu.SIMULATE_DEVICE_LOSS {gpu.simulate_failed_command_buffers(1)}
	img, capture_err := gpu.capture(d, s)
	testing.expect_value(t, capture_err, gpu.Error.Device_Lost)
	delete(img.pixels)
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Device_Lost)
}
