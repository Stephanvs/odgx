// gpu.simulate_device_loss exists only in a build with the define:
//   odin test tests/gpu -collection:trellis=. -define:TRELLIS_SIMULATE_DEVICE_LOSS=true -out:build/test-gpu-loss.exe
// Elsewhere this test logs that and returns.
package gpu_test

import "core:log"
import "core:testing"
import "trellis:draw"
import "trellis:gpu"

// Forces the next `times` calls to find the device lost, where the build has
// gpu.simulate_device_loss.
force_losses :: proc(times: int) {
	when gpu.SIMULATE_DEVICE_LOSS {gpu.simulate_device_loss(times)}
}

// Two losses: the next two calls report a lost device, whichever they are,
// and the calls after them work. Then one loss fails a device_create.
@(test)
a_simulated_loss_fails_the_next_calls_and_no_more :: proc(t: ^testing.T) {
	if !gpu.SIMULATE_DEVICE_LOSS {
		log.info("skipped: needs -define:TRELLIS_SIMULATE_DEVICE_LOSS=true")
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

	force_losses(2)
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Device_Lost)
	testing.expect_value(t, gpu.upload(d, &list), gpu.Status.Device_Lost)
	testing.expect_value(t, gpu.upload(d, &list), gpu.Status.Ok)
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
	img, capture_err := gpu.capture(d, s)
	if !testing.expect_value(t, capture_err, gpu.Error.None) {return}
	defer delete(img.pixels)
	testing.expect_value(t, [4]u8{img.pixels[0], img.pixels[1], img.pixels[2], img.pixels[3]}, [4]u8{0x20, 0x40, 0x60, 0xFF})

	force_losses(1)
	lost, lost_err := gpu.device_create({adapter = .Software})
	testing.expect_value(t, lost_err, gpu.Error.Device_Lost)
	testing.expect(t, lost == nil, "a lost device_create returns no device")
	again, again_err := gpu.device_create({adapter = .Software})
	testing.expect_value(t, again_err, gpu.Error.None)
	if again_err == .None {gpu.device_destroy(again)}
}
