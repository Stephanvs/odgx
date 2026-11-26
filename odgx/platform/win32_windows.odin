#+private
package platform

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import win32 "core:sys/windows"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"

foreign import user32 "system:User32.lib"

@(default_calling_convention = "system")
foreign user32 {
	GetDoubleClickTime :: proc() -> win32.UINT ---
	// INFINITE when the caret does not blink.
	GetCaretBlinkTime :: proc() -> win32.UINT ---
}

// How often clipboard_read and clipboard_write try to open a clipboard that
// another program holds open, a millisecond apart.
CLIPBOARD_TRIES :: 5

DWM_CLOAKED_SHELL :: 0x2
DWM_CLOAKED_INHERITED :: 0x4

WINDOW_CLASS :: "OdgxWindow"
WINDOW_STYLE :: win32.WS_OVERLAPPEDWINDOW
DEFAULT_WINDOW_SIZE :: ui.Logical{1280, 800}
DEFAULT_MIN_SIZE :: ui.Logical{360, 240}

// MsgWaitForMultipleObjects takes at most MAXIMUM_WAIT_OBJECTS - 1 handles
// besides the message queue, and the wake event and the timeout's timer are two
// of them.
MAX_WAITABLES :: 61

// Messages one pump dispatches at most. The rest wait for the next pump, which
// then does not block.
MAX_MESSAGES_PER_PUMP :: 4096

// The timer that keeps frames coming while Windows runs its size or move loop,
// or the loop of a file dialog.
MODAL_TIMER :: 1

// Input events from messages handled outside pump, kept for the next pump. In
// practice only a lost capture's releases and a pointer leave arrive there.
MAX_PENDING_INPUT :: 64

Win32 :: struct {
	instance:          win32.HINSTANCE,
	// Auto-reset: a wake that comes while no pump waits ends the next wait.
	wake_event:        win32.HANDLE,
	// Ends pump's wait at its timeout. A wait's own timeout ends on a tick of the
	// system timer, 15.6 ms apart unless something raised its resolution: a 50 ms
	// timeout measured 55.8 to 62.2 ms, and this timer 50.1 to 50.5 ms. A
	// high-resolution timer changes no system-wide setting. Nil where Windows has
	// none (before Windows 10 1803), and the wait's own timeout serves.
	timer:             win32.HANDLE,
	// Owns what clipboard_write puts on the clipboard: a message-only window,
	// so it works with no window open.
	clipboard_owner:   win32.HWND,
	// The window being created, so WM_NCCREATE can record its HWND.
	creating:          int,
	windows:           [MAX_WINDOWS]Win32_Window,
	// The one file dialog, of any window; see dialog_windows.odin.
	dialog:            Dialog,
	// This thread is in the single-threaded COM apartment the dialog entered.
	com:               bool,
	// destroy ran in a frame inside the dialog's loop: pump frees the rest once
	// Show has returned.
	destroyed:         bool,
	// Until then, the platform that the dialog's owner finds in its window
	// data, since destroy clears the caller's: it runs no modal tick of the
	// application, only the attempts to close.
	remains:           Platform,
	// Set only while pump dispatches messages.
	out:               ^[dynamic]Event_Out,
	event_allocator:   runtime.Allocator,
	// Events from messages the OS sends outside pump, per window, for the next
	// pump. A set, so a repeat merges into the first and none is ever dropped.
	pending:           [MAX_WINDOWS]bit_set[ui.Window_Event_Kind],
	// In arrival order. Their text lives in `allocator` until pump moves it.
	pending_input:     [MAX_PENDING_INPUT]Event_Out,
	pending_input_len: int,
	cursors:           [ui.Cursor]win32.HCURSOR,
	wheel_lines:       u32, // per vertical notch; WHEEL_PAGESCROLL scrolls a page
	wheel_chars:       u32, // per horizontal notch
	allocator:         runtime.Allocator,
	ctx:               runtime.Context,
}

// What the OS side keeps per window, beside its Window_State.
Win32_Window :: struct {
	chrome:         ui.Chrome,
	min_size:       ui.Logical, // of the client area
	pointer:        ui.Logical, // where the pointer was last seen, for a leave or a lost capture
	pointer_inside: bool,
	tracking:       bit_set[Tracking], // the area TrackMouseEvent watches for a leave
	held:           bit_set[ui.Mouse_Button], // pressed inside the window; the window holds the capture while any is
	caption_press:  ui.Hit_Zone, // the caption button a left press began on; Client while there is none
	high_surrogate: u16, // the first half of a character that arrives in two WM_CHAR messages
	in_size_move:   bool, // between WM_ENTERSIZEMOVE and WM_EXITSIZEMOVE
	composing:      bool, // an input method shows a composition that is neither committed nor cancelled
	refresh:        ^Refresh_Clock, // started by the first window_refresh
}

