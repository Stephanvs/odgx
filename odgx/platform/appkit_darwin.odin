#+private
package platform

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"
import "odgx:gpu"
import "odgx:ui"

DEFAULT_WINDOW_SIZE :: ui.Logical{1280, 800}
DEFAULT_MIN_SIZE :: ui.Logical{360, 240}

// Events one pump dispatches at most. The rest wait for the next pump, which
// then does not block.
MAX_EVENTS_PER_PUMP :: 4096

// Input events from callbacks AppKit makes outside pump, kept for the next pump.
MAX_PENDING_INPUT :: 64

// The registered name of the view class every window's content view belongs to.
VIEW_CLASS_NAME :: "OdgxView"

// Where the traffic lights sit in a window with Custom chrome: their left edge
// from the window's left, and their vertical center, which follows the middle
// of the application's caption region once one is published.
TRAFFIC_LIGHT_INSET :: 12
TRAFFIC_LIGHT_SPACING :: 20
DEFAULT_CAPTION_HEIGHT :: 28

// The application, its windows, and what the callbacks need between pumps.
AppKit :: struct {
	app:               ^NS.Application,
	view_class:        ObjC.Class,
	// Signaled by wake from any thread. Its perform callback, on the main
	// thread, posts an application-defined event, which ends pump's wait.
	wake_source:       CF.RunLoopSourceRef,
	// Signaled by a display link that found itself unused. Its perform, on the
	// main thread, stops that link and does not end pump's wait.
	idle_source:       CF.RunLoopSourceRef,
	main_loop:         CF.RunLoopRef,
	windows:           [MAX_WINDOWS]AppKit_Window,
	// Set only while pump dispatches events.
	out:               ^[dynamic]Event_Out,
	event_allocator:   runtime.Allocator,
	// Events from callbacks AppKit makes outside pump, per window, for the next
	// pump. A set, so a repeat merges into the first and none is ever dropped.
	pending:           [MAX_WINDOWS]bit_set[ui.Window_Event_Kind],
	// In arrival order. Their text lives in `allocator` until pump moves it.
	pending_input:     [MAX_PENDING_INPUT]Event_Out,
	pending_input_len: int,
	cursors:           [ui.Cursor]^NS.Cursor,
	// The modifiers of the last flagsChanged, so a modifier's release is seen.
	modifiers:         NS.EventModifierFlags,
	// ODGX_SCALE: the scale every window reports and draws at in place of its
	// display's, so a capture can be taken at 100 percent on a Retina display.
	// 0 = the display's.
	scale_override:    f32,
	timebase:          Mach_Timebase,
	allocator:         runtime.Allocator,
	ctx:               runtime.Context,
}

// What the OS side keeps per window, beside its Window_State.
AppKit_Window :: struct {
	window:        ^NS.Window,
	view:          ^NS.View,
	layer:         ^CA.MetalLayer,
	chrome:        ui.Chrome,
	pointer:       ui.Logical, // where the pointer was last seen, for a leave
	inside:        bool, // the pointer is over the view, so the published cursor shows
	held:          bit_set[ui.Mouse_Button],
	// The show state Desc.hidden keeps without AppKit, which would show the window.
	minimized:     bool,
	maximized:     bool,
	restore_frame: NS.Rect, // the frame a hidden maximized window restores to
	caption:       f32, // height of the published caption region; 0 before the first
	refresh:       ^Refresh_Clock, // started by the first window_refresh
	input:         Text_Input, // the text input client's state while keys are interpreted
}

// The indexed ivars of an OdgxView: which window of which platform it shows.
View_Data :: struct {
	platform: ^Platform,
	index:    int,
}

Mach_Timebase :: struct {
	numer, denom: u32,
}

foreign import system "system:System"

@(default_calling_convention = "c")
foreign system {
	mach_absolute_time :: proc() -> u64 ---
	mach_timebase_info :: proc(info: ^Mach_Timebase) -> i32 ---
	proc_pid_rusage :: proc(pid: i32, flavor: i32, buffer: ^Rusage_Info_V0) -> i32 ---
	getpid :: proc() -> i32 ---
}

RUSAGE_INFO_V0 :: 0

