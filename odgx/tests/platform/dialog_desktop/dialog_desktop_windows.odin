// A check of the real Windows file dialog that no person needs to watch. It
// starts itself again on a desktop of its own, which is not the one the person
// sees, and there opens IFileOpenDialog through platform.dialog_open and pump,
// five times:
//   frames       the modal timer runs ticks inside the real dialog's loop, and
//                a WM_CLOSE to the dialog, as its close button sends, answers Cancelled
//   close-owner  window_close of the owner from a tick inside the dialog, once
//                it shows, ends it, and the same pump destroys the window
//   early-close  dialog_close at the first tick inside Show ends the dialog,
//                and says whether the dialog had its window yet
//   late-close   dialog_close from a tick, once the dialog shows, ends it
//   destroy      platform.destroy from a tick inside the dialog, once it shows,
//                leaves no window, and a new platform starts
// Meanwhile the first process lists the top-level windows of the person's
// desktop and fails if a window of the second one is among them, or if a
// visible window appears that was not there before. The second process
// refuses to run on a desktop it was not given. It runs in a job that ends it
// when the first process ends. A second process that is still there after the
// time limit is ended and waited for, and one that does not end makes the run
// fail with its process id, and the first process leaves without closing the
// desktop.
//
// The task runner does not run it. Run from odgx/:
//   odin build tests/platform/dialog_desktop -collection:odgx=. -out:build/dialog_desktop.exe
//   build/dialog_desktop.exe
package dialog_desktop

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import win32 "core:sys/windows"
import "odgx:gpu"
import "odgx:platform"
import "odgx:ui"

foreign import user32 "system:User32.lib"

@(default_calling_convention = "system")
foreign user32 {
	CreateDesktopW :: proc(name: win32.LPCWSTR, device: win32.LPCWSTR, mode: rawptr, flags: win32.DWORD, access: win32.DWORD, attributes: win32.LPSECURITY_ATTRIBUTES) -> win32.HDESK ---
	OpenDesktopW :: proc(name: win32.LPCWSTR, flags: win32.DWORD, inherit: win32.BOOL, access: win32.DWORD) -> win32.HDESK ---
	CloseDesktop :: proc(desktop: win32.HDESK) -> win32.BOOL ---
	GetThreadDesktop :: proc(thread_id: win32.DWORD) -> win32.HDESK ---
	EnumDesktopWindows :: proc(desktop: win32.HDESK, callback: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL, lparam: win32.LPARAM) -> win32.BOOL ---
	EnumThreadWindows :: proc(thread_id: win32.DWORD, callback: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL, lparam: win32.LPARAM) -> win32.BOOL ---
}

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	CreateJobObjectW :: proc(attributes: win32.LPSECURITY_ATTRIBUTES, name: win32.LPCWSTR) -> win32.HANDLE ---
	SetInformationJobObject :: proc(job: win32.HANDLE, class: i32, info: rawptr, length: win32.DWORD) -> win32.BOOL ---
	AssignProcessToJobObject :: proc(job: win32.HANDLE, process: win32.HANDLE) -> win32.BOOL ---
	ResumeThread :: proc(thread: win32.HANDLE) -> win32.DWORD ---
}

// JOBOBJECT_EXTENDED_LIMIT_INFORMATION, of which only LimitFlags is set.
Job_Limits :: struct {
	per_process_user_time: i64,
	per_job_user_time:     i64,
	limit_flags:           win32.DWORD,
	min_working_set:       uint,
	max_working_set:       uint,
	active_processes:      win32.DWORD,
	affinity:              uint,
	priority_class:        win32.DWORD,
	scheduling_class:      win32.DWORD,
	io:                    [6]u64,
	process_memory:        uint,
	job_memory:            uint,
	peak_process_memory:   uint,
	peak_job_memory:       uint,
}

JOB_OBJECT_EXTENDED_LIMIT_INFORMATION :: 9
JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE :: 0x2000
// What GetExitCodeProcess gives for a process that runs.
STILL_ACTIVE :: win32.DWORD(259)

DESKTOP_NAME :: "odgx-dialog-desktop"
GENERIC_ALL :: 0x10000000
DESKTOP_READOBJECTS :: 0x0001
DESKTOP_ENUMERATE :: 0x0040
CREATE_NO_WINDOW :: 0x08000000
// A shorter limit, such as -define:DIALOG_DESKTOP_TIMEOUT_MS=500, ends the
// second process early, which runs the path that ends it.
CHILD_TIMEOUT_MS :: #config(DIALOG_DESKTOP_TIMEOUT_MS, 60_000)
// How long the second process may take to be gone once it was told to end.
END_WAIT_MS :: 10_000

