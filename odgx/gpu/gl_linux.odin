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

_surface_move_impl :: proc(from: ^Device, old: ^Surface_State, to: ^Device, state: ^Surface_State) -> Error {
	unimplemented()
}

_surface_destroy_impl :: proc(d: ^Device, state: ^Surface_State) {
	unimplemented()
}

_surface_resize_impl :: proc(d: ^Device, state: ^Surface_State, size_px: [2]i32) -> Status {
	unimplemented()
}

_upload_impl :: proc(d: ^Device, list: ^draw.List) -> Status {
	unimplemented()
}

_layer_create_impl :: proc(d: ^Device, state: ^Layer_State) -> Status {
	unimplemented()
}

_layer_destroy_impl :: proc(d: ^Device, state: ^Layer_State) {
	unimplemented()
}

_layer_write_impl :: proc(d: ^Device, state: ^Layer_State, first: int, instances: []draw.Instance) -> Status {
	unimplemented()
}

_render_impl :: proc(d: ^Device, state: ^Surface_State, list: ^draw.List) -> Status {
	unimplemented()
}

_capture_impl :: proc(d: ^Device, state: ^Surface_State, allocator := context.allocator) -> (image.Image, Error) {
	unimplemented()
}
