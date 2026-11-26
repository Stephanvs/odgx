// Run from odgx/:  odin run examples/rects -collection:odgx=.
//
// One window with one fixed scene (scene.odin), drawn by the GPU backend with no
// UI and no text: rounded rectangles, borders, shadows, a clip, and a transform.
// It redraws when the window is resized or exposed.
//
//   rects [--adapter hardware|software] [--capture <png>] [--trace-startup]
//
// --capture renders a few frames into a small window that does not take focus,
// reads the swap chain's last frame back with gpu.capture, writes it as a PNG,
// and exits.
//
// --trace-startup prints how long each part of startup took, from the moment
// the OS created the process to the return of the first present, and exits
// without showing the window.
//
// With ODGX_HIDDEN=1 the window is never shown, as a host's windows are not.
package rects

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:time"
import "odgx:draw"
import "odgx:gpu"
import "odgx:platform"
import "odgx:ui"

CAPTURE_FRAMES :: 3

Options :: struct {
	adapter:       gpu.Adapter,
	capture:       string, // the PNG to write; empty = run interactively
	trace_startup: bool,
}

// The parts of startup that --trace-startup reports, in the order they start.
// The device's steps run on a thread of their own while the main thread opens
// the window, so the parts add up to more than the total. On OpenGL they run
// inside gpu.surface_create instead, and that part already counts them.
Startup_Part :: enum {
	Before_Main,
	Device,
	Pipeline,
	Buffers,
	Atlases,
	Platform_Init,
	Window_Open,
	Device_Wait,
	Surface_Create,
	First_Frame,
}

@(rodata)
STARTUP_LABELS := [Startup_Part]string {
	.Before_Main    = "process start to main",
	.Device         = "  gpu device and context",
	.Pipeline       = "  gpu shaders and pipeline",
	.Buffers        = "  gpu instance and table buffers",
	.Atlases        = "  gpu atlas arrays",
	.Platform_Init  = "platform.init",
	.Window_Open    = "platform.window_open",
	.Device_Wait    = "waiting for the gpu device",
	.Surface_Create = "gpu.surface_create",
	.First_Frame    = "first render and present",
}

// The duration of each part in nanoseconds, measured as laps of one clock.
Startup_Trace :: struct {
	parts: [Startup_Part]i64,
	start: i64, // when the OS created the process
	lap:   i64, // when the part being measured began
}

startup_lap :: proc(trace: ^Startup_Trace, part: Startup_Part) {
	now := platform.now_ns()
	trace.parts[part] = now - trace.lap
	trace.lap = now
}

print_startup :: proc(trace: Startup_Trace) {
	for duration, part in trace.parts {
		fmt.printfln("startup  %-34s %8.2f ms", STARTUP_LABELS[part], f64(duration) / 1e6)
	}
	fmt.printfln("startup  %-34s %8.2f ms", "first present after process start", f64(trace.lap - trace.start) / 1e6)
	when ODIN_OS == .Linux {fmt.println("startup  the four gpu steps ran inside gpu.surface_create, on the main thread")}
}

main :: proc() {
	options, ok := parse_options(os.args[1:])
	if !ok {
		fmt.eprintln("usage: rects [--adapter hardware|software] [--capture <png>] [--trace-startup]")
		os.exit(2)
	}
	if message := run(options); message != "" {
		fmt.eprintln("rects:", message)
		os.exit(1)
	}
}

parse_options :: proc(args: []string) -> (options: Options, ok: bool) {
	for i := 0; i < len(args); i += 1 {
		if args[i] == "--trace-startup" {
			options.trace_startup = true
			continue
		}
		if i + 1 >= len(args) {return {}, false}
		switch args[i] {
		case "--adapter":
			switch args[i + 1] {
			case "hardware":
				options.adapter = .Hardware
			case "software":
				options.adapter = .Software
			case:
				return {}, false
			}
		case "--capture":
			options.capture = args[i + 1]
		case:
			return {}, false
		}
		i += 1
	}
	return options, true
}