// rusage_info_v0 of <sys/resource.h>, as far as the start time.
Rusage_Info_V0 :: struct {
	uuid:                [16]u8,
	user_time:           u64,
	system_time:         u64,
	pkg_idle_wakeups:    u64,
	interrupt_wakeups:   u64,
	pageins:             u64,
	wired_size:          u64,
	resident_size:       u64,
	phys_footprint:      u64,
	proc_start_abstime:  u64,
	proc_exit_abstime:   u64,
}

_init_impl :: proc(p: ^Platform) -> Error {
	NS.scoped_autoreleasepool()
	b := new(AppKit)
	if b == nil {return .Init_Failed}
	b.allocator = context.allocator
	b.ctx = context
	mach_timebase_info(&b.timebase)
	if value, found := os.lookup_env("ODGX_SCALE", context.temp_allocator); found {
		if scale, ok := strconv.parse_f32(value); ok && scale > 0 {b.scale_override = scale}
	}

	b.app = NS.Application.sharedApplication()
	if b.app == nil {
		free(b)
		return .No_Display
	}
	// A hidden program never appears in the Dock or the menu bar, and AppKit
	// never activates it: an accessory application is activated only by a
	// click on one of its windows, and a hidden program shows none.
	b.app->setActivationPolicy(.Accessory if p.desc.hidden else .Regular)
	// A held key opens the menu of accented letters, which replaces a range of
	// the field's text, and the text input client cannot do that (see
	// Text_Input). So a held key repeats here, as in other toolkits that draw
	// their own text fields. The registration domain lives in this process
	// only: nothing is written to the system's defaults.
	press_and_hold := NS.String.alloc()->initWithOdinString("ApplePressAndHoldEnabled")->autorelease()
	NS.UserDefaults.standardUserDefaults()->registerDefaults(NS.Dictionary.dictionaryWithObject(NS.id(NS.Number.numberWithBool(false)), (^NS.Copying)(press_and_hold)))
	b.app->finishLaunching()

	b.view_class = register_view_class()
	// Each getter is called where it is named: the compiler cannot take an
	// Objective-C class method as a procedure value.
	b.cursors = {
		.Arrow       = NS.Cursor.arrowCursor(),
		.Pointer     = NS.Cursor.pointingHandCursor(),
		.Text        = NS.Cursor.IBeamCursor(),
		.Resize_EW   = NS.Cursor.resizeLeftRightCursor(),
		.Resize_NS   = NS.Cursor.resizeUpDownCursor(),
		.Grab        = NS.Cursor.openHandCursor(),
		.Grabbing    = NS.Cursor.closedHandCursor(),
		.Not_Allowed = NS.Cursor.operationNotAllowedCursor(),
	}
	for cursor in b.cursors {cursor->retain()}

	source_context := CF.RunLoopSourceContext {
		info    = p,
		perform = wake_performed,
	}
	b.main_loop = CF.RunLoopGetMain()
	b.wake_source = CF.RunLoopSourceCreate(nil, 0, &source_context)
	idle_context := CF.RunLoopSourceContext {
		info    = p,
		perform = idle_performed,
	}
	b.idle_source = CF.RunLoopSourceCreate(nil, 0, &idle_context)
	if b.wake_source == nil || b.idle_source == nil {
		if b.wake_source != nil {CF.Release(CF.TypeRef(b.wake_source))}
		if b.idle_source != nil {CF.Release(CF.TypeRef(b.idle_source))}
		free(b)
		return .Init_Failed
	}
	// Common modes include the one AppKit runs while it tracks a live resize.
	CF.RunLoopAddSource(b.main_loop, b.wake_source, CF.kRunLoopCommonModes)
	CF.RunLoopAddSource(b.main_loop, b.idle_source, CF.kRunLoopCommonModes)
	p.backend = b
	return .None
}

_destroy_impl :: proc(p: ^Platform) {
	b := (^AppKit)(p.backend)
	discard_pending_input(b)
	for source in ([2]CF.RunLoopSourceRef{b.wake_source, b.idle_source}) {
		CF.RunLoopSourceInvalidate(source)
		CF.Release(CF.TypeRef(source))
	}
	for cursor in b.cursors {cursor->release()}
	free(b)
}

