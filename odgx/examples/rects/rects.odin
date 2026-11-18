// Run from trellis/:  odin run examples/rects -collection:trellis=.
//
// One window with one fixed scene (scene.odin), drawn by the GPU backend with no
// UI and no text: rounded rectangles, borders, shadows, a clip, and a transform.
// It redraws when the window is resized or exposed.
//
//   rects [--adapter hardware|software] [--capture <png>]
//
// --capture renders a few frames into a small window that does not take focus,
// reads the swap chain's last frame back with gpu.capture, writes it as a PNG,
// and exits.
package rects

import "core:fmt"
import "core:image/png"
import "core:os"
import "trellis:draw"
import "trellis:gpu"
import "trellis:platform"
import "trellis:ui"

CAPTURE_FRAMES :: 3

Options :: struct {
	adapter: gpu.Adapter,
	capture: string, // the PNG to write; empty = run interactively
}

main :: proc() {
	options, ok := parse_options(os.args[1:])
	if !ok {
		fmt.eprintln("usage: rects [--adapter hardware|software] [--capture <png>]")
		os.exit(2)
	}
	if message := run(options); message != "" {
		fmt.eprintln("rects:", message)
		os.exit(1)
	}
}

parse_options :: proc(args: []string) -> (options: Options, ok: bool) {
	for i := 0; i < len(args); i += 1 {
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
	p: platform.Platform
	if err := platform.init(&p, {app_name = "rects"}); err != .None {return fmt.tprint("platform.init:", err)}
	defer platform.destroy(&p)
	window, window_err := platform.window_open(&p, {title = "Trellis rects", size = SCENE_SIZE, chrome = .System})
	if window_err != .None {return fmt.tprint("platform.window_open:", window_err)}

	device, device_err := gpu.device_create({adapter = options.adapter})
	if device_err != .None {return fmt.tprint("gpu.device_create:", device_err)}
	defer gpu.device_destroy(device)
	surface, surface_err := gpu.surface_create(device, platform.surface_target(&p, window), physical_size(&p, window))
	if surface_err != .None {return fmt.tprint("gpu.surface_create:", surface_err)}

	list: draw.List
	if draw.list_init(&list, 64) != nil {return "out of memory"}
	defer draw.list_destroy(&list)
	events: [dynamic]platform.Event_Out
	defer delete(events)

	if message := render_frame(&p, window, device, surface, &list); message != "" {return message}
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
		if make_err := os.make_directory_all(dir); make_err != nil {return fmt.tprint("cannot create", dir, make_err)}
	}
	if save_err := png.save_to_file(path, &img); save_err != nil {return fmt.tprint("cannot write", path, save_err)}
	fmt.printfln("rects: wrote %s (%d x %d)", path, img.width, img.height)
	return ""
}