// Returns an empty string on success, else what went wrong.
run :: proc(options: Options) -> string {
	trace := Startup_Trace {
		start = platform.process_start_ns(),
	}
	trace.lap = trace.start
	startup_lap(&trace, .Before_Main)
	// The device is created while the window opens: the driver takes far longer.
	creation := gpu.device_create_start({adapter = options.adapter})
	p: platform.Platform
	hidden, _ := os.lookup_env("ODGX_HIDDEN", context.temp_allocator)
	platform_err := platform.init(&p, {app_name = "rects", hidden = hidden != "" && hidden != "0"})
	defer if platform_err == .None {platform.destroy(&p)}
	startup_lap(&trace, .Platform_Init)
	window: platform.Window
	window_err := platform_err
	if platform_err == .None {window, window_err = platform.window_open(&p, {title = "Odgx rects", size = SCENE_SIZE, chrome = .System})}
	startup_lap(&trace, .Window_Open)
	device, device_err := gpu.device_create_finish(creation)
	defer if device_err == .None {gpu.device_destroy(device)}
	startup_lap(&trace, .Device_Wait)
	if platform_err != .None {return fmt.tprint("platform.init:", platform_err)}
	if window_err != .None {return fmt.tprint("platform.window_open:", window_err)}
	if device_err != .None {return fmt.tprint("gpu.device_create:", device_err)}

	surface, surface_err := gpu.surface_create(device, platform.surface_target(&p, window), physical_size(&p, window))
	if surface_err != .None {return fmt.tprint("gpu.surface_create:", surface_err)}
	startup_lap(&trace, .Surface_Create)
	// Read after the first surface, which is where OpenGL makes the device.
	for step in gpu.Device_Step {
		trace.parts[Startup_Part(int(Startup_Part.Device) + int(step))] = i64(device.created_in[step] / time.Nanosecond)
	}

	list: draw.List
	if draw.list_init(&list, 64) != nil {return "out of memory"}
	defer draw.list_destroy(&list)
	events: [dynamic]platform.Event_Out
	defer delete(events)

	if message := render_frame(&p, window, device, surface, &list); message != "" {return message}
	startup_lap(&trace, .First_Frame)
	if options.trace_startup {
		print_startup(trace)
		fmt.printfln("startup  presentation %v", gpu.surface_presentation(device, surface))
		return ""
	}
	platform.window_show(&p, window, activate = options.capture == "")

	if options.capture != "" {
		for _ in 1 ..< CAPTURE_FRAMES {
			clear(&events)
			platform.pump(&p, 0, nil, &events)
			if message := render_frame(&p, window, device, surface, &list); message != "" {return message}
		}
		return save_capture(device, surface, options.capture)
	}

	for {
		clear(&events)
		platform.pump(&p, -1, nil, &events)
		redraw := false
		for e in events {
			#partial switch event in e.event {
			case ui.Window_Event:
				switch event.kind {
				case .Close_Requested:
					return ""
				case .Resized, .Scale_Changed, .Exposed:
					redraw = true
				case .Focus_Gained, .Focus_Lost:
				}
			}
		}
		if !redraw {continue}
		if message := render_frame(&p, window, device, surface, &list); message != "" {return message}
	}
}

physical_size :: proc(p: ^platform.Platform, window: platform.Window) -> [2]i32 {
	info := platform.window_info(p, window)
	size := draw.to_target(info.size, info.scale)
	return {i32(size.x + 0.5), i32(size.y + 0.5)}
}

// Draws the scene at the window's current size and scale. A minimized window is
// skipped; a lost device ends the program, since recovery belongs to the host.
render_frame :: proc(p: ^platform.Platform, window: platform.Window, device: ^gpu.Device, surface: gpu.Surface, list: ^draw.List) -> string {
	info := platform.window_info(p, window)
	if info.occluded {return ""}
	size_px := physical_size(p, window)
	if gpu.surface_resize(device, surface, size_px) == .Device_Lost {return "the GPU device was lost"}
	scene(list, size_px, info.scale)
	if gpu.render(device, surface, list) == .Device_Lost {return "the GPU device was lost"}
	return ""
}

save_capture :: proc(device: ^gpu.Device, surface: gpu.Surface, path: string) -> string {
	img, err := gpu.capture(device, surface)
	if err != .None {return fmt.tprint("gpu.capture:", err)}
	defer delete(img.pixels)
	if dir := os.dir(path); dir != "" && !os.exists(dir) {
		if make_err := os.make_directory_all(dir); make_err != nil && make_err != os.General_Error.Exist {return fmt.tprint("cannot create", dir, make_err)}
	}
	if save_err := png.save_to_file(path, &img); save_err != nil {return fmt.tprint("cannot write", path, save_err)}
	fmt.printfln("rects: wrote %s (%d x %d)", path, img.width, img.height)
	return ""
}
