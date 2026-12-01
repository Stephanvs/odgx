package host

import "base:runtime"
import "core:fmt"
import "core:image/png"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "odgx:gpu"
import "odgx:platform"
import "odgx:ui"

// Seeing and driving a running program, switched on by environment variables:
//   ODGX_TRACE=1        one line per frame on stderr: why it ran, build passes,
//                          CPU time, whether it presented, and the limits it ran
//                          into, if any; and the startup trace
//   ODGX_TRACE=startup  only where the time from process start to the first
//                          presented frame went, how each window presents, and
//                          when the windows moved to the hardware device
//   ODGX_CAPTURE=<dir>  every presented frame of each window as <dir>/<window>-<frame>.png
//   ODGX_SCRIPT=<file>  events the host injects, in the format of script.odin; the
//                          window is shown without taking focus
//   ODGX_HIDDEN=1       windows are never shown, but run and draw as usual: for a
//                          script that drives them on a desktop someone is using
//   ODGX_RECORD=<file>  the real input the host receives, in that same format

// A script being played.
Script_Run :: struct {
	source:    []u8, // the file; command text points into it
	commands:  [dynamic]Script_Command,
	next:      int, // the next command to run
	resume_ns: i64, // a wait holds the script until then; 0 = not started
}

Recorder :: struct {
	file:    ^os.File,
	last_ns: i64, // the time of the last recorded event, for the waits between them
}

// Call sites whose finding was printed. Printing stops when the table is full.
MAX_FINDING_SITES :: 64

// What ODGX_TRACE prints.
Trace :: enum u8 {
	Frames, // one line per frame, and one per script command
	Startup, // where the time to the first presented frame went, and each window's presentation
}

// The parts of startup, in the order they start. Each is measured from the end
// of the one before, on one clock, from the moment the OS created the process.
// The device is created on a thread of its own from the start of host.init
// until the first window waits for it, so its own steps (gpu.Device_Step)
// overlap the parts up to Device_Wait.
Startup_Part :: enum u8 {
	Before_Init, // the OS loader, the runtime, and main up to host.init
	Platform, // platform.init
	Fonts, // the default font set and the application's icon font
	Text_System, // text.system_init
	Services, // theme, keymap, and retained store
	Application, // from host.init's return to host.open_window
	Window_Open, // platform.window_open
	Device_Wait, // the main thread waiting for the device
	Surface, // gpu.surface_create
	First_Frame, // ui.context_init, then the first frame's build, upload, render, and present
}

@(private, rodata)
STARTUP_LABELS := [Startup_Part]string {
	.Before_Init = "process start to host.init",
	.Platform    = "platform.init",
	.Fonts       = "fonts",
	.Text_System = "text system",
	.Services    = "theme, keymap, retained store",
	.Application = "host.init to host.open_window",
	.Window_Open = "platform.window_open",
	.Device_Wait = "waiting for the gpu device",
	.Surface     = "gpu.surface_create",
	.First_Frame = "first frame, up to its present",
}

@(private, rodata)
DEVICE_STEP_LABELS := [gpu.Device_Step]string {
	.Device   = "  gpu device and context",
	.Pipeline = "  gpu shaders and pipeline",
	.Buffers  = "  gpu instance and table buffers",
	.Atlases  = "  gpu atlas arrays",
}

// Where startup's time went, as laps of one clock.
Startup_Trace :: struct {
	parts: [Startup_Part]i64, // nanoseconds
	lap:   i64, // when the part being measured began, on the platform.now_ns clock
	ended: bool, // a window presented its first frame: later windows are not startup
}

Observe :: struct {
	started_ns:    i64, // host.init: trace times count from here
	captures_dir:  string, // ODGX_CAPTURE, owned: every presented frame is written there
	script:        Script_Run,
	scripted:      bool, // ODGX_SCRIPT names a script
	recorder:      Recorder,
	finding_sites: [MAX_FINDING_SITES]runtime.Source_Code_Location,
	finding_count: int,
	startup:       Startup_Trace,
	hardware_ns:   i64, // when the hardware device of a software-first start was there; 0 = not yet
	clipboard:     string, // a scripted run's clipboard
	hidden:        bool, // ODGX_HIDDEN: passed to platform.Desc.hidden, which keeps every window hidden
}

