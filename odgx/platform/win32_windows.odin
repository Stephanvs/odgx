#+private
package platform

import "base:runtime"
import win32 "core:sys/windows"
import "trellis:draw"
import "trellis:gpu"
import "trellis:ui"

WINDOW_CLASS :: "TrellisWindow"
WINDOW_STYLE :: win32.WS_OVERLAPPEDWINDOW
DEFAULT_WINDOW_SIZE :: ui.Logical{1280, 800}

// MsgWaitForMultipleObjects takes at most MAXIMUM_WAIT_OBJECTS - 1 handles besides the message queue.
MAX_WAITABLES :: 63

// Events from messages the OS sends outside pump wait here for the next pump.
// Past the limit they are dropped: each is a window state change that
// Window_Info already holds.
MAX_PENDING_EVENTS :: 32

Win32 :: struct {
	instance:      win32.HINSTANCE,
	// The window being created, so WM_NCCREATE can record its HWND.
	creating:      int,
	// Set only while pump dispatches messages.
	out:           ^[dynamic]Event_Out,
	pending:       [MAX_PENDING_EVENTS]Event_Out,
	pending_count: int,
	ctx:           runtime.Context,
}

_init_impl :: proc(p: ^Platform) -> Error {
	// Fails harmlessly when a manifest already declared the awareness.
	win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	b := new(Win32)
	if b == nil {return .Init_Failed}
	b.instance = win32.HINSTANCE(win32.GetModuleHandleW(nil))
	b.ctx = context
	class := win32.WNDCLASSEXW {
		cbSize        = size_of(win32.WNDCLASSEXW),
		lpfnWndProc   = window_proc,
		hInstance     = b.instance,
		hCursor       = win32.LoadCursorW(nil, win32.LPCWSTR(win32._IDC_ARROW)),
		lpszClassName = win32.L(WINDOW_CLASS),
	}
	if win32.RegisterClassExW(&class) == 0 {
		free(b)
		return .Init_Failed
	}
	p.backend = b
	return .None
}

_destroy_impl :: proc(p: ^Platform) {
	b := (^Win32)(p.backend)
	win32.UnregisterClassW(win32.L(WINDOW_CLASS), b.instance)
	free(b)
}

_window_open_impl :: proc(p: ^Platform, index: int, desc: ui.Window_Desc) -> Error {
	b := (^Win32)(p.backend)
	title := win32.utf8_to_wstring(desc.title, context.temp_allocator)
	b.creating = index
	hwnd := win32.CreateWindowExW(
		0,
		win32.L(WINDOW_CLASS),
		title,
		WINDOW_STYLE,
		win32.CW_USEDEFAULT,
		win32.CW_USEDEFAULT,
		win32.CW_USEDEFAULT,
		win32.CW_USEDEFAULT,
		nil,
		nil,
		b.instance,
		p,
	)
	if hwnd == nil {return .Window_Failed}

	state := &p.windows[index]
	state.native = hwnd
	dpi := win32.GetDpiForWindow(hwnd)
	state.info.scale = f32(dpi) / 96
	size := draw.to_target(desc.size if desc.size != {} else DEFAULT_WINDOW_SIZE, state.info.scale)
	frame := win32.RECT{0, 0, i32(size.x + 0.5), i32(size.y + 0.5)}
	win32.AdjustWindowRectExForDpi(&frame, WINDOW_STYLE, false, 0, dpi)
	flags: win32.UINT = win32.SWP_NOMOVE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE
	win32.SetWindowPos(hwnd, nil, 0, 0, frame.right - frame.left, frame.bottom - frame.top, flags)
	read_client_size(state)
	return .None
}

_window_show_impl :: proc(p: ^Platform, state: ^Window_State, activate: bool) {
	win32.ShowWindow(win32.HWND(state.native), win32.SW_SHOW if activate else win32.SW_SHOWNOACTIVATE)
	state.info.visible = true
}

_window_close_impl :: proc(p: ^Platform, closed: Window) {
	win32.DestroyWindow(win32.HWND(p.windows[closed - 1].native))
	b := (^Win32)(p.backend)
	kept := 0
	for event in b.pending[:b.pending_count] {
		if event.window == closed {continue}
		b.pending[kept] = event
		kept += 1
	}
	b.pending_count = kept
}

_surface_target_impl :: proc(state: ^Window_State) -> gpu.Target {
	return gpu.Hwnd_Target{hwnd = state.native}
}