Tracking :: enum u8 {
	Client,
	Non_Client,
}

_init_impl :: proc(p: ^Platform) -> Error {
	// Fails harmlessly when a manifest already declared the awareness.
	win32.SetProcessDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	b := new(Win32)
	if b == nil {return .Init_Failed}
	b.instance = win32.HINSTANCE(win32.GetModuleHandleW(nil))
	b.allocator = context.allocator
	b.ctx = context
	read_wheel_settings(b)
	// Windows has no grab hand, so dragging content shows the move arrows.
	cursor_names := [ui.Cursor]rawptr {
		.Arrow       = win32._IDC_ARROW,
		.Pointer     = win32._IDC_HAND,
		.Text        = win32._IDC_IBEAM,
		.Resize_EW   = win32._IDC_SIZEWE,
		.Resize_NS   = win32._IDC_SIZENS,
		.Grab        = win32._IDC_SIZEALL,
		.Grabbing    = win32._IDC_SIZEALL,
		.Not_Allowed = win32._IDC_NO,
	}
	for name, cursor in cursor_names {b.cursors[cursor] = win32.LoadCursorW(nil, win32.LPCWSTR(name))}
	b.wake_event = win32.CreateEventW(nil, false, false, nil)
	if b.wake_event == nil {
		free(b)
		return .Init_Failed
	}
	b.timer = win32.CreateWaitableTimerExW(nil, nil, win32.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, win32.TIMER_ALL_ACCESS)
	class := win32.WNDCLASSEXW {
		cbSize        = size_of(win32.WNDCLASSEXW),
		lpfnWndProc   = window_proc,
		hInstance     = b.instance,
		hCursor       = win32.LoadCursorW(nil, win32.LPCWSTR(win32._IDC_ARROW)),
		lpszClassName = win32.L(WINDOW_CLASS),
	}
	if win32.RegisterClassExW(&class) == 0 {
		// A class of the same name that is still registered is not ours to use:
		// its window procedure is another one.
		fmt.eprintfln("odgx: platform: cannot register the window class %s (error %d)", WINDOW_CLASS, win32.GetLastError())
		win32.CloseHandle(b.wake_event)
		if b.timer != nil {win32.CloseHandle(b.timer)}
		free(b)
		return .Init_Failed
	}
	b.clipboard_owner = win32.CreateWindowExW(0, win32.L("STATIC"), nil, 0, 0, 0, 0, 0, win32.HWND_MESSAGE, nil, b.instance, nil)
	p.backend = b
	return .None
}

// destroy has closed every window, which ended the dialog if one was open.
_destroy_impl :: proc(p: ^Platform) {
	b := (^Win32)(p.backend)
	if b.dialog.stage == .Showing {
		b.destroyed = true
		b.remains = {backend = b}
		win32.SetWindowLongPtrW(b.dialog.owner, win32.GWLP_USERDATA, win32.LONG_PTR(uintptr(&b.remains)))
		return
	}
	free_backend(b)
}

free_backend :: proc(b: ^Win32) {
	discard_pending_input(b)
	if b.clipboard_owner != nil {win32.DestroyWindow(b.clipboard_owner)}
	win32.UnregisterClassW(win32.L(WINDOW_CLASS), b.instance)
	win32.CloseHandle(b.wake_event)
	if b.timer != nil {win32.CloseHandle(b.timer)}
	if b.com {win32.CoUninitialize()}
	free(b, b.allocator)
}

_window_info_impl :: proc(state: ^Window_State) -> Window_Info {
	hwnd := win32.HWND(state.native)
	// Cloaked by the shell: on another virtual desktop. The platform's own
	// cloak, before window_show, does not count: the first frame is drawn then.
	cloaked: u32
	win32.DwmGetWindowAttribute(hwnd, u32(win32.DWMWINDOWATTRIBUTE.DWMWA_CLOAKED), &cloaked, size_of(cloaked))
	state.info.occluded = bool(win32.IsIconic(hwnd)) || cloaked & (DWM_CLOAKED_SHELL | DWM_CLOAKED_INHERITED) != 0
	return state.info
}

_os_settings_impl :: proc(p: ^Platform) -> ui.OS_Settings {
	blink := GetCaretBlinkTime()
	return {
		double_click_ms = i64(GetDoubleClickTime()),
		// Logical pixels are pixels at 96 DPI.
		drag_threshold  = f32(win32.GetSystemMetricsForDpi(win32.SM_CXDRAG, 96)),
		caret_blink_ms  = -1 if blink == win32.INFINITE else i64(blink),
	}
}