// Reads the environment. A script that cannot be read or parsed stops init,
// with the line at fault on stderr.
@(private)
observe_init :: proc(h: ^Host) -> Script_Error {
	o := &h.observe
	o.started_ns = platform.now_ns()
	if value, found := os.lookup_env("ODGX_TRACE", context.temp_allocator); found && value != "" && value != "0" {
		h.trace = {.Startup} if value == "startup" else {.Frames, .Startup}
	}
	if value, found := os.lookup_env("ODGX_HIDDEN", context.temp_allocator); found && value != "" && value != "0" {o.hidden = true}
	if dir, found := os.lookup_env("ODGX_CAPTURE", context.temp_allocator); found && dir != "" {
		o.captures_dir = strings.clone(dir)
		h.capture_dir = o.captures_dir
	}
	if h.capture_dir != "" {_ = os.make_directory_all(h.capture_dir)}
	if path, found := os.lookup_env("ODGX_SCRIPT", context.temp_allocator); found && path != "" {
		o.scripted = true
		source, read_err := os.read_entire_file(path, context.allocator)
		if read_err != nil {
			fmt.eprintfln("odgx: ODGX_SCRIPT: cannot read %s: %v", path, read_err)
			return .Unreadable
		}
		o.script.source = source
		commands, err, line := script_parse(string(source))
		o.script.commands = commands
		if err != .None {
			fmt.eprintfln("odgx: ODGX_SCRIPT: %s:%d: %v", path, line, err)
			return err
		}
	}
	if path, found := os.lookup_env("ODGX_RECORD", context.temp_allocator); found && path != "" {
		file, err := os.create(path)
		if err != nil {
			fmt.eprintfln("odgx: ODGX_RECORD: cannot create %s: %v", path, err)
		} else {
			o.recorder.file = file
		}
	}
	return .None
}

@(private)
observe_destroy :: proc(h: ^Host) {
	o := &h.observe
	if o.recorder.file != nil {os.close(o.recorder.file)}
	delete(o.script.commands)
	delete(o.script.source)
	delete(o.captures_dir)
	delete(o.clipboard)
}

// ODGX_SCRIPT names a script, whatever it holds: a script of comments only
// still keeps the run from the system's clipboard, focus, and dialogs.
@(private)
scripted :: proc(h: ^Host) -> bool {
	return h.observe.scripted
}

// A script has commands left to run.
@(private)
script_playing :: proc(h: ^Host) -> bool {
	s := &h.observe.script
	return s.next < len(s.commands)
}

// "Input+Animation": compact, and one token for a reader that splits on spaces.
@(private)
reasons_text :: proc(reasons: Frame_Reasons) -> string {
	b := strings.builder_make(context.temp_allocator)
	for reason in Frame_Reason {
		if reason not_in reasons {continue}
		if strings.builder_len(b) > 0 {strings.write_byte(&b, '+')}
		fmt.sbprint(&b, reason)
	}
	return strings.to_string(b)
}

// Starts the script's clock and the recording's when the loop starts.
@(private)
observe_start :: proc(h: ^Host, now_ns: i64) {
	o := &h.observe
	if o.script.resume_ns == 0 {o.script.resume_ns = now_ns}
	if o.recorder.last_ns == 0 {o.recorder.last_ns = now_ns}
}

// When the script next has something to do; 0 = never.
@(private)
script_deadline :: proc(h: ^Host) -> i64 {
	s := &h.observe.script
	return s.resume_ns if script_playing(h) else 0
}

@(private)
ms_since :: proc(h: ^Host, now_ns: i64) -> f64 {
	return f64(now_ns - h.observe.started_ns) / 1e6
}

// The commands that wait until the window's queued events have run: a capture
// shows them drawn, and a quit does not drop them.
@(private)
AFTER_QUEUED_EVENTS :: bit_set[Script_Op]{.Capture, .Dialog, .Dialog_Cancel, .Quit}