main :: proc() {
	if len(os.args) >= 4 && os.args[1] == "child" {
		os.exit(child_main(os.args[2], os.args[3]))
	}
	os.exit(parent_main())
}

// ---------------------------------------------------------------------------
// The first process, on the person's desktop.
// ---------------------------------------------------------------------------

Listing :: struct {
	pid:          win32.DWORD, // windows of this process, visible or not
	of_pid:       int,
	visible:      [dynamic]win32.HWND,
	dialogs_seen: int, // visible #32770 windows of `pid`
}

list_window :: proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL {
	context = runtime.default_context()
	l := (^Listing)(rawptr(uintptr(lparam)))
	pid: win32.DWORD
	win32.GetWindowThreadProcessId(hwnd, &pid)
	if l.pid != 0 && pid == l.pid {
		l.of_pid += 1
		if win32.IsWindowVisible(hwnd) && class_is(hwnd, "#32770") {l.dialogs_seen += 1}
	}
	if win32.IsWindowVisible(hwnd) {append(&l.visible, hwnd)}
	return true
}

list_desktop :: proc(desktop: win32.HDESK, pid: win32.DWORD) -> Listing {
	l := Listing {
		pid     = pid,
		visible = make([dynamic]win32.HWND, context.temp_allocator),
	}
	EnumDesktopWindows(desktop, list_window, win32.LPARAM(uintptr(&l)))
	return l
}