open_clipboard :: proc(owner: win32.HWND) -> bool {
	for try in 0 ..< CLIPBOARD_TRIES {
		if win32.OpenClipboard(owner) {return true}
		if try + 1 < CLIPBOARD_TRIES {win32.Sleep(1)}
	}
	return false
}

_clipboard_read_impl :: proc(p: ^Platform, allocator: runtime.Allocator) -> (text: string, ok: bool) {
	b := (^Win32)(p.backend)
	if !open_clipboard(b.clipboard_owner) {return "", false}
	defer win32.CloseClipboard()
	handle := win32.GetClipboardData(win32.CF_UNICODETEXT)
	if handle == nil {return "", false}
	data := ([^]u16)(win32.GlobalLock(win32.HGLOBAL(handle)))
	if data == nil {return "", false}
	defer win32.GlobalUnlock(win32.HGLOBAL(handle))
	units := data[:win32.GlobalSize(handle) / 2]
	for unit, i in units {
		if unit == 0 {
			units = units[:i]
			break
		}
	}
	crlf, err := win32.utf16_to_utf8(units, context.temp_allocator)
	if err != nil {return "", false}
	lf, allocated := strings.replace_all(crlf, "\r\n", "\n", allocator)
	return lf if allocated else strings.clone(crlf, allocator), true
}

_clipboard_write_impl :: proc(p: ^Platform, s: string) {
	b := (^Win32)(p.backend)
	lines, _ := strings.replace_all(s, "\n", "\r\n", context.temp_allocator)
	units := win32.utf8_to_utf16(lines, context.temp_allocator)
	// GMEM_MOVEABLE, as the clipboard requires; it owns the memory once SetClipboardData succeeds.
	memory := win32.GlobalAlloc(win32.GMEM_MOVEABLE, uint(len(units) + 1) * 2)
	if memory == nil {return}
	data := ([^]u16)(win32.GlobalLock(win32.HGLOBAL(memory)))
	copy(data[:len(units)], units)
	data[len(units)] = 0
	win32.GlobalUnlock(win32.HGLOBAL(memory))
	if !open_clipboard(b.clipboard_owner) {
		win32.GlobalFree(memory)
		return
	}
	defer win32.CloseClipboard()
	win32.EmptyClipboard()
	if win32.SetClipboardData(win32.CF_UNICODETEXT, win32.HANDLE(memory)) == nil {win32.GlobalFree(memory)}
}

_wake_impl :: proc "contextless" (p: ^Platform) {
	win32.SetEvent((^Win32)(p.backend).wake_event)
}