// Runs the script's commands that are due. Called at the end of a tick, after
// the frames.
@(private)
script_step :: proc(h: ^Host, now_ns: i64) {
	s := &h.observe.script
	for s.next < len(s.commands) && now_ns >= s.resume_ns {
		slot := first_window(h)
		if slot == nil {return}
		// Queued events include the ones earlier commands of this step queued,
		// and a burst cut short at MAX_BURST_FRAMES: the next tick runs them first.
		if s.commands[s.next].op in AFTER_QUEUED_EVENTS && len(slot.events) > 0 {return}
		c := s.commands[s.next]
		s.next += 1
		if .Frames in h.trace {fmt.eprintfln("odgx: script at=%.1fms %s", ms_since(h, platform.now_ns()), script_format(c))}
		switch c.op {
		case .Wait:
			// From now, not from the tick: a capture before it may have taken a while.
			s.resume_ns = platform.now_ns() + c.ms * 1_000_000
		case .Move:
			append(&slot.events, ui.Pointer_Event{kind = .Move, pos = c.pos, time_ns = now_ns})
		case .Click, .Down, .Up:
			append(&slot.events, ui.Pointer_Event{kind = .Move, pos = c.pos, time_ns = now_ns})
			if c.op != .Up {append(&slot.events, ui.Pointer_Event{kind = .Down, pos = c.pos, button = .Left, time_ns = now_ns})}
			if c.op != .Down {append(&slot.events, ui.Pointer_Event{kind = .Up, pos = c.pos, button = .Left, time_ns = now_ns})}
		case .Scroll:
			append(&slot.events, ui.Scroll_Event{pos = c.pos, delta = c.delta})
		case .Type:
			queue_typing(slot, c.text, now_ns)
		case .Key:
			queue_chord(h, slot, c.text, now_ns)
		case .Capture:
			path := c.text
			if h.observe.captures_dir != "" && !filepath.is_abs(path) {
				path, _ = filepath.join({h.observe.captures_dir, path}, context.temp_allocator)
			}
			capture_window(h, slot, path)
		case .Dialog, .Dialog_Cancel:
			answer_dialog(h, slot, c)
		case .Quit:
			h.quit = true
			return
		}
	}
}

// Answers the window's open dialog request from the script, with the path made
// absolute as ui.Dialog_Event requires: a path that is absolute on this system
// is kept, any other is joined to the working directory, and both are cleaned
// of `.` and `..` by this system's rules. The file system is not asked, so the
// path need not exist. A command with no request open says so on stderr and
// does nothing else.
@(private)
answer_dialog :: proc(h: ^Host, slot: ^Window_Slot, c: Script_Command) {
	if slot.dialog == 0 {
		fmt.eprintfln("odgx: ODGX_SCRIPT: %s: the window has no dialog open", script_format(c))
		return
	}
	answer := ui.Dialog_Event{id = slot.dialog, outcome = .Cancelled}
	if c.op == .Dialog {
		path: string
		err: os.Error
		if os.is_absolute_path(c.text) {
			path, err = os.clean_path(c.text, event_allocator(h))
		} else {
			working: string
			working, err = os.get_working_directory(context.temp_allocator)
			if err == nil {path, err = os.join_path({working, c.text}, event_allocator(h))}
		}
		if err == nil {
			answer.outcome = .Chosen
			answer.paths = make([]string, 1, event_allocator(h))
			answer.paths[0] = path
		} else {
			fmt.eprintfln("odgx: ODGX_SCRIPT: %s: cannot make the path absolute: %v", script_format(c), err)
			answer.outcome = .Failed
		}
	}
	slot.dialog = 0
	append(&slot.events, answer)
}

@(private)
first_window :: proc(h: ^Host) -> ^Window_Slot {
	for &slot in h.windows {
		if slot.alive {return &slot}
	}
	return nil
}

// One press per character, as a US keyboard types it. Each event's text is a
// slice of `s`, which lives as long as the script.
@(private)
queue_typing :: proc(slot: ^Window_Slot, s: string, now_ns: i64) {
	for r, i in s {
		character := s[i:][:utf8.rune_size(r)]
		key, shift, found := us_key_of(r)
		if !found {
			append(&slot.events, ui.Text_Event{text = character})
			continue
		}
		mods := ui.Mods{.Shift} if shift else {}
		append(&slot.events, ui.Key_Event{key = key, mods = mods, down = true, text = character, time_ns = now_ns})
		append(&slot.events, ui.Key_Event{key = key, mods = mods, time_ns = now_ns})
	}
}

