#+private
package platform

import "base:runtime"
import "core:strings"
import "core:sync"
import win32 "core:sys/windows"
import "odgx:ui"

// The file and folder dialog behind dialog_open. IFileOpenDialog.Show is
// modal: it runs a message loop of its own until the person chooses. So it
// runs on a thread of its own, in a single-threaded apartment as the shell
// requires, owned by the window. The window's thread keeps pumping and drawing;
// Windows disables the owner, so the person reaches the dialog and not the
// window behind it. The thread stores its answer and rings the wake event, and
// the next pump delivers it.
//
// What the dialog's thread owns: its COM objects, and a share of its
// Dialog_Job. The window's thread holds the other share, and whichever lets go
// last frees the job with everything in it: the strings, the paths, the
// thread's handle, and the job's own handle to the wake event.
//
// What it touches that the window's thread made, and why each stays valid:
// - The wake event, through the job's own handle from DuplicateHandle. An
//   event lives while any handle to it is open, so destroy closing the
//   platform's handle leaves the thread's event alive until the job is freed.
// - The owner window, which Show disables and owns the dialog by. The window's
//   thread destroys a window that has a dialog only once the job is `done`,
//   which the thread publishes after Show has returned, and after which it
//   never touches the window again. Until then a closed window is parked: it
//   is hidden, cut off from the platform (window_proc hands its messages to
//   DefWindowProc), and kept in Win32.parked. pump destroys each parked
//   window whose job is done. destroy waits DIALOG_CLOSE_WAIT_MS for the rest
//   and then leaves any window whose job is still not done to the process,
//   undestroyed, so the thread can still use it.
//
// Closing a window cancels its dialog. The thread shows nothing once it sees
// the cancellation, and while the window is parked, every pump and destroy's
// wait tell the dialog windows of its thread to close. A message the thread
// sends the owner, as Show does when it disables it, wakes the pump.

foreign import user32_dialog "system:User32.lib"

@(default_calling_convention = "system")
foreign user32_dialog {
	EnumThreadWindows :: proc(thread_id: win32.DWORD, callback: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL, lparam: win32.LPARAM) -> win32.BOOL ---
}

// What Show returns when the person cancels: HRESULT_FROM_WIN32(ERROR_CANCELLED).
HRESULT_CANCELLED :: win32.HRESULT(-2147023673) // 0x800704C7

// How long destroy waits for the dialogs of closed windows to close. The wait
// delivers the messages their threads send the windows meanwhile.
DIALOG_CLOSE_WAIT_MS :: 2000

// What RegisterClassExW fails with while the class is still registered.
ERROR_CLASS_ALREADY_EXISTS :: 1410

// One dialog. The window and the thread both own it, and the last to let go
// frees it, so a window that closes never depends on the thread finishing.
Dialog_Job :: struct {
	owner:     win32.HWND,
	id:        ui.Id,
	pick:      ui.Dialog_Pick,
	title:     win32.wstring, // nil = the OS's title
	start:     win32.wstring, // nil = the OS's folder
	wake:      win32.HANDLE, // the job's own handle to the platform's wake event
	thread:    win32.HANDLE,
	thread_id: win32.DWORD,
	owners:    i32, // atomic
	cancelled: bool, // atomic: the window closed; the thread shows nothing more
	done:      bool, // atomic: outcome and paths are written, and the thread no longer touches `owner`
	outcome:   ui.Dialog_Outcome,
	paths:     [dynamic]string, // in the heap allocator
}

_dialog_open_impl :: proc(p: ^Platform, w: Window, request: ui.Dialog_Open) -> Maybe(ui.Dialog_Outcome) {
	b := (^Win32)(p.backend)
	win := &b.windows[w - 1]
	if win.dialog != nil {return .Busy}
	heap := runtime.heap_allocator()
	job := new(Dialog_Job, heap)
	if job == nil {return .Failed}
	job^ = {
		owner  = win32.HWND(p.windows[w - 1].native),
		id     = request.id,
		pick   = request.pick,
		owners = 2,
		paths  = make([dynamic]string, heap),
	}
	process := win32.GetCurrentProcess()
	if !win32.DuplicateHandle(process, b.wake_event, process, &job.wake, 0, false, win32.DUPLICATE_SAME_ACCESS) {
		job.owners = 1
		release_dialog(job)
		return .Failed
	}
	if request.title != "" {job.title = win32.utf8_to_wstring(request.title, heap)}
	if request.start != "" {job.start = win32.utf8_to_wstring(request.start, heap)}
	job.thread = win32.CreateThread(nil, 0, dialog_thread, job, 0, &job.thread_id)
	if job.thread == nil {
		job.owners = 1
		release_dialog(job)
		return .Failed
	}
	win.dialog = job
	return nil
}