_window_open_impl :: proc(p: ^Platform, index: int, desc: ui.Window_Desc) -> Error {
	b := (^Win32)(p.backend)
	title := win32.utf8_to_wstring(desc.title, context.temp_allocator)
	b.creating = index
	b.windows[index] = {
		chrome   = desc.chrome,
		min_size = desc.min_size if desc.min_size != {} else DEFAULT_MIN_SIZE,
	}
	style := WINDOW_STYLE | (win32.WS_MAXIMIZE if desc.maximized else 0)
	hwnd := win32.CreateWindowExW(
		0,
		win32.L(WINDOW_CLASS),
		title,
		style,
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

	// Hidden and cloaked until window_show. A visible window gets a taskbar
	// button even while cloaked (the shell asks it for WM_GETICON), so it stays
	// hidden until the host has its first frame.
	cloak := win32.BOOL(true)
	win32.DwmSetWindowAttribute(hwnd, u32(win32.DWMWINDOWATTRIBUTE.DWMWA_CLOAK), &cloak, size_of(cloak))
	// The frame and the system menu match the dark UI. ui has no light theme to ask for.
	dark := win32.BOOL(true)
	win32.DwmSetWindowAttribute(hwnd, u32(win32.DWMWINDOWATTRIBUTE.DWMWA_USE_IMMERSIVE_DARK_MODE), &dark, size_of(dark))
	dpi := win32.GetDpiForWindow(hwnd)
	state.info.scale = f32(dpi) / 96
	size := window_size_for_client(draw.to_target(desc.size if desc.size != {} else DEFAULT_WINDOW_SIZE, state.info.scale), desc.chrome, dpi)
	// The size it restores to. A maximized window keeps WS_MAXIMIZE and has
	// its maximized size already, so the first frame is drawn at that size.
	placement := win32.WINDOWPLACEMENT{length = size_of(win32.WINDOWPLACEMENT)}
	win32.GetWindowPlacement(hwnd, &placement)
	placement.rcNormalPosition.right = placement.rcNormalPosition.left + size.x
	placement.rcNormalPosition.bottom = placement.rcNormalPosition.top + size.y
	placement.showCmd = u32(win32.SW_HIDE)
	win32.SetWindowPlacement(hwnd, &placement)
	state.info.maximized = bool(win32.IsZoomed(hwnd))
	read_client_size(state)
	// The state published so far is the zero one, in which no text field has focus.
	ImmAssociateContextEx(hwnd, nil, 0)
	return .None
}

_window_publish_impl :: proc(p: ^Platform, state: ^Window_State, out: ui.Window_Out) {
	b := (^Win32)(p.backend)
	hwnd := win32.HWND(state.native)
	// Otherwise WM_SETCURSOR applies it when the pointer next moves.
	if out.cursor != state.published.cursor && cursor_in_client(hwnd) {win32.SetCursor(b.cursors[out.cursor])}
	if out.ime == state.published.ime {return}
	if out.ime.active != state.published.ime.active {
		ImmAssociateContextEx(hwnd, nil, IACE_DEFAULT if out.ime.active else 0)
	}
	if out.ime.active {place_ime_windows(hwnd, out.ime.caret, state.info.scale)}
}

// The composition starts at the caret, and the candidate list sits below it
// without covering it.
place_ime_windows :: proc(hwnd: win32.HWND, caret: ui.Rect, scale: f32) {
	himc := ImmGetContext(hwnd)
	if himc == nil {return}
	defer ImmReleaseContext(hwnd, himc)
	r := draw.rect_to_target(caret, scale)
	area := win32.RECT{i32(math.floor(r.min.x)), i32(math.floor(r.min.y)), i32(math.ceil(r.max.x)), i32(math.ceil(r.max.y))}
	composition := COMPOSITIONFORM{dwStyle = CFS_POINT, ptCurrentPos = {area.left, area.top}}
	ImmSetCompositionWindow(himc, &composition)
	candidates := CANDIDATEFORM{dwStyle = CFS_EXCLUDE, ptCurrentPos = {area.left, area.bottom}, rcArea = area}
	ImmSetCandidateWindow(himc, &candidates)
}

_window_show_impl :: proc(p: ^Platform, state: ^Window_State, activate: bool) {
	set_show_state(p, state, .Show if activate else .Show_Inactive)
}

// What window_show, window_act, and the system commands ask of a window's show
// state.
Show_Request :: enum u8 {
	Show,
	Show_Inactive,
	Minimize,
	Maximize,
	Restore,
}

// What ShowWindow does for each request when the platform is not hidden.
// SW_SHOWNA and SW_SHOW keep a maximized window maximized.
@(rodata)
SHOW_COMMANDS := [Show_Request]i32 {
	.Show          = win32.SW_SHOW,
	.Show_Inactive = win32.SW_SHOWNA,
	.Minimize      = win32.SW_MINIMIZE,
	.Maximize      = win32.SW_MAXIMIZE,
	.Restore       = win32.SW_RESTORE,
}

// How a hidden window is moved: never shown, activated, or raised.
HIDDEN_MOVE :: win32.SWP_NOACTIVATE | win32.SWP_NOZORDER | win32.SWP_NOOWNERZORDER | win32.SWP_FRAMECHANGED

// The one place that changes whether a window shows, and its minimized and
// maximized state, and the only reader of Desc.hidden. ShowWindow shows a
// hidden window, and SW_MINIMIZE activates the next one, so a hidden window
// takes its state from its style bits and a SetWindowPos instead, as Windows
// gives a window created hidden with WS_MAXIMIZE.
set_show_state :: proc(p: ^Platform, state: ^Window_State, request: Show_Request) {
	hwnd := win32.HWND(state.native)
	if !p.desc.hidden {
		win32.ShowWindow(hwnd, SHOW_COMMANDS[request])
		if request == .Show || request == .Show_Inactive {
			cloak := win32.BOOL(false)
			win32.DwmSetWindowAttribute(hwnd, u32(win32.DWMWINDOWATTRIBUTE.DWMWA_CLOAK), &cloak, size_of(cloak))
			state.info.visible = true
		}
		return
	}
	style := win32.GetWindowLongPtrW(hwnd, win32.GWL_STYLE)
	switch request {
	case .Show, .Show_Inactive:
	case .Minimize:
		win32.SetWindowLongPtrW(hwnd, win32.GWL_STYLE, style | win32.LONG_PTR(win32.WS_MINIMIZE))
		win32.SetWindowPos(hwnd, nil, 0, 0, 0, 0, HIDDEN_MOVE | win32.SWP_NOMOVE | win32.SWP_NOSIZE)
	case .Maximize, .Restore:
		// Windows refuses to clear WS_MINIMIZE through SetWindowLongPtrW: only
		// ShowWindow ends the minimized state, and it would show the window.
		if win32.IsIconic(hwnd) {
			fmt.eprintfln("odgx: platform: a hidden window cannot leave the minimized state without being shown, so the %v is dropped", request)
			return
		}
		if request == .Maximize {
			// Before the move, so Windows keeps the size it restores to.
			win32.SetWindowLongPtrW(hwnd, win32.GWL_STYLE, style | win32.LONG_PTR(win32.WS_MAXIMIZE))
			r := maximized_rect(hwnd, state.info.scale)
			win32.SetWindowPos(hwnd, nil, r.left, r.top, r.right - r.left, r.bottom - r.top, HIDDEN_MOVE)
		} else {
			// Read while the window is still maximized: after that Windows
			// reports the maximized size as the one it restores to.
			placement := win32.WINDOWPLACEMENT {
				length = size_of(win32.WINDOWPLACEMENT),
			}
			win32.GetWindowPlacement(hwnd, &placement)
			win32.SetWindowLongPtrW(hwnd, win32.GWL_STYLE, style & ~win32.LONG_PTR(win32.WS_MAXIMIZE))
			placement.showCmd = u32(win32.SW_HIDE)
			win32.SetWindowPlacement(hwnd, &placement)
		}
	}
}

// Where Windows puts a maximized window: over the work area of its display,
// hanging off each edge by its resize border.
maximized_rect :: proc(hwnd: win32.HWND, scale: f32) -> win32.RECT {
	info := win32.MONITORINFO {
		cbSize = size_of(win32.MONITORINFO),
	}
	win32.GetMonitorInfoW(win32.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST), &info)
	border := frame_thickness(scale)
	work := info.rcWork
	return {work.left - border, work.top - border, work.right + border, work.bottom + border}
}

