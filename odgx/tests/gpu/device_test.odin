package gpu_test

import "core:testing"
import "trellis:gpu"

// 2^32 + 1 instances of 64 bytes: narrowed to 32 bits, the buffer would hold one.
@(test)
device_create_refuses_more_instances_than_its_buffer_can_hold :: proc(t: ^testing.T) {
	testing.expect_assert(t, "gpu.device_create: max_instances must lie in 0 ..= gpu.MAX_INSTANCES")
	d, err := gpu.device_create({adapter = .Software, max_instances = 4_294_967_297})
	testing.expectf(t, false, "device_create accepted max_instances = 4_294_967_297 and returned %v", err)
	if err == .None {gpu.device_destroy(d)}
}

// 2^21 instances of 64 bytes fill the 128 MiB every Direct3D 11 device can allocate.
@(test)
device_create_accepts_the_largest_supported_instance_count :: proc(t: ^testing.T) {
	d, err := gpu.device_create({adapter = .Software, max_instances = 2_097_152})
	testing.expect_value(t, err, gpu.Error.None)
	if err == .None {gpu.device_destroy(d)}
}
