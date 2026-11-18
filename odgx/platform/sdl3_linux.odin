#+private
package platform

import "base:runtime"
import "trellis:gpu"
import "trellis:ui"

_init :: proc(p: ^Platform) -> Error {
	unimplemented()
}

_destroy :: proc(p: ^Platform) {
	unimplemented()
}

_window_open :: proc(p: ^Platform, index: int, desc: ui.Window_Desc) -> Error {
	unimplemented()
}

_window_show :: proc(p: ^Platform, state: ^Window_State, activate: bool) {
	unimplemented()
}

_window_close :: proc(p: ^Platform, state: ^Window_State) {
	unimplemented()
}

_surface_target :: proc(state: ^Window_State) -> gpu.Target {
	unimplemented()
}

_pump :: proc(p: ^Platform, timeout_ms: i64, waitables: []rawptr, out: ^[dynamic]Event_Out, event_allocator: runtime.Allocator) {
	unimplemented()
}

_now_ns :: proc() -> i64 {
	unimplemented()
}