_window_act_impl :: proc(p: ^Platform, w: Window, action: ui.Window_Action) {
	state := &p.windows[w - 1]
	#partial switch _ in action {
	case ui.Minimize_Window:
		set_show_state(p, state, .Minimize)
	case ui.Toggle_Maximize:
		set_show_state(p, state, .Restore if win32.IsZoomed(win32.HWND(state.native)) else .Maximize)
	case ui.Close_Window:
		// The same request as the system's close button: the host decides.
		emit((^Win32)(p.backend), w, .Close_Requested)
	}
}

// What a click on a caption button of the custom frame does. Windows answers
// HTMINBUTTON and friends with buttons of its own, which would paint over the
// UI, so the platform takes the press and acts on the release.
caption_button_clicked :: proc(p: ^Platform, w: Window, zone: ui.Hit_Zone) {
	#partial switch zone {
	case .Minimize:
		_window_act_impl(p, w, ui.Minimize_Window{})
	case .Maximize:
		_window_act_impl(p, w, ui.Toggle_Maximize{})
	case .Close:
		_window_act_impl(p, w, ui.Close_Window{})
	}
}

// The window size whose client area is `client` physical pixels at `dpi`. The
// custom frame keeps the side and bottom borders, outside what is drawn, and
// gives the top border to the client area.
window_size_for_client :: proc(client: [2]f32, chrome: ui.Chrome, dpi: u32) -> [2]i32 {
	frame := win32.RECT{0, 0, i32(client.x + 0.5), i32(client.y + 0.5)}
	win32.AdjustWindowRectExForDpi(&frame, WINDOW_STYLE, false, 0, dpi)
	if chrome == .Custom {frame.top = 0}
	return {frame.right - frame.left, frame.bottom - frame.top}
}

// The height of the resize border: what the custom frame keeps of the top
// edge for resizing, and what a maximized window hangs off the screen.
frame_thickness :: proc(scale: f32) -> i32 {
	dpi := u32(scale * 96 + 0.5)
	return win32.GetSystemMetricsForDpi(win32.SM_CYFRAME, dpi) + win32.GetSystemMetricsForDpi(win32.SM_CXPADDEDBORDER, dpi)
}

@(rodata)
HIT_CODES := [ui.Hit_Zone]win32.LRESULT {
	.Client   = win32.HTCLIENT,
	.Caption  = win32.HTCAPTION,
	.Minimize = win32.HTMINBUTTON,
	.Maximize = win32.HTMAXBUTTON,
	.Close    = win32.HTCLOSE,
}

_window_close_impl :: proc(p: ^Platform, closed: Window) {
	b := (^Win32)(p.backend)
	if clock := b.windows[closed - 1].refresh; clock != nil {stop_refresh_clock(clock)}
	hwnd := win32.HWND(p.windows[closed - 1].native)
	if !keep_dialog_owner(b, closed, hwnd) {win32.DestroyWindow(hwnd)}
	b.pending[closed - 1] = {}
	kept := 0
	for event in b.pending_input[:b.pending_input_len] {
		if event.window == closed {
			free_event_text(event.event, b.allocator)
		} else {
			b.pending_input[kept] = event
			kept += 1
		}
	}
	b.pending_input_len = kept
	b.windows[closed - 1] = {}
}

