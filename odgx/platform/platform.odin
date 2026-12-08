// Package platform is the OS adapter: windows, the event pump, waking from
// other threads, the clipboard, cursors, IME placement, DPI, and title-bar hit
// testing. It writes the ui package's input port (ui.Event), reads its output
// port (ui.Window_Out, ui.Window_Action), and prepares each window as a
// gpu.Target. No OS type leaves this package.
//
// One implementation per OS, chosen by build tags. Each public procedure below
// checks the contract and calls the OS file's private _impl of the same name.
//
// Pixels. Everything this package hands to ui is in logical pixels
// (ui.Logical), and everything ui publishes back is too. Where an OS speaks
// physical pixels (Windows: pointer positions, client sizes, the rectangles it
// asks about), the OS file converts with the window's scale: draw.to_logical on
// the way in, draw.rect_to_target on the way out. Those two are the only
// crossings, and the distinct Logical type keeps an unconverted value from
// compiling.
//
// Files that implement this interface:
//   platform.odin            this API and its contract checks
//   win32_windows.odin       window class and WndProc; WM_NCCALCSIZE for the custom frame;
//                            WM_NCHITTEST answered from the published hit regions (HTCAPTION,
//                            HTMINBUTTON, HTMAXBUTTON for snap layouts, HTCLOSE); per-monitor-v2
//                            DPI and WM_DPICHANGED; the pump (MsgWaitForMultipleObjects on the
//                            message queue, the wake event, the caller's waitables, which are
//                            the signals window_refresh returns, and a high-resolution timer
//                            for the timeout); WM_SYSCOMMAND minimize, maximize, and restore
//                            through the same gate as window_act; WM_ENTERSIZEMOVE starts a
//                            USER_TIMER_MINIMUM timer whose ticks, like WM_SIZE and WM_PAINT,
//                            call Desc.on_modal_tick; DWM dark mode; cloaking until the first frame
//   win32_input_windows.odin key messages to ui.Key by the rule written on ui.Key (the character
//                            the layout types unshifted, else the US legend at the key's
//                            position); each WM_KEYDOWN paired with the WM_CHAR it produced, so
//                            one ui.Key_Event carries its own text (UTF-16 pairs to UTF-8,
//                            control characters dropped, AltGr characters kept); a WM_CHAR with
//                            no key press behind it to ui.Text_Event;
//                            WM_IME_* to ui.Ime_Event; non-client mouse messages over the
//                            caption buttons translated to pointer events for hover looks
//   win32_refresh_windows.odin  window_refresh: a thread per window waits for the vertical blank
//                            of the window's display (D3DKMTWaitForVerticalBlankEvent, bound here)
//                            each time it is asked, and signals an event that pump waits on when
//                            the wait gave evidence of a refresh
//   dialog_windows.odin      dialog_open and dialog_close: IFileOpenDialog on the window's own thread,
//                            shown by pump between frames; MODAL_TIMER runs frames inside its loop;
//                            in a test build, a loop a test controls stands in for it
//   dialog_darwin.odin, dialog_linux.odin  stubs of dialog_open: no file or folder dialog is built
//                            on macOS or Linux yet, so there dialog_open answers Failed in a
//                            hidden run and otherwise stops the program
//   win32_imm_windows.odin   imm32 bindings Odin does not ship: ImmGetContext, ImmReleaseContext,
//                            ImmGetCompositionStringW, ImmSetCompositionWindow, ImmSetCandidateWindow,
//                            ImmAssociateContextEx (the input method is off while no text field
//                            has focus, so shortcuts reach the UI)
//   appkit_darwin.odin       NSApplication and NSWindow (full-size content view, transparent title
//                            bar, traffic lights inset to the bar); an NSView subclass backed by a
//                            CAMetalLayer that is also the window's delegate; CFRunLoopSource for
//                            wake; live resize calls Desc.on_modal_tick from windowDidResize and
//                            from the wake source
//   appkit_input_darwin.odin keyCode to ui.Key by the same rule, modifier flags, and the text a
//                            keyDown types (what interpretKeyEvents inserts for it); the view's
//                            NSTextInputClient methods, answered from the published Ime_State
//   appkit_refresh_darwin.odin  window_refresh: a CVDisplayLink of the window's display, whose
//                            callback answers the latest request
//   sdl3_linux.odin          SDL3 (Wayland or X11): windows, events (a key down and the text-input
//                            event that follows it become one ui.Key_Event), SDL_StartTextInput and
//                            SDL_SetTextInputArea, clipboard, SDL_SetWindowHitTest answered from the
//                            published hit regions, an OpenGL 3.3 core context, SDL_PushEvent wake
package platform