// On the main thread, inside the run loop: ends the wait of nextEvent, and
// during a live resize, when AppKit holds the thread, runs the host's due frames.
wake_performed :: proc "c" (info: rawptr) {
	p := (^Platform)(info)
	b := (^AppKit)(p.backend)
	context = b.ctx
	for w in b.windows {
		if w.window != nil && w.window->inLiveResize() {
			modal_tick(p)
			break
		}
	}
	event := NS.Event.otherEventWithType(.ApplicationDefined, {}, {}, 0, 0, nil, 0, 0, 0)
	b.app->postEvent(event, true)
}

_wake_impl :: proc "contextless" (p: ^Platform) {
	b := (^AppKit)(p.backend)
	CF.RunLoopSourceSignal(b.wake_source)
	CF.RunLoopWakeUp(b.main_loop)
}

_window_open_impl :: proc(p: ^Platform, index: int, desc: ui.Window_Desc) -> Error {
	NS.scoped_autoreleasepool()
	b := (^AppKit)(p.backend)
	size := desc.size if desc.size != {} else DEFAULT_WINDOW_SIZE
	min_size := desc.min_size if desc.min_size != {} else DEFAULT_MIN_SIZE
	style := NS.WindowStyleMask{.Titled, .Closable, .Miniaturizable, .Resizable}
	if desc.chrome == .Custom {style += {.FullSizeContentView}}
	content := NS.Rect{{0, 0}, {f64(size.x), f64(size.y)}}
	window := NS.Window.alloc()->initWithContentRect(content, style, .Buffered, false)
	if window == nil {return .Window_Failed}
	window->setReleasedWhenClosed(false)
	window->setTitle(NS.String.alloc()->initWithOdinString(desc.title)->autorelease())
	if desc.chrome == .Custom {
		window->setTitlebarAppearsTransparent(true)
		window->setTitleVisibility(.Hidden)
	}
	// No tab bar, and no zoom animation a person could see for a hidden window.
	window->setTabbingMode(.Disallowed)
	window->setAnimationBehavior(.None)

	view := (^NS.View)(ObjC.class_createInstance(b.view_class, size_of(View_Data)))
	(^View_Data)(ObjC.object_getIndexedIvars(NS.id(view)))^ = {platform = p, index = index}
	view = view->initWithFrame(content)
	view->setWantsLayer(true)
	window->setContentView(view)
	view->release()
	window->setDelegate((^NS.WindowDelegate)(view))
	window->makeFirstResponder(view)
	window->setAcceptsMouseMovedEvents(true)
	window->setContentMinSize({f64(min_size.x), f64(min_size.y)})
	tracking := NS.TrackingArea.alloc()->initWithRect({}, {.MouseEnteredAndExited, .MouseMoved, .ActiveAlways, .InVisibleRect}, NS.id(view), nil)
	view->addTrackingArea(tracking)
	tracking->release()

	b.windows[index] = {
		window = window,
		view   = view,
		layer  = (^CA.MetalLayer)(view->layer()),
		chrome = desc.chrome,
	}
	state := &p.windows[index]
	state.native = window
	state.info.scale = window_scale(b, window)
	b.windows[index].layer->setContentsScale(f64(state.info.scale))
	place_traffic_lights(&b.windows[index])
	if desc.maximized {set_show_state(p, index, .Maximize)}
	read_client_size(p, index)
	return .None
}