_surface_target_impl :: proc(state: ^Window_State) -> gpu.Target {
	return gpu.Hwnd_Target{hwnd = state.native}
}

_pump_impl :: proc(p: ^Platform, timeout_ms: i64, waitables: []rawptr, out: ^[dynamic]Event_Out, event_allocator: runtime.Allocator) {
	assert(len(waitables) <= MAX_WAITABLES, "platform.pump waits on at most 61 objects")
	b := (^Win32)(p.backend)
	b.out = out
	b.event_allocator = event_allocator
	b.ctx = context
	start := len(out)
	for event in b.pending_input[:b.pending_input_len] {
		append(out, Event_Out{window = event.window, event = event_with_text_in(event.event, event_allocator, b.allocator)})
	}
	b.pending_input_len = 0
	for &kinds, i in b.pending {
		for kind in kinds {append(out, Event_Out{window = Window(i + 1), event = ui.Window_Event{kind = kind}})}
		kinds = {}
	}
	// Between frames, and never inside a frame: frames run inside the dialog's
	// loop, and the first of them reads what was pending before it opened.
	showed := b.dialog.stage == .Requested
	if showed {
		run_dialog(b)
		if b.destroyed {
			free_backend(b)
			return
		}
	}

	handles: [MAX_WAITABLES + 2]win32.HANDLE
	handles[0] = b.wake_event
	for waitable, i in waitables {handles[i + 1] = win32.HANDLE(waitable)}
	count := len(waitables) + 1
	msg: win32.MSG
	// The wait only reports messages that arrived after the queue was last
	// looked at, so a message already queued must skip it. The look itself
	// delivers what other threads sent, even when it finds nothing posted, and
	// an event that delivery emitted must skip it too. So must a pump that
	// showed a dialog: frames inside it may have changed what the caller waits for.
	queued := win32.PeekMessageW(&msg, nil, 0, 0, win32.PM_NOREMOVE)
	if !queued && len(out) == start && !showed {
		timeout := win32.INFINITE if timeout_ms < 0 else win32.DWORD(min(timeout_ms, i64(win32.INFINITE - 1)))
		// Setting the timer also clears a signal left from a wait that ended sooner.
		due := win32.LARGE_INTEGER(-i64(timeout) * 10_000) // relative, in 100 ns units
		if timeout != win32.INFINITE && timeout > 0 && b.timer != nil && win32.SetWaitableTimerEx(b.timer, &due, 0, nil, nil, nil, 0) {
			handles[count] = b.timer
			count += 1
			timeout = win32.INFINITE
		}
		win32.MsgWaitForMultipleObjects(u32(count), &handles[0], false, timeout, win32.QS_ALLINPUT)
	}
	for _ in 0 ..< MAX_MESSAGES_PER_PUMP {
		if !win32.PeekMessageW(&msg, nil, 0, 0, win32.PM_REMOVE) {break}
		win32.TranslateMessage(&msg)
		win32.DispatchMessageW(&msg)
	}
	b.out = nil
}

// Lets the host run due frames while Windows holds the thread in a loop of its
// own. Only from inside pump: elsewhere the host is already running.
modal_tick :: proc(p: ^Platform) {
	b := (^Win32)(p.backend)
	if b.dialog.stage == .Showing && b.dialog.ended {try_close(&b.dialog)}
	if b.out != nil && p.desc.on_modal_tick != nil {p.desc.on_modal_tick(p.desc.user)}
}

_now_ns_impl :: proc "contextless" () -> i64 {
	frequency, counter: win32.LARGE_INTEGER
	win32.QueryPerformanceFrequency(&frequency)
	win32.QueryPerformanceCounter(&counter)
	seconds := i64(counter) / i64(frequency)
	rest := i64(counter) % i64(frequency)
	return seconds * 1_000_000_000 + rest * 1_000_000_000 / i64(frequency)
}

// The creation time is wall-clock time, so the process's age is measured on
// that clock and subtracted from now_ns.
_process_start_ns_impl :: proc() -> i64 {
	created, exited, kernel, user, now: win32.FILETIME
	win32.GetProcessTimes(win32.GetCurrentProcess(), &created, &exited, &kernel, &user)
	win32.GetSystemTimePreciseAsFileTime(&now)
	ticks :: proc(t: win32.FILETIME) -> i64 {return i64(t.dwHighDateTime) << 32 | i64(t.dwLowDateTime)}
	return _now_ns_impl() - (ticks(now) - ticks(created)) * 100
}

read_client_size :: proc(state: ^Window_State) {
	client: win32.RECT
	win32.GetClientRect(win32.HWND(state.native), &client)
	state.info.size = draw.to_logical({f32(client.right - client.left), f32(client.bottom - client.top)}, state.info.scale)
}