_pump_impl :: proc(p: ^Platform, timeout_ms: i64, waitables: []rawptr, out: ^[dynamic]Event_Out, event_allocator: runtime.Allocator) {
	assert(len(waitables) <= MAX_WAITABLES, "platform.pump waits on at most 63 objects")
	b := (^Win32)(p.backend)
	b.out = out
	b.ctx = context
	defer b.out = nil
	had_pending := b.pending_count > 0
	append(out, ..b.pending[:b.pending_count])
	b.pending_count = 0

	handles: [MAX_WAITABLES]win32.HANDLE
	for waitable, i in waitables {handles[i] = win32.HANDLE(waitable)}
	msg: win32.MSG
	if !had_pending && !win32.PeekMessageW(&msg, nil, 0, 0, win32.PM_NOREMOVE) {
		timeout := win32.INFINITE if timeout_ms < 0 else win32.DWORD(min(timeout_ms, i64(win32.INFINITE - 1)))
		win32.MsgWaitForMultipleObjects(u32(len(waitables)), &handles[0], false, timeout, win32.QS_ALLINPUT)
	}
	for win32.PeekMessageW(&msg, nil, 0, 0, win32.PM_REMOVE) {
		win32.TranslateMessage(&msg)
		win32.DispatchMessageW(&msg)
	}
}

_now_ns_impl :: proc() -> i64 {
	frequency, counter: win32.LARGE_INTEGER
	win32.QueryPerformanceFrequency(&frequency)
	win32.QueryPerformanceCounter(&counter)
	seconds := i64(counter) / i64(frequency)
	rest := i64(counter) % i64(frequency)
	return seconds * 1_000_000_000 + rest * 1_000_000_000 / i64(frequency)
}

read_client_size :: proc(state: ^Window_State) {
	client: win32.RECT
	win32.GetClientRect(win32.HWND(state.native), &client)
	state.info.size = draw.to_logical({f32(client.right - client.left), f32(client.bottom - client.top)}, state.info.scale)
}

emit :: proc(b: ^Win32, w: Window, kind: ui.Window_Event_Kind) {
	event := Event_Out{window = w, event = ui.Window_Event{kind = kind}}
	if b.out != nil {
		append(b.out, event)
	} else if b.pending_count < MAX_PENDING_EVENTS {
		b.pending[b.pending_count] = event
		b.pending_count += 1
	}
}

window_proc :: proc "system" (hwnd: win32.HWND, msg: win32.UINT, wparam: win32.WPARAM, lparam: win32.LPARAM) -> win32.LRESULT {
	if msg == win32.WM_NCCREATE {
		create := (^win32.CREATESTRUCTW)(rawptr(uintptr(lparam)))
		win32.SetWindowLongPtrW(hwnd, win32.GWLP_USERDATA, win32.LONG_PTR(uintptr(create.lpCreateParams)))
		p := (^Platform)(create.lpCreateParams)
		creating := &p.windows[(^Win32)(p.backend).creating]
		creating.native = hwnd
		creating.info.scale = f32(win32.GetDpiForWindow(hwnd)) / 96
	}
	p := (^Platform)(rawptr(uintptr(win32.GetWindowLongPtrW(hwnd, win32.GWLP_USERDATA))))
	if p == nil {return win32.DefWindowProcW(hwnd, msg, wparam, lparam)}
	b := (^Win32)(p.backend)
	context = b.ctx
	w: Window
	for candidate, i in p.windows {
		if candidate.native == hwnd {w = Window(i + 1)}
	}
	if w == 0 {return win32.DefWindowProcW(hwnd, msg, wparam, lparam)}
	state := &p.windows[w - 1]

	switch msg {
	case win32.WM_CLOSE:
		// Closing is the host's decision: it calls window_close.
		emit(b, w, .Close_Requested)
		return 0
	case win32.WM_SIZE:
		state.info.occluded = wparam == win32.SIZE_MINIMIZED
		state.info.maximized = wparam == win32.SIZE_MAXIMIZED
		if !state.info.occluded {read_client_size(state)}
		emit(b, w, .Resized)
		return 0
	case win32.WM_DPICHANGED:
		state.info.scale = f32(win32.HIWORD(u32(wparam))) / 96
		suggested := (^win32.RECT)(rawptr(uintptr(lparam)))
		flags: win32.UINT = win32.SWP_NOZORDER | win32.SWP_NOACTIVATE
		win32.SetWindowPos(hwnd, nil, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top, flags)
		read_client_size(state)
		emit(b, w, .Scale_Changed)
		return 0
	case win32.WM_SETFOCUS:
		state.info.active = true
		emit(b, w, .Focus_Gained)
	case win32.WM_KILLFOCUS:
		state.info.active = false
		emit(b, w, .Focus_Lost)
	case win32.WM_ERASEBKGND:
		// The swap chain covers the client area; erasing would flash the class brush.
		return 1
	case win32.WM_PAINT:
		win32.ValidateRect(hwnd, nil)
		emit(b, w, .Exposed)
		return 0
	}
	return win32.DefWindowProcW(hwnd, msg, wparam, lparam)
}
