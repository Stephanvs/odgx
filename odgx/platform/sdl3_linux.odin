#+private
package platform

import "base:runtime"
import "trellis:gpu"
import "trellis:ui"

_init_impl :: proc(p: ^Platform) -> Error {
	unimplemented()
}

_destroy_impl :: proc(p: ^Platform) {
	unimplemented()
}

_wake_impl :: proc "contextless" (p: ^Platform) {
	context = runtime.default_context()
	unimplemented()
}

_window_open_impl :: proc(p: ^Platform, index: int, desc: ui.Window_Desc) -> Error {
	unimplemented()
}

_window_show_impl :: proc(p: ^Platform, state: ^Window_State, activate: bool) {
	unimplemented()
}

_window_close_impl :: proc(p: ^Platform, closed: Window) {
	unimplemented()
}

_window_publish_impl :: proc(p: ^Platform, state: ^Window_State, out: ui.Window_Out) {
	unimplemented()
}

_window_act_impl :: proc(p: ^Platform, w: Window, action: ui.Window_Action) {
	unimplemented()
}

_window_info_impl :: proc(state: ^Window_State) -> Window_Info {
	unimplemented()
}

_os_settings_impl :: proc(p: ^Platform) -> ui.OS_Settings {
	unimplemented()
}

_clipboard_read_impl :: proc(p: ^Platform, allocator: runtime.Allocator) -> (text: string, ok: bool) {
	unimplemented()
}

_clipboard_write_impl :: proc(p: ^Platform, s: string) {
	unimplemented()
}

_surface_target_impl :: proc(state: ^Window_State) -> gpu.Target {
	unimplemented()
}

_pump_impl :: proc(p: ^Platform, timeout_ms: i64, waitables: []rawptr, out: ^[dynamic]Event_Out, event_allocator: runtime.Allocator) {
	unimplemented()
}

_now_ns_impl :: proc() -> i64 {
	unimplemented()
}

_process_start_ns_impl :: proc() -> i64 {
	unimplemented()
}

_window_refresh_impl :: proc(p: ^Platform, w: Window) -> rawptr {
	unimplemented()
}

_window_refreshed_impl :: proc(p: ^Platform, w: Window) -> bool {
	unimplemented()
}