import "base:runtime"
import "core:mem"
import "core:strings"
import "odgx:draw"
import "odgx:gpu"
import "odgx:ui"

MAX_WINDOWS :: 8

// One per process, owned by the host.
Platform :: struct {
	desc:    Desc,
	windows: [MAX_WINDOWS]Window_State,
	backend: rawptr, // the OS file's state (HINSTANCE and the wake event; NSApplication; SDL)
}

// The platform's record of a window: the OS handle plus the last published
// state, which answers synchronous OS questions between frames.
Window_State :: struct {
	alive:     bool,
	native:    rawptr, // HWND, NSWindow, SDL_Window
	published: ui.Window_Out, // a copy by value (Window_Out holds no pointers): the platform never reads UI memory
	info:      Window_Info,
}

Window :: distinct u32 // 0 = invalid

Desc :: struct {
	app_name:      string,
	// Called only from inside pump, while the OS runs a loop of its own (Windows
	// size and move loops, WM_PAINT, the loop of a file dialog, macOS live
	// resize). The host runs due frames from here, so a window keeps rendering
	// while it is dragged or a dialog is open. Since pump is never called from a
	// frame, a frame never nests inside a frame.
	on_modal_tick: proc(user: rawptr),
	user:          rawptr,
	// No window is ever shown, raised, or activated, whichever procedure asks:
	// for a program a script drives on a desktop someone is using. window_show
	// does nothing. A maximize takes the work area of the window's display and
	// reports the window maximized, a restore brings back the size it had, and a
	// minimize reports it occluded. A hidden window cannot leave the minimized
	// state without being shown, so a restore or maximize after a minimize is
	// dropped, with a line on stderr.
	hidden:        bool,
}

Window_Info :: struct {
	size:      ui.Logical, // client area
	scale:     f32, // physical px per logical px for the monitor the window is on
	active:    bool,
	maximized: bool,
	visible:   bool,
	occluded:  bool, // minimized or fully covered: the host skips rendering
}

Event_Out :: struct {
	window: Window,
	event:  ui.Event,
}

Error :: enum u8 {
	None,
	Init_Failed,
	No_Display,
	Window_Failed,
	Too_Many_Windows,
}

init :: proc(p: ^Platform, desc: Desc) -> Error {
	p^ = {desc = desc}
	return _init_impl(p)
}

// Closes every window still open.
destroy :: proc(p: ^Platform) {
	for state, i in p.windows {
		if state.alive {window_close(p, Window(i + 1))}
	}
	_destroy_impl(p)
	p^ = {}
}

// Creates a hidden window. The host shows it after its first frame is
// presented, so a window never flashes white.
window_open :: proc(p: ^Platform, desc: ui.Window_Desc) -> (Window, Error) {
	for &state, i in p.windows {
		if state.alive {continue}
		if err := _window_open_impl(p, i, desc); err != .None {
			state = {}
			return 0, err
		}
		state.alive = true
		return Window(i + 1), .None
	}
	return 0, .Too_Many_Windows
}

// Shows the window. With activate = false it appears without taking focus from
// the window the user is working in, as a capture run needs. Does nothing when
// Desc.hidden is set.
window_show :: proc(p: ^Platform, w: Window, activate := true) {
	_window_show_impl(p, window_state(p, w), activate)
}

window_close :: proc(p: ^Platform, w: Window) {
	state := window_state(p, w)
	_window_close_impl(p, w)
	state^ = {}
}

window_info :: proc(p: ^Platform, w: Window) -> Window_Info {
	return _window_info_impl(window_state(p, w))
}

// Stores a copy of the window's published state (cursor, IME caret, hit
// regions) and applies what changed. Idempotent: publishing the same state
// twice does nothing the second time.
window_publish :: proc(p: ^Platform, w: Window, out: ^ui.Window_Out) {
	state := window_state(p, w)
	_window_publish_impl(p, state, out^)
	state.published = out^
}