parent_main :: proc() -> int {
	person := OpenDesktopW(win32.L("Default"), 0, false, DESKTOP_READOBJECTS | DESKTOP_ENUMERATE)
	if person == nil {
		fmt.eprintln("dialog_desktop: cannot open the person's desktop to watch it:", win32.GetLastError())
		return 2
	}
	defer CloseDesktop(person)
	before := list_desktop(person, 0)
	if len(before.visible) == 0 {
		fmt.eprintln("dialog_desktop: the person's desktop shows no window to this process, so watching it proves nothing")
		return 2
	}

	own := CreateDesktopW(win32.L(DESKTOP_NAME), nil, nil, 0, GENERIC_ALL, nil)
	if own == nil {
		fmt.eprintln("dialog_desktop: CreateDesktopW failed:", win32.GetLastError())
		return 2
	}
	defer CloseDesktop(own)

	station: [64]u16
	win32.GetUserObjectInformationW(win32.HANDLE(win32.GetProcessWindowStation()), .UOI_NAME, &station[0], size_of(station), nil)
	station_name, _ := win32.wstring_to_utf8(win32.wstring(&station[0]), -1, context.temp_allocator)
	desktop_path := fmt.tprintf("%s\\%s", station_name, DESKTOP_NAME)
	exe, _ := os.get_executable_path(context.temp_allocator)
	report_path := fmt.tprintf("%s.report.txt", exe)
	os.remove(report_path)
	command := fmt.tprintf("\"%s\" child %s \"%s\"", exe, DESKTOP_NAME, report_path)

	startup := win32.STARTUPINFOW {
		cb        = size_of(win32.STARTUPINFOW),
		lpDesktop = cast(win32.LPWSTR)win32.utf8_to_wstring(desktop_path, context.temp_allocator),
	}
	// The job ends the second process when this one ends in any way, also
	// when it is killed, since closing its last handle ends what it holds.
	job := CreateJobObjectW(nil, nil)
	if job == nil {
		fmt.eprintln("dialog_desktop: CreateJobObjectW failed:", win32.GetLastError())
		return 2
	}
	defer win32.CloseHandle(job)
	limits := Job_Limits {
		limit_flags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
	}
	if !SetInformationJobObject(job, JOB_OBJECT_EXTENDED_LIMIT_INFORMATION, &limits, size_of(limits)) {
		fmt.eprintln("dialog_desktop: SetInformationJobObject failed:", win32.GetLastError())
		return 2
	}

	process: win32.PROCESS_INFORMATION
	command_w := win32.utf8_to_wstring(command, context.temp_allocator)
	// Suspended until it is in the job, so it runs nothing outside it.
	if !win32.CreateProcessW(nil, command_w, nil, nil, false, CREATE_NO_WINDOW | win32.CREATE_SUSPENDED, nil, nil, &startup, &process) {
		fmt.eprintln("dialog_desktop: CreateProcessW failed:", win32.GetLastError())
		return 2
	}
	defer win32.CloseHandle(process.hThread)
	defer win32.CloseHandle(process.hProcess)

	polls, child_on_person, new_visible, dialogs_on_own := 0, 0, 0, 0
	start := platform.now_ns()
	timed_out, gone := false, false
	failure := ""
	if !AssignProcessToJobObject(job, process.hProcess) {
		failure = fmt.tprintf("AssignProcessToJobObject failed: %d", win32.GetLastError())
	} else if ResumeThread(process.hThread) == max(win32.DWORD) {
		failure = fmt.tprintf("ResumeThread failed: %d", win32.GetLastError())
	}
	for failure == "" {
		waited := win32.WaitForSingleObject(process.hProcess, 10)
		if waited == win32.WAIT_OBJECT_0 {
			gone = true
			break
		}
		if waited != win32.WAIT_TIMEOUT {
			failure = fmt.tprintf("waiting for the second process failed: result %d, error %d", waited, win32.GetLastError())
			break
		}
		polls += 1
		during := list_desktop(person, process.dwProcessId)
		child_on_person = max(child_on_person, during.of_pid)
		for hwnd in during.visible {
			found := false
			for old in before.visible {
				if old == hwnd {found = true}
			}
			if !found {
				pid: win32.DWORD
				win32.GetWindowThreadProcessId(hwnd, &pid)
				fmt.eprintfln("dialog_desktop: a new visible window on the person's desktop, of process %d (the child is %d)", pid, process.dwProcessId)
				new_visible += 1
			}
		}
		dialogs_on_own = max(dialogs_on_own, list_desktop(own, process.dwProcessId).dialogs_seen)
		if platform.now_ns() - start > CHILD_TIMEOUT_MS * 1_000_000 {
			timed_out = true
			break
		}
	}
	if failure != "" {fmt.eprintln("dialog_desktop:", failure)}
	if !gone {gone = end_child(process)}
	code: win32.DWORD = STILL_ACTIVE
	if gone && !win32.GetExitCodeProcess(process.hProcess, &code) {
		fmt.eprintln("dialog_desktop: GetExitCodeProcess failed:", win32.GetLastError())
		code = STILL_ACTIVE
	}

	if report, err := os.read_entire_file(report_path, context.temp_allocator); err == nil {
		fmt.print(string(report))
	} else {
		fmt.println("the second process wrote no report")
	}
	fmt.printfln("person's desktop: %d visible windows before; %d looks during the run; at most %d windows of the second process; %d new visible windows", len(before.visible), polls, child_on_person, new_visible)
	fmt.printfln("own desktop: at most %d visible file dialogs of the second process at one look", dialogs_on_own)
	ending := ""
	if !gone {
		ending = " (still there after it was told to end)"
	} else if timed_out {
		ending = " (ended at the time limit)"
	} else if failure != "" {
		ending = " (ended after a failure here)"
	}
	fmt.printfln("second process %d: exit %d%s, %.0f ms", process.dwProcessId, code, ending, f64(platform.now_ns() - start) / 1e6)
	passed := gone && !timed_out && failure == "" && code == 0 && child_on_person == 0 && new_visible == 0 && dialogs_on_own > 0
	fmt.println("dialog_desktop:", "PASS" if passed else "FAIL")
	if !gone {
		fmt.eprintfln("dialog_desktop: the second process, id %d, may still run on the desktop %s. End it with: taskkill /f /pid %d", process.dwProcessId, desktop_path, process.dwProcessId)
		// Not through the deferred calls: the desktop is not closed while the
		// process may still run on it.
		os.exit(1)
	}
	return 0 if passed else 1
}

// Ends the second process and waits, within END_WAIT_MS, until it is gone.
// False when it may still run.
end_child :: proc(process: win32.PROCESS_INFORMATION) -> bool {
	// It fails when the process has already ended, which the wait then shows.
	if !win32.TerminateProcess(process.hProcess, 99) {
		fmt.eprintln("dialog_desktop: TerminateProcess failed:", win32.GetLastError())
	}
	waited := win32.WaitForSingleObject(process.hProcess, END_WAIT_MS)
	if waited == win32.WAIT_OBJECT_0 {return true}
	fmt.eprintfln("dialog_desktop: the second process did not end within %d ms: wait result %d, error %d", END_WAIT_MS, waited, win32.GetLastError())
	return false
}