// The view's class: an NSView backed by a CAMetalLayer, which is also its
// window's delegate and, in appkit_input_darwin.odin, its text input client.
register_view_class :: proc() -> ObjC.Class {
	if existing := ObjC.objc_lookUpClass(VIEW_CLASS_NAME); existing != nil {return existing}
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), VIEW_CLASS_NAME, 0)
	method :: proc(cls: ObjC.Class, selector: ObjC.SEL, imp: rawptr, types: cstring) {
		ObjC.class_addMethod(cls, selector, ObjC.IMP(imp), types)
	}
	method(cls, intrinsics.objc_find_selector("makeBackingLayer"), rawptr(view_make_backing_layer), "@@:")
	method(cls, intrinsics.objc_find_selector("acceptsFirstResponder"), rawptr(view_yes), "B@:")
	method(cls, intrinsics.objc_find_selector("acceptsFirstMouse:"), rawptr(view_yes_for), "B@:@")
	method(cls, intrinsics.objc_find_selector("windowShouldClose:"), rawptr(window_should_close), "B@:@")
	method(cls, intrinsics.objc_find_selector("windowDidResize:"), rawptr(window_did_resize), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidChangeBackingProperties:"), rawptr(window_did_change_backing), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidBecomeKey:"), rawptr(window_did_become_key), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidResignKey:"), rawptr(window_did_resign_key), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowWillStartLiveResize:"), rawptr(window_will_start_live_resize), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidEndLiveResize:"), rawptr(window_did_end_live_resize), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidMiniaturize:"), rawptr(window_did_miniaturize), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidDeminiaturize:"), rawptr(window_did_deminiaturize), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidChangeOcclusionState:"), rawptr(window_did_change_occlusion), "v@:@")
	method(cls, intrinsics.objc_find_selector("windowDidChangeScreen:"), rawptr(window_did_change_screen), "v@:@")
	add_input_methods(cls)
	ObjC.objc_registerClassPair(cls)
	return cls
}

// The platform and window an OdgxView belongs to, and the context to run in.
view_window :: proc "contextless" (self: NS.id) -> (p: ^Platform, w: Window, ok: bool) {
	data := (^View_Data)(ObjC.object_getIndexedIvars(self))
	if data.platform == nil || data.platform.backend == nil {return}
	if !data.platform.windows[data.index].alive && (^AppKit)(data.platform.backend).windows[data.index].view == nil {return}
	return data.platform, Window(data.index + 1), true
}

view_make_backing_layer :: proc "c" (self: NS.id, cmd: ObjC.SEL) -> ^CA.Layer {
	layer := CA.MetalLayer.layer()
	// The last frame stays where it is while a resize waits for the next one.
	layer->setContentsGravity(CA.GravityTopLeft)
	return layer
}

view_yes :: proc "c" (self: NS.id, cmd: ObjC.SEL) -> bool {return true}
view_yes_for :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) -> bool {return true}

// Closing is the host's decision: it calls window_close.
window_should_close :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) -> bool {
	p, w, ok := view_window(self)
	if !ok {return false}
	context = (^AppKit)(p.backend).ctx
	emit((^AppKit)(p.backend), w, .Close_Requested)
	return false
}

window_did_resize :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	read_client_size(p, int(w - 1))
	place_traffic_lights(&b.windows[w - 1])
	emit(b, w, .Resized)
	// The new size is presented before AppKit draws the next step of the drag.
	if b.windows[w - 1].window->inLiveResize() {modal_tick(p)}
}

window_did_change_backing :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	state := &p.windows[w - 1]
	scale := window_scale(b, b.windows[w - 1].window)
	if scale == state.info.scale {return}
	state.info.scale = scale
	b.windows[w - 1].layer->setContentsScale(f64(scale))
	emit(b, w, .Scale_Changed)
}

window_did_become_key :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	p.windows[w - 1].info.active = true
	emit(b, w, .Focus_Gained)
}

window_did_resign_key :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	p.windows[w - 1].info.active = false
	// The releases of keys held now go to the window that gains focus.
	emit_input(b, w, ui.Key_Event{time_ns = _now_ns_impl()})
	emit(b, w, .Focus_Lost)
}

// While a person drags the window's edge, each frame reaches the screen in the
// same Core Animation transaction as the window's new size.
window_will_start_live_resize :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	(^AppKit)(p.backend).windows[w - 1].layer->setPresentsWithTransaction(true)
}

window_did_end_live_resize :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	b.windows[w - 1].layer->setPresentsWithTransaction(false)
	emit(b, w, .Resized)
}

window_did_miniaturize :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	read_client_size(p, int(w - 1))
	emit(b, w, .Resized)
}

window_did_deminiaturize :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	read_client_size(p, int(w - 1))
	emit(b, w, .Resized)
	emit(b, w, .Exposed)
}

window_did_change_occlusion :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	read_client_size(p, int(w - 1))
	if !p.windows[w - 1].info.occluded {emit(b, w, .Exposed)}
}

