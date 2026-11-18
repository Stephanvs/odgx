#+private
package gpu

import "core:image"
import "trellis:draw"

_device_create :: proc(d: ^Device) -> Error {
	unimplemented()
}

_device_destroy :: proc(d: ^Device) {
	unimplemented()
}

_surface_create :: proc(d: ^Device, state: ^Surface_State) -> Error {
	unimplemented()
}

_surface_destroy :: proc(d: ^Device, state: ^Surface_State) {
	unimplemented()
}

_surface_resize :: proc(d: ^Device, state: ^Surface_State, size_px: [2]i32) -> Status {
	unimplemented()
}

_surface_waitable :: proc(d: ^Device, state: ^Surface_State) -> rawptr {
	return nil
}

_upload :: proc(d: ^Device, list: ^draw.List) -> Status {
	unimplemented()
}

_render :: proc(d: ^Device, state: ^Surface_State, list: ^draw.List) -> Status {
	unimplemented()
}

_capture :: proc(d: ^Device, state: ^Surface_State, allocator := context.allocator) -> (image.Image, Error) {
	unimplemented()
}