// ---------------------------------------------------------------------------
// The second process, on a desktop of its own.
// ---------------------------------------------------------------------------

Scenario :: enum u8 {
	Frames,
	Close_Owner,
	Early_Close,
	Late_Close,
	Destroy,
}

Child :: struct {
	p:                    platform.Platform,
	scenario:             Scenario,
	owner:                platform.Window,
	ticks:                int,
	seen_at:              int, // the tick that first found the dialog's window; 0 = none yet
	visible:              bool, // that window was visible at a tick
	acted_at:             int,
	acted_ns:             i64,
	dialog_at_first_tick: bool,
	fallback:             bool, // the program had to close the dialog itself
	stuck:                string, // what the watchdog found, if it had to act
}

child: Child
child_out: [dynamic]platform.Event_Out

// A timer of the thread, not of a window, so it runs while any loop
// dispatches messages, also after the owner is gone: a dialog still open 3 s
// after what should have ended it is closed by the program, and the run fails
// instead of hanging.
watchdog :: proc "system" (_: win32.HWND, _: win32.UINT, _: win32.UINT_PTR, _: win32.DWORD) {
	context = runtime.default_context()
	c := &child
	dialog := find_dialog()
	if c.acted_ns == 0 || dialog == nil {return}
	waited_ms := f64(platform.now_ns() - c.acted_ns) / 1e6
	if waited_ms < 3000 {return}
	if !c.fallback {
		c.fallback = true
		c.stuck = fmt.aprintf("the dialog was still open %.0f ms after the act (visible %v, enabled %v)", waited_ms, bool(win32.IsWindowVisible(dialog)), bool(win32.IsWindowEnabled(dialog)))
		win32.PostMessageW(dialog, win32.WM_CLOSE, 0, 0)
	} else if waited_ms > 6000 {
		win32.PostMessageW(dialog, win32.WM_COMMAND, 2, 0) // IDCANCEL
	}
}

// The dialog's window on this thread: the shell's dialog class.
find_dialog :: proc() -> win32.HWND {
	found: win32.HWND
	EnumThreadWindows(win32.GetCurrentThreadId(), proc "system" (hwnd: win32.HWND, lparam: win32.LPARAM) -> win32.BOOL {
		if !class_is(hwnd, "#32770") {return true}
		(^win32.HWND)(rawptr(uintptr(lparam)))^ = hwnd
		return false
	}, win32.LPARAM(uintptr(&found)))
	return found
}

class_is :: proc "contextless" (hwnd: win32.HWND, ascii: string) -> bool {
	class: [32]u16
	n := int(win32.GetClassNameW(hwnd, &class[0], len(class)))
	if n != len(ascii) {return false}
	for c, i in class[:n] {
		if c != u16(ascii[i]) {return false}
	}
	return true
}

odgx_windows :: proc() -> int {
	count := 0
	for hwnd := win32.FindWindowExW(nil, nil, win32.L("OdgxWindow"), nil); hwnd != nil; hwnd = win32.FindWindowExW(nil, hwnd, win32.L("OdgxWindow"), nil) {
		if win32.GetWindowThreadProcessId(hwnd, nil) == win32.GetCurrentThreadId() {count += 1}
	}
	return count
}

on_tick :: proc(user: rawptr) {
	c := (^Child)(user)
	c.ticks += 1
	dialog := find_dialog()
	if dialog != nil && c.seen_at == 0 {c.seen_at = c.ticks}
	if dialog != nil && win32.IsWindowVisible(dialog) {c.visible = true}
	switch c.scenario {
	case .Frames:
		if c.seen_at != 0 && c.ticks == c.seen_at + 10 {
			c.acted_at, c.acted_ns = c.ticks, platform.now_ns()
			win32.PostMessageW(dialog, win32.WM_CLOSE, 0, 0)
		}
	case .Close_Owner:
		if c.visible && c.acted_at == 0 {
			c.acted_at, c.acted_ns = c.ticks, platform.now_ns()
			platform.window_close(&c.p, c.owner)
		}
	case .Early_Close:
		if c.ticks == 1 {
			c.dialog_at_first_tick = dialog != nil
			c.acted_at, c.acted_ns = c.ticks, platform.now_ns()
			platform.dialog_close(&c.p)
		}
	case .Late_Close:
		if c.visible && c.acted_at == 0 {
			c.acted_at, c.acted_ns = c.ticks, platform.now_ns()
			platform.dialog_close(&c.p)
		}
	case .Destroy:
		if c.visible && c.acted_at == 0 {
			c.acted_at, c.acted_ns = c.ticks, platform.now_ns()
			platform.destroy(&c.p)
			return
		}
	}
	// A dialog that nothing above ended within about 3 s: the run fails.
	if c.ticks == 200 && dialog != nil {
		c.fallback = true
		win32.PostMessageW(dialog, win32.WM_CLOSE, 0, 0)
	}
}