// Moves each finished dialog's answer into `out`, its paths copied with
// `allocator`, and finishes the dialogs of closed windows.
deliver_dialogs :: proc(b: ^Win32, out: ^[dynamic]Event_Out, allocator: runtime.Allocator) {
	for &win, i in b.windows {
		job := win.dialog
		if job == nil || !sync.atomic_load(&job.done) {continue}
		paths := make([]string, len(job.paths), allocator)
		for path, n in job.paths {paths[n] = strings.clone(path, allocator)}
		append(out, Event_Out{window = Window(i + 1), event = ui.Dialog_Event{id = job.id, outcome = job.outcome, paths = paths}})
		win.dialog = nil
		release_dialog(job)
	}
	finish_parked(b)
}

// Cancels the window's dialog, if it has one, as the window closes. Returns
// true when the dialog's thread may still use the window: the window is then
// parked, and the caller must not destroy it.
cancel_dialog :: proc(b: ^Win32, win: ^Win32_Window, hwnd: win32.HWND) -> (parked: bool) {
	job := win.dialog
	if job == nil {return false}
	win.dialog = nil
	sync.atomic_store(&job.cancelled, true)
	if sync.atomic_load(&job.done) {
		release_dialog(job)
		return false
	}
	// Cut off first: hiding sends the window messages, and they are no longer the platform's.
	win32.SetWindowLongPtrW(hwnd, win32.GWLP_USERDATA, 0)
	win32.ShowWindow(hwnd, win32.SW_HIDE)
	EnumThreadWindows(job.thread_id, close_dialog_window, 0)
	for &slot in b.parked {
		if slot == nil {
			slot = job
			return true
		}
	}
	// No room: the process keeps the window, and the thread frees the job.
	release_dialog(job)
	return true
}

// Destroys each parked window whose dialog's thread is done, and tells the
// dialogs of the others to close: a dialog may not have existed the last time.
finish_parked :: proc(b: ^Win32) {
	for &job in b.parked {
		if job == nil {continue}
		if sync.atomic_load(&job.done) {
			win32.DestroyWindow(job.owner)
			release_dialog(job)
			job = nil
		} else {
			EnumThreadWindows(job.thread_id, close_dialog_window, 0)
		}
	}
}

// For destroy: waits up to DIALOG_CLOSE_WAIT_MS for the threads of parked
// windows, then leaves the windows of those still running to the process.
// A thread sends its owner messages while its dialog closes (re-enabling it,
// for one), so the wait delivers sent messages, or both threads would wait on
// each other.
abandon_parked :: proc(b: ^Win32) {
	deadline := _now_ns_impl() + DIALOG_CLOSE_WAIT_MS * 1_000_000
	for {
		finish_parked(b)
		threads: [len(b.parked)]win32.HANDLE
		count: u32
		for job in b.parked {
			if job == nil {continue}
			threads[count] = job.thread
			count += 1
		}
		left_ms := (deadline - _now_ns_impl()) / 1_000_000
		if count == 0 || left_ms <= 0 {break}
		win32.MsgWaitForMultipleObjects(count, &threads[0], false, win32.DWORD(min(left_ms, 50)), win32.QS_SENDMESSAGE)
		msg: win32.MSG
		win32.PeekMessageW(&msg, nil, 0, 0, win32.PM_NOREMOVE | win32.PM_QS_SENDMESSAGE)
	}
	for &job in b.parked {
		if job == nil {continue}
		release_dialog(job)
		job = nil
	}
}

