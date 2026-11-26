package platform

import "core:fmt"
import win32 "core:sys/windows"
import "odgx:ui"

// The file and folder dialog runs on the one thread that owns the windows.
// dialog_open only records the request, and pump runs it at its top level,
// between frames, where IFileOpenDialog.Show keeps the thread in the dialog's
// own message loop until the dialog ends. That loop dispatches the windows'
// messages, and the owner's MODAL_TIMER, the timer of live resize, calls
// Desc.on_modal_tick from it, so frames, wakes, and animation go on. A close
// reaches the dialog from such a frame: window_close of its owner,
// dialog_close, and destroy close it on this thread, through IFileDialog.Close
// and the WM_CLOSE of its close button, and mark what they wanted, and pump
// does that once Show has returned. Each tick tries the close again until
// Show has returned, since a dialog with no window yet may miss it.
//
// Everything here is private to the package except the test build's stand-in
// for Show, which a test drives (see Dialog_Stand_In).

// Where the platform's one dialog is.
@(private)
Dialog_Stage :: enum u8 {
	None,
	Requested, // dialog_open recorded it, and the next pump shows it
	Showing, // Show runs further up the stack, inside pump
}

// The platform's one file or folder dialog. Its strings are in Win32.allocator.
@(private)
Dialog :: struct {
	stage:  Dialog_Stage,
	window: Window, // whose answer it is; 0 once that window closed while it showed
	owner:  win32.HWND, // pump destroys it after Show when `window` closed meanwhile
	id:     ui.Id,
	pick:   ui.Dialog_Pick,
	title:  win32.wstring, // nil = the OS's title
	start:  win32.wstring, // nil = the OS's folder
	ended:  bool, // a close asked for it: it shows nothing more and answers Cancelled
	native: ^win32.IFileOpenDialog, // while Show runs, for Close
}

// What Show returns when the person cancels: HRESULT_FROM_WIN32(ERROR_CANCELLED).
@(private)
HRESULT_CANCELLED :: win32.HRESULT(-2147023673) // 0x800704C7

@(private)
_dialog_open_impl :: proc(p: ^Platform, w: Window, request: ui.Dialog_Open) -> Maybe(ui.Dialog_Outcome) {
	b := (^Win32)(p.backend)
	if b.dialog.stage != .None {return .Busy}
	if !enter_apartment(b) {return .Failed}
	b.dialog = {
		stage  = .Requested,
		window = w,
		owner  = win32.HWND(p.windows[w - 1].native),
		id     = request.id,
		pick   = request.pick,
	}
	if request.title != "" {b.dialog.title = win32.utf8_to_wstring(request.title, b.allocator)}
	if request.start != "" {b.dialog.start = win32.utf8_to_wstring(request.start, b.allocator)}
	return nil
}

@(private)
_dialog_close_impl :: proc(p: ^Platform) {
	end_dialog((^Win32)(p.backend))
}

// The shell's dialog needs a single-threaded apartment. This thread enters one
// at the first request and leaves it in destroy.
@(private)
enter_apartment :: proc(b: ^Win32) -> bool {
	if b.com {return true}
	entered := win32.CoInitializeEx(nil, win32.COINIT(u32(win32.COINIT.APARTMENTTHREADED) | u32(win32.COINIT.DISABLE_OLE1DDE)))
	if win32.FAILED(entered) {
		fmt.eprintfln("odgx: platform: no file dialog: CoInitializeEx(COINIT_APARTMENTTHREADED) failed with HRESULT 0x%08X; 0x80010106 means that the program entered another COM apartment here first", u32(entered))
		return false
	}
	b.com = true
	return true
}

// Ends the dialog: one not yet shown is never shown, and an open one closes,
// so Show returns soon after the message being dispatched is done.
@(private)
end_dialog :: proc(b: ^Win32) {
	d := &b.dialog
	if d.stage == .None || d.ended {return}
	d.ended = true
	try_close(d)
}