desktop_name :: proc(desktop: win32.HDESK) -> string {
	name: [64]u16
	if !win32.GetUserObjectInformationW(win32.HANDLE(desktop), .UOI_NAME, &name[0], size_of(name), nil) {return ""}
	text, _ := win32.wstring_to_utf8(win32.wstring(&name[0]), -1, context.temp_allocator)
	return text
}

child_main :: proc(expected_desktop, report_path: string) -> int {
	// Before any window exists: a window belongs to its thread's desktop.
	if desktop_name(GetThreadDesktop(win32.GetCurrentThreadId())) != expected_desktop {return 3}

	report := strings.builder_make(context.temp_allocator)
	failed := false
	if platform.init(&child.p, {app_name = "dialog_desktop", on_modal_tick = on_tick, user = &child}) != .None {return 4}
	first, _ := platform.window_open(&child.p, {title = "dialog_desktop", size = {320, 200}})
	win32.SetTimer(nil, 0, 250, watchdog)
	for scenario in Scenario {
		owner := first
		if scenario == .Close_Owner {owner, _ = platform.window_open(&child.p, {title = "dialog_desktop owner", size = {320, 200}})}
		owner_hwnd := win32.HWND(platform.surface_target(&child.p, owner).(gpu.Hwnd_Target).hwnd)
		child.scenario, child.owner = scenario, owner
		child.ticks, child.seen_at, child.visible, child.acted_at, child.acted_ns, child.fallback, child.stuck = 0, 0, false, 0, 0, false, ""
		opened := platform.dialog_open(&child.p, owner, {id = ui.Id(int(scenario) + 1), pick = .Folder, title = "odgx dialog_desktop"})
		clear(&child_out)
		start := platform.now_ns()
		platform.pump(&child.p, 0, nil, &child_out, context.temp_allocator)
		returned := platform.now_ns()
		answer := "none"
		for item in child_out {
			if a, is_answer := item.event.(ui.Dialog_Event); is_answer {answer = fmt.tprint(a.outcome)}
		}
		owner_alive := bool(win32.IsWindow(owner_hwnd))
		left := find_dialog() != nil
		fmt.sbprintfln(&report, "%v: request %v; %d ticks inside, the dialog's window at tick %d (visible at a tick %v); acted at tick %d; pump returned %.3f ms after the act, %.0f ms after it began; answer %s; owner alive %v; a dialog left %v; odgx windows %d; closed by the program itself %v", scenario, opened, child.ticks, child.seen_at, child.visible, child.acted_at, f64(returned - child.acted_ns) / 1e6, f64(returned - start) / 1e6, answer, owner_alive, left, odgx_windows(), child.fallback)
		if child.stuck != "" {fmt.sbprintfln(&report, "%v: %s", scenario, child.stuck)}
		ok := opened == nil && child.seen_at > 0 && !left && !child.fallback
		switch scenario {
		case .Frames:
			ok &&= answer == "Cancelled" && child.ticks >= child.seen_at + 10 && owner_alive && child.visible
		case .Close_Owner:
			ok &&= answer == "none" && !owner_alive && child.visible
		case .Early_Close:
			fmt.sbprintfln(&report, "early-close: the dialog had its window at the first tick: %v", child.dialog_at_first_tick)
			ok = opened == nil && !left && !child.fallback && answer == "Cancelled"
		case .Late_Close:
			ok &&= answer == "Cancelled" && owner_alive && child.visible
		case .Destroy:
			ok &&= odgx_windows() == 0 && !owner_alive && child.visible
			again := platform.init(&child.p, {app_name = "dialog_desktop"})
			fmt.sbprintfln(&report, "destroy: a new platform starts: %v", again)
			ok &&= again == .None
			if again == .None {platform.destroy(&child.p)}
		}
		if !ok {failed = true}
		fmt.sbprintfln(&report, "%v: %s", scenario, "ok" if ok else "FAILED")
		_ = os.write_entire_file(report_path, transmute([]u8)strings.to_string(report))
	}
	return 1 if failed else 0
}