window_did_change_screen :: proc "c" (self: NS.id, cmd: ObjC.SEL, _: NS.id) {
	p, w, ok := view_window(self)
	if !ok {return}
	b := (^AppKit)(p.backend)
	context = b.ctx
	if clock := b.windows[w - 1].refresh; clock != nil {refresh_clock_follow(clock, b.windows[w - 1].window)}
}

// The window's scale: ODGX_SCALE when set, else its display's backing scale.
window_scale :: proc(b: ^AppKit, window: ^NS.Window) -> f32 {
	if b.scale_override > 0 {return b.scale_override}
	scale := f32(window->backingScaleFactor())
	return scale if scale > 0 else 1
}

// Logical pixels are points, so the content view's bounds are the client size.
// Also reads the show state, which a hidden window keeps itself.
read_client_size :: proc(p: ^Platform, index: int) {
	b := (^AppKit)(p.backend)
	w := &b.windows[index]
	info := &p.windows[index].info
	bounds := w.view->bounds()
	info.size = {f32(bounds.size.width), f32(bounds.size.height)}
	info.maximized = w.maximized if p.desc.hidden else w.window->isZoomed()
	info.visible = w.window->isVisible()
	info.occluded = window_occluded(p, index)
}

// The index of the window whose state this is.
state_index :: proc(p: ^Platform, state: ^Window_State) -> int {
	return mem.ptr_sub(state, &p.windows[0])
}

// The traffic lights of a Custom window sit inset into the application's own
// title bar: their centers on the middle of the published caption region.
place_traffic_lights :: proc(w: ^AppKit_Window) {
	if w.chrome != .Custom {return}
	bar := w.caption if w.caption > 0 else DEFAULT_CAPTION_HEIGHT
	for kind, i in ([3]NS.WindowButton{.CloseButton, .MiniaturizeButton, .ZoomButton}) {
		button := w.window->standardWindowButton(kind)
		if button == nil {continue}
		container := button->superview()
		if container == nil {continue}
		frame := button->frame()
		height := container->frame().size.height
		// The container is not flipped: y grows upward from its bottom edge.
		center_from_top := f64(bar) / 2
		y := height - center_from_top - frame.size.height / 2
		button->setFrameOrigin({f64(TRAFFIC_LIGHT_INSET + i * TRAFFIC_LIGHT_SPACING), max(y, 0)})
	}
}

_window_info_impl :: proc(state: ^Window_State) -> Window_Info {
	return state.info
}

// Minimized, or shown and covered entirely, or on another Space. A window that
// is never shown is not occluded: it still runs frames and draws.
window_occluded :: proc(p: ^Platform, index: int) -> bool {
	b := (^AppKit)(p.backend)
	w := &b.windows[index]
	if p.desc.hidden {return w.minimized}
	if w.window->isMiniaturized() {return true}
	return w.window->isVisible() && u64(w.window->occlusionState()) & u64(NS.WindowOcclusionState.Visible) == 0
}

_os_settings_impl :: proc(p: ^Platform) -> ui.OS_Settings {
	return {double_click_ms = i64(NS.Event.doubleClickInterval() * 1000)}
}

_clipboard_read_impl :: proc(p: ^Platform, allocator: runtime.Allocator) -> (text: string, ok: bool) {
	NS.scoped_autoreleasepool()
	value := NS.Pasteboard.generalPasteboard()->stringForType(NS.PasteboardTypeString)
	if value == nil {return "", false}
	crlf, _ := strings.replace_all(value->odinString(), "\r\n", "\n", context.temp_allocator)
	lf, _ := strings.replace_all(crlf, "\r", "\n", context.temp_allocator)
	return strings.clone(lf, allocator), true
}

_clipboard_write_impl :: proc(p: ^Platform, s: string) {
	NS.scoped_autoreleasepool()
	board := NS.Pasteboard.generalPasteboard()
	board->clearContents()
	value := NS.String.alloc()->initWithOdinString(s)
	defer value->release()
	board->setString(value, NS.PasteboardTypeString)
}

_window_show_impl :: proc(p: ^Platform, state: ^Window_State, activate: bool) {
	index := state_index(p, state)
	set_show_state(p, index, .Show if activate else .Show_Inactive)
}

// What window_show, window_act, and the window's own buttons ask of its show state.
Show_Request :: enum u8 {
	Show,
	Show_Inactive,
	Minimize,
	Maximize,
	Restore,
}