emit :: proc(b: ^Win32, w: Window, kind: ui.Window_Event_Kind) {
	if b.out != nil {
		append(b.out, Event_Out{window = w, event = ui.Window_Event{kind = kind}})
	} else {
		b.pending[w - 1] += {kind}
	}
}

// Where an input event's text is allocated: the pump's event allocator, or
// the platform's own while no pump runs.
text_allocator :: proc(b: ^Win32) -> runtime.Allocator {
	return b.event_allocator if b.out != nil else b.allocator
}

emit_input :: proc(b: ^Win32, w: Window, event: ui.Event) {
	if b.out != nil {
		append(b.out, Event_Out{window = w, event = event})
		return
	}
	if b.pending_input_len == MAX_PENDING_INPUT {
		// The policy on ui.Limits: a debug build stops here, a release build drops the event.
		when ODIN_DEBUG {panic("platform: more than MAX_PENDING_INPUT input events arrived between two pumps")}
		free_event_text(event, b.allocator)
		return
	}
	b.pending_input[b.pending_input_len] = {window = w, event = event}
	b.pending_input_len += 1
}

event_text :: proc(event: ^ui.Event) -> ^string {
	#partial switch &e in event {
	case ui.Key_Event:
		return &e.text
	case ui.Text_Event:
		return &e.text
	case ui.Ime_Event:
		return &e.text
	}
	return nil
}

event_with_text_in :: proc(event: ui.Event, to, from: runtime.Allocator) -> ui.Event {
	moved := event
	if text := event_text(&moved); text != nil && text^ != "" {
		old := text^
		text^ = strings.clone(old, to)
		delete(old, from)
	}
	return moved
}

free_event_text :: proc(event: ui.Event, allocator: runtime.Allocator) {
	event := event
	if text := event_text(&event); text != nil && text^ != "" {delete(text^, allocator)}
}

discard_pending_input :: proc(b: ^Win32) {
	for event in b.pending_input[:b.pending_input_len] {free_event_text(event.event, b.allocator)}
	b.pending_input_len = 0
}

