package gpu_test

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import "trellis:gpu"

// What the notify callback of a creation saw.
Ready_Probe :: struct {
	creation: ^gpu.Device_Creation, // atomic: stored once device_create_start has returned
	asked:    bool, // atomic
	ready:    bool,
}

// A host that the creating thread wakes asks device_create_ready at once. The
// creation must count as ready by then, or the host goes back to sleep with
// nothing left to wake it, however the two threads are scheduled.
@(test)
a_creation_is_ready_before_its_thread_notifies :: proc(t: ^testing.T) {
	probe: Ready_Probe
	creation := gpu.device_create_start({adapter = .Software}, proc "contextless" (data: rawptr) {
		probe := (^Ready_Probe)(data)
		for intrinsics.atomic_load(&probe.creation) == nil {intrinsics.cpu_relax()}
		context = runtime.default_context()
		probe.ready = gpu.device_create_ready(probe.creation)
		intrinsics.atomic_store(&probe.asked, true)
	}, &probe)
	if !testing.expect(t, creation != nil, "device_create_start allocated the creation") {return}
	intrinsics.atomic_store(&probe.creation, creation)
	d, err := gpu.device_create_finish(creation)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	gpu.device_destroy(d)
	testing.expect(t, intrinsics.atomic_load(&probe.asked), "the creating thread called notify")
	testing.expect(t, probe.ready, "device_create_ready was false inside notify: a host woken by it would sleep on")
}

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