// The one place that changes whether a window shows, and its minimized and
// maximized state, and the only reader of Desc.hidden after init. AppKit shows a
// window that it miniaturizes or zooms, so a hidden window keeps that state
// itself and only sets its frame, which shows nothing.
set_show_state :: proc(p: ^Platform, index: int, request: Show_Request) {
	b := (^AppKit)(p.backend)
	w := &b.windows[index]
	if !p.desc.hidden {
		switch request {
		case .Show:
			b.app->activate()
			w.window->makeKeyAndOrderFront(nil)
		case .Show_Inactive:
			// In front of the other windows, but neither key nor active.
			w.window->orderFrontRegardless()
		case .Minimize:
			w.window->miniaturize(nil)
		case .Maximize, .Restore:
			if w.window->isMiniaturized() {
				w.window->deminiaturize(nil)
			} else if w.window->isZoomed() == (request == .Restore) {
				w.window->zoom(nil)
			}
		}
		read_client_size(p, index)
		return
	}
	switch request {
	case .Show, .Show_Inactive:
	case .Minimize:
		w.minimized = true
	case .Maximize, .Restore:
		if w.minimized {
			fmt.eprintfln("odgx: platform: a hidden window cannot leave the minimized state without being shown, so the %v is dropped", request)
			return
		}
		if request == .Maximize && !w.maximized {
			w.restore_frame = w.window->frame()
			screen := w.window->screen()
			if screen == nil {screen = NS.Screen.mainScreen()}
			if screen != nil {w.window->setFrame(screen->visibleFrame(), false)}
			w.maximized = true
		} else if request == .Restore && w.maximized {
			w.window->setFrame(w.restore_frame, false)
			w.maximized = false
		}
	}
	read_client_size(p, index)
}

_window_act_impl :: proc(p: ^Platform, w: Window, action: ui.Window_Action) {
	b := (^AppKit)(p.backend)
	index := int(w - 1)
	#partial switch _ in action {
	case ui.Minimize_Window:
		set_show_state(p, index, .Minimize)
	case ui.Toggle_Maximize:
		maximized := b.windows[index].maximized if p.desc.hidden else b.windows[index].window->isZoomed()
		set_show_state(p, index, .Restore if maximized else .Maximize)
	case ui.Close_Window:
		// The same request as the window's close button: the host decides.
		emit(b, w, .Close_Requested)
	}
}

// Frees everything the window's slot owns. destroy reaches it too, because it
// closes every window still open.
_window_close_impl :: proc(p: ^Platform, closed: Window) {
	NS.scoped_autoreleasepool()
	b := (^AppKit)(p.backend)
	index := int(closed - 1)
	w := &b.windows[index]
	if w.refresh != nil {refresh_clock_stop(w.refresh)}
	(^View_Data)(ObjC.object_getIndexedIvars(NS.id(w.view)))^ = {}
	w.window->setDelegate(nil)
	w.window->close()
	w.window->release()
	b.pending[index] = {}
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
	text_input_destroy(b, &w.input)
	b.windows[index] = {}
}

_window_publish_impl :: proc(p: ^Platform, state: ^Window_State, out: ui.Window_Out) {
	b := (^AppKit)(p.backend)
	index := state_index(p, state)
	w := &b.windows[index]
	if out.cursor != state.published.cursor && w.inside {b.cursors[out.cursor]->set()}
	caption: f32
	regions := out.regions
	for region in regions[:clamp(out.region_count, 0, len(regions))] {
		if region.zone == .Caption {caption = max(caption, region.rect.max.y)}
	}
	if caption != w.caption {
		w.caption = caption
		place_traffic_lights(w)
	}
	publish_text_input(p, index, out)
}

_surface_target_impl :: proc(state: ^Window_State) -> gpu.Target {
	view := (^NS.View)(nil)
	window := (^NS.Window)(state.native)
	if window != nil {view = window->contentView()}
	return gpu.Metal_Layer_Target{layer = view->layer() if view != nil else nil}
}