read_wheel_settings :: proc(b: ^Win32) {
	b.wheel_lines, b.wheel_chars = 3, 3
	win32.SystemParametersInfoW(win32.SPI_GETWHEELSCROLLLINES, 0, &b.wheel_lines, 0)
	win32.SystemParametersInfoW(win32.SPI_GETWHEELSCROLLCHARS, 0, &b.wheel_chars, 0)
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
	// The owner of an open dialog that was closed: its timer goes on trying
	// the close, and nothing else reaches the application.
	if hwnd == b.dialog.owner && b.dialog.window == 0 {
		if msg == win32.WM_TIMER && wparam == MODAL_TIMER {
			modal_tick(p)
			return 0
		}
		return win32.DefWindowProcW(hwnd, msg, wparam, lparam)
	}
	w: Window
	for &candidate, i in p.windows {
		if candidate.native == hwnd {w = Window(i + 1)}
	}
	if w == 0 {return win32.DefWindowProcW(hwnd, msg, wparam, lparam)}
	state := &p.windows[w - 1]
	if result, handled := input_message(p, w, hwnd, msg, wparam, lparam); handled {return result}

	switch msg {
	case win32.WM_SETTINGCHANGE:
		read_wheel_settings(b)
	case win32.WM_SYSCOMMAND:
		// Alt alone, F10, or an Alt mnemonic would put the window in menu mode
		// on a menu nobody sees, which swallows the next key. Alt+Space still
		// opens the system menu.
		if wparam & 0xFFF0 == win32.SC_KEYMENU && lparam != ' ' {return 0}
		// A double-click on the caption, the system menu, or another program
		// asks for these. DefWindowProc would call ShowWindow, which shows a
		// hidden window and activates it, so they go through the one gate.
		switch wparam & 0xFFF0 {
		case win32.SC_MINIMIZE:
			set_show_state(p, state, .Minimize)
			return 0
		case win32.SC_MAXIMIZE:
			set_show_state(p, state, .Maximize)
			return 0
		case win32.SC_RESTORE:
			set_show_state(p, state, .Restore)
			return 0
		}
	case win32.WM_NCCALCSIZE:
		if wparam == 0 || b.windows[w - 1].chrome != .Custom {break}
		params := (^win32.NCCALCSIZE_PARAMS)(rawptr(uintptr(lparam)))
		top := params.rgrc[0].top
		win32.DefWindowProcW(hwnd, msg, wparam, lparam)
		params.rgrc[0].top = top
		// Maximized, the window hangs off every edge of the screen by its border.
		if win32.IsZoomed(hwnd) {params.rgrc[0].top += frame_thickness(state.info.scale)}
		return 0
	case win32.WM_NCHITTEST:
		if b.windows[w - 1].chrome != .Custom {break}
		// The side and bottom borders are still Windows' own.
		if hit := win32.DefWindowProcW(hwnd, msg, wparam, lparam); hit != win32.HTCLIENT {return hit}
		point := win32.POINT{win32.GET_X_LPARAM(lparam), win32.GET_Y_LPARAM(lparam)}
		win32.ScreenToClient(hwnd, &point)
		if !win32.IsZoomed(hwnd) && point.y < frame_thickness(state.info.scale) {return win32.HTTOP}
		return HIT_CODES[zone_at(&state.published, draw.to_logical({f32(point.x), f32(point.y)}, state.info.scale))]
	case win32.WM_SETCURSOR:
		// Elsewhere (a resize border) DefWindowProc picks the cursor.
		if win32.LOWORD(lparam) == win32.HTCLIENT {
			win32.SetCursor(b.cursors[state.published.cursor])
			return 1
		}
	case win32.WM_GETMINMAXINFO:
		// The frame around the client area, as it is now: it differs per chrome and per scale.
		window, client: win32.RECT
		win32.GetWindowRect(hwnd, &window)
		win32.GetClientRect(hwnd, &client)
		frame := [2]i32{(window.right - window.left) - client.right, (window.bottom - window.top) - client.bottom}
		min_size := draw.to_target(b.windows[w - 1].min_size, state.info.scale)
		limits := (^win32.MINMAXINFO)(rawptr(uintptr(lparam)))
		limits.ptMinTrackSize = {i32(min_size.x + 0.5) + frame.x, i32(min_size.y + 0.5) + frame.y}
		return 0
	case win32.WM_CLOSE:
		// Closing is the host's decision: it calls window_close.
		emit(b, w, .Close_Requested)
		return 0
	case win32.WM_SIZE:
		state.info.maximized = wparam == win32.SIZE_MAXIMIZED
		// A minimized window keeps the size it will come back at.
		if wparam != win32.SIZE_MINIMIZED {read_client_size(state)}
		emit(b, w, .Resized)
		// The new size is presented before Windows draws the next step of the drag.
		if b.windows[w - 1].in_size_move {modal_tick(p)}
		return 0
	case win32.WM_ENTERSIZEMOVE:
		b.windows[w - 1].in_size_move = true
		win32.SetTimer(hwnd, MODAL_TIMER, win32.USER_TIMER_MINIMUM, nil)
	case win32.WM_EXITSIZEMOVE:
		b.windows[w - 1].in_size_move = false
		win32.KillTimer(hwnd, MODAL_TIMER)
	case win32.WM_TIMER:
		if wparam == MODAL_TIMER {
			modal_tick(p)
			return 0
		}
	case win32.WM_GETDPISCALEDSIZE:
		// Windows would scale the frame as if it had the system caption. The
		// answer keeps the client area's logical size under the window's own frame.
		dpi := u32(wparam)
		size := window_size_for_client(draw.to_target(state.info.size, f32(dpi) / 96), b.windows[w - 1].chrome, dpi)
		(^win32.SIZE)(rawptr(uintptr(lparam)))^ = {size.x, size.y}
		return 1
	case win32.WM_DPICHANGED:
		state.info.scale = f32(win32.HIWORD(u32(wparam))) / 96
		suggested := (^win32.RECT)(rawptr(uintptr(lparam)))
		flags: win32.UINT = win32.SWP_NOZORDER | win32.SWP_NOACTIVATE
		win32.SetWindowPos(hwnd, nil, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top, flags)
		read_client_size(state)
		// The caret did not move in logical pixels, so publishing would not move it.
		if state.published.ime.active {place_ime_windows(hwnd, state.published.ime.caret, state.info.scale)}
		emit(b, w, .Scale_Changed)
		return 0
	case win32.WM_SETFOCUS:
		state.info.active = true
		emit(b, w, .Focus_Gained)
	case win32.WM_KILLFOCUS:
		state.info.active = false
		// The releases of keys held now go to the window that gains focus.
		emit_input(b, w, ui.Key_Event{mods = {}, time_ns = _now_ns_impl()})
		emit(b, w, .Focus_Lost)
	case win32.WM_ERASEBKGND:
		// The swap chain covers the client area; erasing would flash the class brush.
		return 1
	case win32.WM_PAINT:
		win32.ValidateRect(hwnd, nil)
		emit(b, w, .Exposed)
		if b.windows[w - 1].in_size_move {modal_tick(p)}
		return 0
	}
	return win32.DefWindowProcW(hwnd, msg, wparam, lparam)
}