// Minimize, maximize, close. Clipboard and Open_Window actions are the host's.
// With Desc.hidden, a minimize or maximize changes the window's state without
// showing it.
window_act :: proc(p: ^Platform, w: Window, action: ui.Window_Action) {
	window_state(p, w)
	_window_act_impl(p, w, action)
}

// What the GPU backend renders into for this window.
surface_target :: proc(p: ^Platform, w: Window) -> gpu.Target {
	return _surface_target_impl(window_state(p, w))
}

// An OS object for pump's waitables that signals at the first refresh of the
// window's display after this call, so an animation paced by it draws one
// frame per refresh at the rate of the display the window is on. Each call asks
// for one signal, so a window that stops asking costs nothing.
//
// Each call is a new request that replaces the one before. A refresh answers a
// request only when its wait began after the request, on the display the window
// is on when the wait ends: a wait begun for an earlier request, or on a
// display the window has left, signals nothing.
//
// Only evidence of a refresh answers a request, and a wait that failed is none.
// A display that sends no refresh, because its monitor sleeps, answers no
// request, and the caller's own timeout paces the window.
//
// Windows: a thread of the platform's waits for the display's vertical blank.
// win32_refresh_windows.odin writes down what counts as evidence.
// The swap chain's frame-latency waitable is no substitute: it signals only
// after a present, and at the compositor's rate, which follows the fastest
// display rather than the window's.
window_refresh :: proc(p: ^Platform, w: Window) -> rawptr {
	window_state(p, w)
	return _window_refresh_impl(p, w)
}

// Whether the latest window_refresh of `w` has been answered by a refresh of
// its display. Pump does not say which waitable ended a wait, so this is how a
// caller tells its window's refresh from any other wake. False before the
// first window_refresh, and false again after each new one until its refresh.
window_refreshed :: proc(p: ^Platform, w: Window) -> bool {
	window_state(p, w)
	return _window_refreshed_impl(p, w)
}

// Waits for OS events, a wake, a waitable, or the timeout, then drains every
// pending OS event into `out` as ui.Event values tagged by window. String data
// in those events is allocated with `event_allocator`.
// A window event that arises between two pumps (Windows sends WM_SIZE from
// inside SetWindowPos, for one) is delivered by the next pump, once per kind and
// window however often it arose: ui reads window events as a set
// (ui.Routed.window), and Window_Info holds the latest size. None is dropped.
// timeout_ms: -1 waits forever, 0 polls. On Windows a wait ends within about
// half a millisecond after its timeout, however coarse the system timer is.
// waitables: OS objects to wake on as well: the signals window_refresh returns.
pump :: proc(p: ^Platform, timeout_ms: i64, waitables: []rawptr, out: ^[dynamic]Event_Out, event_allocator := context.allocator) {
	_pump_impl(p, timeout_ms, waitables, out, event_allocator)
}

// Unblocks pump from any thread. Contextless and lock-free: SetEvent, CFRunLoopSourceSignal
// plus CFRunLoopWakeUp, SDL_PushEvent.
wake :: proc "contextless" (p: ^Platform) {
	_wake_impl(p)
}

// Lines end in a line feed in both directions; the OS's own line ends are
// converted. Not ok when the clipboard holds no text or another program keeps
// it open.
clipboard_read :: proc(p: ^Platform, allocator := context.allocator) -> (text: string, ok: bool) {
	return _clipboard_read_impl(p, allocator)
}

clipboard_write :: proc(p: ^Platform, s: string) {
	_clipboard_write_impl(p, s)
}

// Asks for the OS's file or folder dialog for window `w` and returns at once.
// Returns nil when the request is taken, or else the outcome to answer with at
// once: Busy while a dialog of this platform is asked for or open, whichever
// window asked; Failed when the OS cannot show one or Desc.hidden is set. The
// request's strings are copied.
//
// The next pump shows the dialog between frames and returns once it has
// ended, with the answer as a ui.Dialog_Event for `w`. Meanwhile that pump
// calls Desc.on_modal_tick, as in live resize, so frames go on. Closing `w`
// ends its dialog, and no answer comes for it then. A test build on Windows
// shows nothing (see Dialog_Stand_In), so there Desc.hidden refuses nothing.
dialog_open :: proc(p: ^Platform, w: Window, request: ui.Dialog_Open) -> Maybe(ui.Dialog_Outcome) {
	window_state(p, w)
	if p.desc.hidden && !(ODIN_TEST && ODIN_OS == .Windows) {return .Failed}
	return _dialog_open_impl(p, w, request)
}