// Down and up for each keystroke. A character key with no Ctrl, Alt, or Super
// carries the character it types, as a real press would.
@(private)
queue_chord :: proc(h: ^Host, slot: ^Window_Slot, chord: string, now_ns: i64) {
	keys, n, err := ui.parse_chord(chord, ui.DEFAULT_OS)
	if err != .None {
		fmt.eprintfln("odgx: ODGX_SCRIPT: key %s: %v", chord, err)
		return
	}
	for stroke in keys[:n] {
		typed := ""
		us := US_KEYS[stroke.key]
		if stroke.mods <= {.Shift} {
			r := us.shifted if .Shift in stroke.mods else us.plain
			if r != 0 {typed = utf8.runes_to_string({r}, event_allocator(h))}
		}
		append(&slot.events, ui.Key_Event{key = stroke.key, mods = stroke.mods, down = true, text = typed, time_ns = now_ns})
		append(&slot.events, ui.Key_Event{key = stroke.key, mods = stroke.mods, time_ns = now_ns})
	}
}

// Writes the window's presented frame as a PNG. A failure is reported on
// stderr and changes nothing else.
@(private)
capture_window :: proc(h: ^Host, slot: ^Window_Slot, path: string) {
	if slot.presented == 0 {
		fmt.eprintfln("odgx: capture %s: the window has not presented a frame yet", path)
		return
	}
	img, err := gpu.capture(h.device, slot.surface)
	if err != .None {
		fmt.eprintfln("odgx: capture %s: %v", path, err)
		return
	}
	defer delete(img.pixels)
	if dir := filepath.dir(path); dir != "" {_ = os.make_directory_all(dir)}
	if save_err := png.save_to_file(path, &img); save_err != nil {
		fmt.eprintfln("odgx: capture %s: %v", path, save_err)
	}
}

// What the host does after a frame for an agent watching: the trace line, the
// first findings of each call site, and with ODGX_CAPTURE the PNG.
@(private)
observe_frame :: proc(h: ^Host, slot: ^Window_Slot, reasons: Frame_Reasons, r: ui.Frame_Result, start_ns, built_ns, done_ns: i64, presented: bool) {
	o := &h.observe
	index := slot_index(h, slot) + 1
	for finding in r.findings {
		loc: runtime.Source_Code_Location
		switch f in finding {
		case ui.Unsettled:
			loc = f.loc
		case ui.Unnamed_Control:
			loc = f.loc
		case ui.Unanchored_Float:
			loc = f.loc
		}
		seen := false
		for site in o.finding_sites[:o.finding_count] {
			if site == loc {seen = true}
		}
		if seen || o.finding_count == MAX_FINDING_SITES {continue}
		o.finding_sites[o.finding_count] = loc
		o.finding_count += 1
		fmt.eprintfln("odgx: window %d: finding: %v", index, finding)
	}
	if presented && !o.startup.ended {
		startup_lap(h, .First_Frame, done_ns)
		o.startup.ended = true
		if .Startup in h.trace {print_startup(h)}
	}
	if .Frames in h.trace {
		present := fmt.tprintf("%.2fms", f64(done_ns - built_ns) / 1e6) if presented else "no"
		over := fmt.tprintf(" over_limit=%v", r.over_limit) if r.over_limit != {} else ""
		fmt.eprintfln(
			"odgx: frame window=%d n=%d at=%.1fms why=%s passes=%d cpu=%.2fms present=%s asap=%v findings=%d%s",
			index,
			slot.cx.frame,
			ms_since(h, start_ns),
			reasons_text(reasons),
			slot.cx.pass + 1,
			f64(built_ns - start_ns) / 1e6,
			present,
			r.next.asap,
			len(r.findings),
			over,
		)
	}
	if presented && o.captures_dir != "" {
		capture_window(h, slot, fmt.tprintf("%s/%d-%05d.png", o.captures_dir, index, slot.cx.frame))
	}
}

// Ends the startup part that is being measured, at `now_ns`. Does nothing once
// startup has ended.
@(private)
startup_lap :: proc(h: ^Host, part: Startup_Part, now_ns := i64(0)) {
	s := &h.observe.startup
	if s.ended {return}
	now := now_ns if now_ns != 0 else platform.now_ns()
	s.parts[part] += now - s.lap
	s.lap = now
}