// One attempt to close the open dialog. Close ends a dialog that is still
// setting itself up, but one that shows stays open after a Close from a
// timer's message, as tests/platform/dialog_desktop measured. So the dialog's
// window also gets the WM_CLOSE its close button would send. Before the dialog
// has its window, both can do nothing, so modal_tick tries again on each tick
// until Show returns.
@(private)
try_close :: proc(d: ^Dialog) {
	when ODIN_TEST {
		s := &dialog_stand_in
		s.attempts += 1
		if s.windowless > 0 {s.windowless -= 1} else {s.closed = true}
	} else {
		if d.native == nil {return}
		d.native->Close(HRESULT_CANCELLED)
		window: ^IOleWindow
		if win32.FAILED(d.native->QueryInterface(IID_IOleWindow, (^rawptr)(&window))) {return}
		defer window->Release()
		hwnd: win32.HWND
		if win32.SUCCEEDED(window->GetWindow(&hwnd)) && hwnd != nil {win32.PostMessageW(hwnd, win32.WM_CLOSE, 0, 0)}
	}
}

// What the shell's dialog implements to give its own window. Odin's bindings
// have no IOleWindow.
@(private)
IOleWindow :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using Vtbl: ^IOleWindowVtbl,
}

@(private)
IOleWindowVtbl :: struct {
	using IUnknownVtbl:   win32.IUnknownVtbl,
	GetWindow:            proc "system" (this: ^IOleWindow, hwnd: ^win32.HWND) -> win32.HRESULT,
	ContextSensitiveHelp: proc "system" (this: ^IOleWindow, enter: win32.BOOL) -> win32.HRESULT,
}

@(private)
IID_IOleWindow := &win32.GUID{0x00000114, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}

// For window_close. A dialog of the window that is not shown yet is
// forgotten. One that shows is ended, and Show still holds the window: it
// stays, hidden, until pump destroys it after Show. Until then it keeps its
// window procedure and its timer, whose ticks try the close again, and it
// sends the application nothing (see window_proc). True when the caller must
// not destroy the window.
@(private)
keep_dialog_owner :: proc(b: ^Win32, w: Window, hwnd: win32.HWND) -> (kept: bool) {
	d := &b.dialog
	if d.window != w {return false}
	if d.stage == .Requested {
		forget_dialog(b)
		return false
	}
	// Marked first: hiding sends the window messages, and they must not reach the application.
	d.window = 0
	end_dialog(b)
	win32.ShowWindow(hwnd, win32.SW_HIDE)
	return true
}

@(private)
forget_dialog :: proc(b: ^Win32) {
	if b.dialog.title != nil {free(rawptr(b.dialog.title), b.allocator)}
	if b.dialog.start != nil {free(rawptr(b.dialog.start), b.allocator)}
	b.dialog = {}
}

// Shows the requested dialog and stays in its loop until it ends, then queues
// the answer if its window is still open, or destroys the window if it closed
// meanwhile. Only from the top level of pump, while b.out is set.
@(private)
run_dialog :: proc(b: ^Win32) {
	d := &b.dialog
	d.stage = .Showing
	paths := make([dynamic]string, b.event_allocator)
	outcome := ui.Dialog_Outcome.Cancelled if d.ended else show_dialog(d, &paths)
	if d.window != 0 {
		append(b.out, Event_Out{window = d.window, event = ui.Dialog_Event{id = d.id, outcome = outcome, paths = paths[:]}})
	} else {
		win32.DestroyWindow(d.owner)
	}
	forget_dialog(b)
}