_pump_impl :: proc(p: ^Platform, timeout_ms: i64, waitables: []rawptr, out: ^[dynamic]Event_Out, event_allocator: runtime.Allocator) {
	NS.scoped_autoreleasepool()
	b := (^AppKit)(p.backend)
	b.out = out
	b.event_allocator = event_allocator
	b.ctx = context
	defer b.out = nil
	start := len(out)
	for event in b.pending_input[:b.pending_input_len] {
		append(out, Event_Out{window = event.window, event = event_with_text_in(event.event, event_allocator, b.allocator)})
	}
	b.pending_input_len = 0
	for &kinds, i in b.pending {
		for kind in kinds {append(out, Event_Out{window = Window(i + 1), event = ui.Window_Event{kind = kind}})}
		kinds = {}
	}

	// The refresh signals of `waitables` wake the run loop through wake, so the
	// wait below ends for them as for any other wake.
	_ = waitables
	until: ^NS.Date
	switch {
	case len(out) > start || timeout_ms == 0:
		until = NS.Date.distantPast()
	case timeout_ms < 0:
		until = NS.Date.distantFuture()
	case:
		until = NS.Date.dateWithTimeIntervalSinceNow(NS.TimeInterval(timeout_ms) / 1000)
	}
	any_event := ~NS.EventMask{}
	for i := 0; i < MAX_EVENTS_PER_PUMP; i += 1 {
		event := b.app->nextEventMatchingMask(any_event, until, NS.DefaultRunLoopMode, true)
		if event == nil {break}
		dispatch_event(b, event)
		until = NS.Date.distantPast()
	}
}

// AppKit sends a key's release to nobody while Command is held, so such a
// release goes to the key window directly.
dispatch_event :: proc(b: ^AppKit, event: ^NS.Event) {
	if event->type() == .KeyUp && .Command in event->modifierFlags() {
		if key := b.app->keyWindow(); key != nil {
			key->sendEvent(event)
			return
		}
	}
	b.app->sendEvent(event)
}

// Lets the host run due frames while AppKit holds the thread in a loop of its
// own. Only from inside pump: elsewhere the host is already running.
modal_tick :: proc(p: ^Platform) {
	b := (^AppKit)(p.backend)
	if b.out != nil && p.desc.on_modal_tick != nil {p.desc.on_modal_tick(p.desc.user)}
}

// The monotonic clock of mach_absolute_time, in nanoseconds. Contextless, for
// the display link's thread.
_now_ns_impl :: proc "contextless" () -> i64 {
	@(static) timebase: Mach_Timebase
	if timebase.denom == 0 {mach_timebase_info(&timebase)}
	return mach_to_ns(mach_absolute_time(), timebase)
}

mach_to_ns :: proc "contextless" (ticks: u64, timebase: Mach_Timebase) -> i64 {
	return i64(u128(ticks) * u128(timebase.numer) / u128(timebase.denom))
}

// The kernel records the process's start on the mach_absolute_time clock.
_process_start_ns_impl :: proc() -> i64 {
	info: Rusage_Info_V0
	if proc_pid_rusage(getpid(), RUSAGE_INFO_V0, &info) != 0 {return _now_ns_impl()}
	timebase: Mach_Timebase
	mach_timebase_info(&timebase)
	return mach_to_ns(info.proc_start_abstime, timebase)
}

emit :: proc(b: ^AppKit, w: Window, kind: ui.Window_Event_Kind) {
	if b.out != nil {
		append(b.out, Event_Out{window = w, event = ui.Window_Event{kind = kind}})
	} else {
		b.pending[w - 1] += {kind}
	}
}

// Where an input event's text is allocated: the pump's event allocator, or
// the platform's own while no pump runs.
text_allocator :: proc(b: ^AppKit) -> runtime.Allocator {
	return b.event_allocator if b.out != nil else b.allocator
}

emit_input :: proc(b: ^AppKit, w: Window, event: ui.Event) {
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

discard_pending_input :: proc(b: ^AppKit) {
	for event in b.pending_input[:b.pending_input_len] {free_event_text(event.event, b.allocator)}
	b.pending_input_len = 0
}

// A point in the content view, from a point in its window, as logical pixels
// with y down from the top. The content view fills the window's content area.
view_point :: proc(w: ^AppKit_Window, in_window: NS.Point) -> ui.Logical {
	height := w.view->bounds().size.height
	return {f32(in_window.x), f32(height - in_window.y)}
}