// Where the device's steps ran. On OpenGL the device makes its context, its
// pipeline, and its atlases when the first surface binds it, on the thread that
// creates that surface, so they are part of gpu.surface_create.
when ODIN_OS == .Linux {
	@(private)
	DEVICE_STEPS_AFTER :: Startup_Part.Surface
	@(private)
	DEVICE_STEPS_HEADING :: "odgx: startup  the %v device's OpenGL setup, part of gpu.surface_create above:"
} else {
	@(private)
	DEVICE_STEPS_AFTER :: Startup_Part.Before_Init
	@(private)
	DEVICE_STEPS_HEADING :: "odgx: startup  the %v device, on a thread of its own from here:"
}

@(private)
print_startup :: proc(h: ^Host) {
	s := &h.observe.startup
	total: i64
	for duration, part in s.parts {
		total += duration
		fmt.eprintfln("odgx: startup  %-34s %8.2f ms", STARTUP_LABELS[part], f64(duration) / 1e6)
		if part == DEVICE_STEPS_AFTER && h.device != nil {
			fmt.eprintfln(DEVICE_STEPS_HEADING, h.device.adapter)
			print_device_steps(h.device)
		}
	}
	fmt.eprintfln("odgx: startup  %-34s %8.2f ms, from the %v device", "first present after process start", f64(total) / 1e6, h.device.adapter)
}

@(private)
print_device_steps :: proc(device: ^gpu.Device) {
	total: time.Duration
	for step_time, step in device.created_in {
		total += step_time
		fmt.eprintfln("odgx: startup  %-34s %8.2f ms", DEVICE_STEP_LABELS[step], f64(step_time / time.Nanosecond) / 1e6)
	}
	fmt.eprintfln("odgx: startup  %-34s %8.2f ms", "  gpu device created in", f64(total / time.Nanosecond) / 1e6)
}

// The hardware device of a software-first start is there, and the windows
// start to move to it.
@(private)
observe_hardware_ready :: proc(h: ^Host, device: ^gpu.Device) {
	now := platform.now_ns()
	h.observe.hardware_ns = now
	if .Startup not_in h.trace {return}
	fmt.eprintfln("odgx: startup  the Hardware device was there %.2f ms after process start, from its own thread:", f64(now - platform.process_start_ns()) / 1e6)
	print_device_steps(device)
}

// The last window that showed a frame of the software device has presented on
// the hardware device, and the software device is gone.
@(private)
observe_moved :: proc(h: ^Host) {
	if .Startup not_in h.trace {return}
	now := platform.now_ns()
	fmt.eprintfln(
		"odgx: startup  moved every window to the Hardware device %.2f ms after process start, %.2f ms after it was there",
		f64(now - platform.process_start_ns()) / 1e6,
		f64(now - h.observe.hardware_ns) / 1e6,
	)
}

// Traces how the window in slot `index` presents, and warns when it fell back
// to a swap chain of its own, which shows stale edges while it is resized.
@(private)
observe_presentation :: proc(h: ^Host, index: int) {
	presentation := gpu.surface_presentation(h.device, h.windows[index].surface)
	if .Startup in h.trace {fmt.eprintfln("odgx: window %d: presentation %v", index + 1, presentation)}
	// Linux has no composition surface: .Window is how every window presents there.
	if presentation == .Window && ODIN_OS == .Windows {
		fmt.eprintfln("odgx: window %d: warning: no DirectComposition; the window presents through a swap chain of its own, and a resize shows what the OS paints until the next frame", index + 1)
	}
}

// Writes real input to ODGX_RECORD, with a wait for the time between events.
@(private)
record_event :: proc(h: ^Host, event: ui.Event, now_ns: i64) {
	rec := &h.observe.recorder
	if rec.file == nil {return}
	c, found := record_command(event)
	if !found {return}
	at := now_ns
	#partial switch e in event {
	case ui.Pointer_Event:
		at = e.time_ns
	case ui.Key_Event:
		at = e.time_ns
	}
	if ms := (at - rec.last_ns) / 1_000_000; ms > 0 {
		fmt.fprintfln(rec.file, "wait %d", ms)
		rec.last_ns += ms * 1_000_000
	}
	fmt.fprintln(rec.file, script_format(c))
}