// Only the dialog's own windows: COM keeps a hidden window on the thread too.
close_dialog_window :: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL {
	class: [16]u16
	n := win32.GetClassNameW(hwnd, &class[0], len(class))
	if string16_is(class[:n], "#32770") {win32.PostMessageW(hwnd, win32.WM_CLOSE, 0, 0)}
	return true
}

string16_is :: proc "contextless" (s: []u16, ascii: string) -> bool {
	if len(s) != len(ascii) {return false}
	for c, i in s {
		if c != u16(ascii[i]) {return false}
	}
	return true
}

release_dialog :: proc "contextless" (job: ^Dialog_Job) {
	if sync.atomic_sub(&job.owners, 1) != 1 {return}
	context = runtime.default_context()
	heap := runtime.heap_allocator()
	if job.thread != nil {win32.CloseHandle(job.thread)}
	if job.wake != nil {win32.CloseHandle(job.wake)}
	for path in job.paths {delete(path, heap)}
	delete(job.paths)
	if job.title != nil {free(rawptr(job.title), heap)}
	if job.start != nil {free(rawptr(job.start), heap)}
	free(job, heap)
}

dialog_thread :: proc "system" (parameter: rawptr) -> win32.DWORD {
	job := (^Dialog_Job)(parameter)
	context = runtime.default_context()
	context.allocator = runtime.heap_allocator()
	job.outcome = show_dialog(job)
	sync.atomic_store(&job.done, true)
	when ODIN_TEST {if dialog_hold != nil {dialog_hold(.Before_Wake, {rawptr(job.owner), rawptr(job.wake)})}}
	// Also when cancelled: the pump destroys a parked window once this is done.
	win32.SetEvent(job.wake)
	release_dialog(job)
	return 0
}

show_dialog :: proc(job: ^Dialog_Job) -> ui.Dialog_Outcome {
	initialized := win32.CoInitializeEx(nil, win32.COINIT(u32(win32.COINIT.APARTMENTTHREADED) | u32(win32.COINIT.DISABLE_OLE1DDE)))
	if win32.FAILED(initialized) {return .Failed}
	defer win32.CoUninitialize()

	dialog: ^win32.IFileOpenDialog
	if win32.FAILED(win32.CoCreateInstance(win32.CLSID_FileOpenDialog, nil, win32.CLSCTX_INPROC_SERVER, win32.IID_IFileOpenDialog, (^rawptr)(&dialog))) {
		return .Failed
	}
	defer dialog->Release()

	options: win32.FILEOPENDIALOGOPTIONS
	dialog->GetOptions(&options)
	options |= win32.FOS_FORCEFILESYSTEM | win32.FOS_PATHMUSTEXIST
	switch job.pick {
	case .Folder:
		options |= win32.FOS_PICKFOLDERS
	case .File:
		options |= win32.FOS_FILEMUSTEXIST
	case .Files:
		options |= win32.FOS_FILEMUSTEXIST | win32.FOS_ALLOWMULTISELECT
	}
	if win32.FAILED(dialog->SetOptions(options)) {return .Failed}
	if job.title != nil {dialog->SetTitle(job.title)}
	if job.start != nil {
		folder: ^win32.IShellItem
		// A start folder that does not exist leaves the OS's choice.
		if win32.SUCCEEDED(win32.SHCreateItemFromParsingName(job.start, nil, win32.IID_IShellItem, (^rawptr)(&folder))) {
			dialog->SetFolder(folder)
			folder->Release()
		}
	}

	if sync.atomic_load(&job.cancelled) {return .Cancelled}
	shown: win32.HRESULT
	when ODIN_TEST {
		if dialog_hold != nil {dialog_hold(.Before_Show, {rawptr(job.owner), rawptr(job.wake)})}
		shown = HRESULT_CANCELLED
	} else {
		shown = dialog->Show(job.owner)
	}
	if shown == HRESULT_CANCELLED {return .Cancelled}
	if win32.FAILED(shown) {return .Failed}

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
			if path, err := win32.wstring_to_utf8(win32.wstring(name), -1, context.allocator); err == nil {append(&job.paths, path)}
			win32.CoTaskMemFree(name)
		}
		item->Release()
	}
	return .Chosen if len(job.paths) > 0 else .Failed
}