// From CoCreateInstance to the last Release. Paths go into `paths`, whose
// allocator they share.
@(private)
show_dialog :: proc(d: ^Dialog, paths: ^[dynamic]string) -> ui.Dialog_Outcome {
	dialog: ^win32.IFileOpenDialog
	if win32.FAILED(win32.CoCreateInstance(win32.CLSID_FileOpenDialog, nil, win32.CLSCTX_INPROC_SERVER, win32.IID_IFileOpenDialog, (^rawptr)(&dialog))) {
		return .Failed
	}
	defer dialog->Release()

	options: win32.FILEOPENDIALOGOPTIONS
	dialog->GetOptions(&options)
	options |= win32.FOS_FORCEFILESYSTEM | win32.FOS_PATHMUSTEXIST
	switch d.pick {
	case .Folder:
		options |= win32.FOS_PICKFOLDERS
	case .File:
		options |= win32.FOS_FILEMUSTEXIST
	case .Files:
		options |= win32.FOS_FILEMUSTEXIST | win32.FOS_ALLOWMULTISELECT
	}
	if win32.FAILED(dialog->SetOptions(options)) {return .Failed}
	if d.title != nil {dialog->SetTitle(d.title)}
	if d.start != nil {
		folder: ^win32.IShellItem
		// A start folder that does not exist leaves the OS's choice.
		if win32.SUCCEEDED(win32.SHCreateItemFromParsingName(d.start, nil, win32.IID_IShellItem, (^rawptr)(&folder))) {
			dialog->SetFolder(folder)
			folder->Release()
		}
	}

	d.native = dialog
	win32.SetTimer(d.owner, MODAL_TIMER, win32.USER_TIMER_MINIMUM, nil)
	when ODIN_TEST {
		shown := stand_in_show(d)
	} else {
		shown := dialog->Show(d.owner)
	}
	win32.KillTimer(d.owner, MODAL_TIMER)
	d.native = nil
	if shown == HRESULT_CANCELLED {return .Cancelled}
	if win32.FAILED(shown) {return .Failed}

	when ODIN_TEST {
		for path in dialog_stand_in.paths[:min(len(dialog_stand_in.paths), ui.MAX_DIALOG_PATHS)] {
			bytes := make([]u8, len(path), paths.allocator)
			copy(bytes, path)
			append(paths, string(bytes))
		}
	} else {
		results: ^win32.IShellItemArray
		if win32.FAILED(dialog->GetResults(&results)) {return .Failed}
		defer results->Release()
		count: win32.DWORD
		results->GetCount(&count)
		for i in 0 ..< min(count, ui.MAX_DIALOG_PATHS) {
			item: ^win32.IShellItem
			if win32.FAILED(results->GetItemAt(i, &item)) {continue}
			name: win32.LPWSTR
			if win32.SUCCEEDED(item->GetDisplayName(.FILESYSPATH, &name)) {
				if path, err := win32.wstring_to_utf8(win32.wstring(name), -1, paths.allocator); err == nil {append(paths, path)}
				win32.CoTaskMemFree(name)
			}
			item->Release()
		}
	}
	return .Chosen if len(paths) > 0 else .Failed
}

when ODIN_TEST {
	// In a test build a loop of this file stands in for Show and its results,
	// so a test runs the real path of a dialog with nothing on the desktop. It
	// dispatches messages as Show's loop does, so the modal timer runs frames
	// in it, until a close ends it, as Close ends Show, or a test answers it
	// from such a frame. A test build of a platform also takes requests with
	// Desc.hidden set, since nothing is shown. One stand-in per process: the
	// tests that use it take turns.
	Dialog_Stand_In :: struct {
		answer:  Maybe(ui.Dialog_Outcome), // set to end the loop with this outcome; cleared when read
		paths:   []string, // what a Chosen answer carries, the first MAX_DIALOG_PATHS of them; the test's memory
		showing:    bool, // the loop runs
		shown:      int, // how many dialogs the loop has stood in for
		// How many attempts to close find no window, as the real dialog has
		// none while it sets itself up. The test sets it.
		windowless: int,
		attempts:   int, // how many times a close was tried
		closed:     bool, // a close reached the dialog's window, which ends the loop
	}

	dialog_stand_in: Dialog_Stand_In

	// About 15 s of modal timer ticks: a test whose frames never end the loop
	// gets Failed instead of hanging.
	@(private)
	STAND_IN_MAX_TICKS :: 1000

	@(private)
	stand_in_show :: proc(d: ^Dialog) -> win32.HRESULT {
		s := &dialog_stand_in
		s.shown += 1
		s.showing = true
		s.closed = false
		defer s.showing = false
		msg: win32.MSG
		for ticks := 0; ticks < STAND_IN_MAX_TICKS; {
			if s.closed {return HRESULT_CANCELLED}
			if answer, answered := s.answer.?; answered {
				s.answer = nil
				#partial switch answer {
				case .Chosen:
					return win32.S_OK
				case .Cancelled:
					return HRESULT_CANCELLED
				}
				return transmute(win32.HRESULT)u32(win32.E_FAIL)
			}
			if win32.GetMessageW(&msg, nil, 0, 0) <= 0 {break}
			if msg.message == win32.WM_TIMER {ticks += 1}
			win32.TranslateMessage(&msg)
			win32.DispatchMessageW(&msg)
		}
		return transmute(win32.HRESULT)u32(win32.E_FAIL)
	}
}