// Ends the dialog that dialog_open asked for, as if the person cancelled it:
// one not shown yet is never shown, and an open one closes. Called from a
// frame, which runs inside the dialog's loop while it is open: the dialog
// closes once that frame is done, and its pump returns. The answer, Cancelled,
// comes as usual unless the window closed. Does nothing when there is no
// dialog. A host calls it when it quits.
dialog_close :: proc(p: ^Platform) {
	_dialog_close_impl(p)
}

// Double-click time, caret blink rate, and drag threshold from the OS.
os_settings :: proc(p: ^Platform) -> ui.OS_Settings {
	return _os_settings_impl(p)
}

// A monotonic clock in nanoseconds: the only clock the host gives the UI.
now_ns :: proc() -> i64 {
	return _now_ns_impl()
}

// The moment the OS created this process, on the now_ns clock, so a startup
// trace can count the time spent before main.
process_start_ns :: proc() -> i64 {
	return _process_start_ns_impl()
}

// The zone of the published hit regions under `pos`: the first region that
// contains it, else Client. Every OS file answers its hit test with this.
@(private)
zone_at :: proc(published: ^ui.Window_Out, pos: ui.Logical) -> ui.Hit_Zone {
	for region in published.regions[:clamp(published.region_count, 0, len(published.regions))] {
		if draw.rect_contains(region.rect, pos) {return region.zone}
	}
	return .Client
}

@(private)
DEFAULT_WINDOW_SIZE :: ui.Logical{1280, 800}
@(private)
DEFAULT_MIN_SIZE :: ui.Logical{360, 240}

// What window_show, window_act, and window buttons ask of a window's show state.
@(private)
Show_Request :: enum u8 {
	Show,
	Show_Inactive,
	Minimize,
	Maximize,
	Restore,
}

// The index of the window whose state this is.
@(private)
window_index :: proc(p: ^Platform, state: ^Window_State) -> int {
	return mem.ptr_sub(state, &p.windows[0])
}

// What a click on a caption button of the custom frame does. The Win32 and
// SDL layers take the press themselves and act on the release over the same
// button. Windows answers HTMINBUTTON and friends with buttons of its own,
// which would paint over the UI. SDL's hit test answers NORMAL over the
// buttons, so the press reaches the platform.
@(private)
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

@(private)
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

@(private)
event_with_text_in :: proc(event: ui.Event, to, from: runtime.Allocator) -> ui.Event {
	moved := event
	if text := event_text(&moved); text != nil && text^ != "" {
		old := text^
		text^ = strings.clone(old, to)
		delete(old, from)
	}
	return moved
}

@(private)
free_event_text :: proc(event: ui.Event, allocator: runtime.Allocator) {
	event := event
	if text := event_text(&event); text != nil && text^ != "" {delete(text^, allocator)}
}

// The key that types `c` on a US layout, or .None.
@(private)
key_from_char :: proc(c: rune) -> ui.Key {
	switch c {
	case 'a' ..= 'z':
		return ui.Key(u16(ui.Key.A) + u16(c - 'a'))
	case 'A' ..= 'Z':
		return ui.Key(u16(ui.Key.A) + u16(c - 'A'))
	case '0' ..= '9':
		return ui.Key(u16(ui.Key.Num_0) + u16(c - '0'))
	case '-':
		return .Minus
	case '=':
		return .Equal
	case '[':
		return .Left_Bracket
	case ']':
		return .Right_Bracket
	case '\\':
		return .Backslash
	case ';':
		return .Semicolon
	case '\'':
		return .Apostrophe
	case ',':
		return .Comma
	case '.':
		return .Period
	case '/':
		return .Slash
	case '`':
		return .Grave
	}
	return .None
}

@(private)
window_state :: proc(p: ^Platform, w: Window) -> ^Window_State {
	ensure(w > 0 && int(w) <= MAX_WINDOWS && p.windows[w - 1].alive, "stale or invalid platform.Window")
	return &p.windows[w - 1]
}
