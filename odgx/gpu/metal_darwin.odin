#+private
package gpu

import "core:image"
import "trellis:draw"

_device_create_impl :: proc(d: ^Device) -> Error {
	unimplemented()
}

_device_destroy_impl :: proc(d: ^Device) {
	unimplemented()
}

_surface_create_impl :: proc(d: ^Device, state: ^Surface_State) -> Error {
	unimplemented()
}

_surface_destroy_impl :: proc(d: ^Device, state: ^Surface_State) {
	unimplemented()
}

_surface_resize_impl :: proc(d: ^Device, state: ^Surface_State, size_px: [2]i32) -> Status {
	unimplemented()
}

_surface_waitable_impl :: proc(d: ^Device, state: ^Surface_State) -> rawptr {
	return nil
}

_upload_impl :: proc(d: ^Device, list: ^draw.List) -> Status {
	unimplemented()
}

_render_impl :: proc(d: ^Device, state: ^Surface_State, list: ^draw.List) -> Status {
	unimplemented()
}

_capture_impl :: proc(d: ^Device, state: ^Surface_State, allocator := context.allocator) -> (image.Image, Error) {
	unimplemented()
}
