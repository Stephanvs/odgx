// Run from odgx/:  odin run examples/text -collection:odgx=.
//
// A type specimen drawn by the GPU backend with `text` and `draw` alone, with
// no ui: the UI font at four sizes and in semibold, the code font with its
// ligatures, a wrapped paragraph, icons, Chinese and Japanese through the OS
// fallback faces, and dark text on a light panel (specimen.odin). It is the
// picture to compare with another renderer, such as Zed's, to judge how crisp
// the portable rasterizer is.
//
//   text [--scale 1|1.25|1.5|2] [--adapter hardware|software] [--capture <png>]
//
// --scale draws at that scale whatever the monitor's is. --capture renders
// offscreen, with no window, writes the PNG, and exits; it uses the software
// adapter unless --adapter says otherwise, and scale 1 unless --scale does.
//
// With ODGX_HIDDEN=1 the window is never shown, as a host's windows are not.
package specimen

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "odgx:draw"
import "odgx:gpu"
import "odgx:platform"
import "odgx:text"
import "odgx:ui"

@(rodata)
ICON_FONT := #load("../workbench/icons.ttf")

// Frames a capture may take before every glyph has been rasterized. The raster
// budget defers glyphs past its limit to the next frame.
SETTLE_FRAMES :: 16

MAX_INSTANCES :: 8192

// The scales --scale accepts, as written on the command line.
@(rodata)
SCALE_ARGS := [?]struct {
	arg:   string,
	scale: f32,
}{{"1", 1}, {"1.25", 1.25}, {"1.5", 1.5}, {"2", 2}}

Options :: struct {
	scale:   f32, // 0 = the monitor's scale (window), 1 (capture)
	adapter: Maybe(gpu.Adapter), // nil = hardware (window), software (capture)
	capture: string, // the PNG to write; empty = run interactively
}

main :: proc() {
	options, ok := parse_options(os.args[1:])
	if !ok {
		fmt.eprintln("usage: text [--scale 1|1.25|1.5|2] [--adapter hardware|software] [--capture <png>]")
		os.exit(2)
	}
	message := run_window(options) if options.capture == "" else run_capture(options)
	if message != "" {
		fmt.eprintln("text:", message)
		os.exit(1)
	}
}

parse_options :: proc(args: []string) -> (options: Options, ok: bool) {
	for i := 0; i < len(args); i += 2 {
		if i + 1 >= len(args) {return {}, false}
		value := args[i + 1]
		switch args[i] {
		case "--scale":
			for known in SCALE_ARGS {
				if value == known.arg {options.scale = known.scale}
			}
			if options.scale == 0 {return {}, false}
		case "--adapter":
			switch value {
			case "hardware":
				options.adapter = .Hardware
			case "software":
				options.adapter = .Software
			case:
				return {}, false
			}
		case "--capture":
			options.capture = value
		case:
			return {}, false
		}
	}
	return options, true
}

// Loads the embedded faces, the workbench's icon font, and, when system_fonts is
// set, the OS fallback faces that the Chinese and Japanese lines need.
load_fonts :: proc(fonts: ^text.Font_Set, system_fonts: bool) -> text.Error {
	text.font_set_load_default(fonts, system_fonts) or_return
	return text.font_set_add_face(fonts, .Icons, ICON_FONT)
}

// Draws one specimen frame: shape, rasterize, flush the atlas uploads, upload,
// and render. The list's uploads point into the text system's pages, so they
// are applied before the system's next frame.
render_frame :: proc(device: ^gpu.Device, surface: gpu.Surface, sys: ^text.System, list: ^draw.List, size_px: [2]i32, scale: f32, system_fonts: bool) -> (tally: Tally, status: gpu.Status) {
	text.begin_frame(sys)
	defer text.end_frame(sys)
	tally = specimen(list, sys, size_px, scale, system_fonts)
	text.flush_uploads(sys, list)
	if status = gpu.upload(device, list); status != .Ok {return}
	status = gpu.render(device, surface, list)
	return
}

// Renders the specimen at `scale` into an offscreen target on `adapter`, frame
// after frame until no glyph is deferred, and reads the last frame back.
// Returns an empty message on success, else what went wrong.
render_offscreen :: proc(fonts: ^text.Font_Set, scale: f32, system_fonts: bool, adapter: gpu.Adapter, allocator := context.allocator) -> (img: image.Image, message: string) {
	sys: text.System
	if err := text.system_init(&sys, fonts); err != .None {return {}, fmt.tprint("text.system_init:", err)}
	defer text.system_destroy(&sys)
	list: draw.List
	if draw.list_init(&list, MAX_INSTANCES) != nil {return {}, "out of memory"}
	defer draw.list_destroy(&list)

	device, device_err := gpu.device_create({adapter = adapter})
	if device_err != .None {return {}, fmt.tprint("gpu.device_create:", device_err)}
	defer gpu.device_destroy(device)
	size_px := specimen_size_px(scale)
	surface, surface_err := gpu.surface_create(device, gpu.Offscreen_Target{size_px}, size_px)
	if surface_err != .None {return {}, fmt.tprint("gpu.surface_create:", surface_err)}

	for _ in 0 ..< SETTLE_FRAMES {
		tally, status := render_frame(device, surface, &sys, &list, size_px, scale, system_fonts)
		free_all(context.temp_allocator)
		if status != .Ok {return {}, fmt.tprint("gpu:", status)}
		if tally.failed > 0 || tally.outside > 0 {return {}, fmt.tprintf("%v", tally)}
		if tally.deferred > 0 {continue}
		capture, capture_err := gpu.capture(device, surface, allocator)
		if capture_err != .None {return {}, fmt.tprint("gpu.capture:", capture_err)}
		return capture, ""
	}
	return {}, fmt.tprintf("glyphs still deferred after %d frames", SETTLE_FRAMES)
}

run_capture :: proc(options: Options) -> string {
	fonts: text.Font_Set
	if err := load_fonts(&fonts, true); err != .None {return fmt.tprint("loading fonts:", err)}
	defer text.font_set_destroy(&fonts)
	scale := options.scale if options.scale != 0 else 1
	img, message := render_offscreen(&fonts, scale, true, options.adapter.? or_else .Software)
	if message != "" {return message}
	defer delete(img.pixels)
	path := options.capture
	if dir := os.dir(path); dir != "" && !os.exists(dir) {
		if err := os.make_directory_all(dir); err != nil && err != os.General_Error.Exist {return fmt.tprint("cannot create", dir, err)}
	}
	if err := png.save_to_file(path, &img); err != nil {return fmt.tprint("cannot write", path, err)}
	fmt.printfln("text: wrote %s (%d x %d)", path, img.width, img.height)
	return ""
}

// One window, redrawn when it is resized or exposed, and again at once while
// glyphs are deferred.
run_window :: proc(options: Options) -> string {
	fonts: text.Font_Set
	if err := load_fonts(&fonts, true); err != .None {return fmt.tprint("loading fonts:", err)}
	defer text.font_set_destroy(&fonts)
	sys: text.System
	if err := text.system_init(&sys, &fonts); err != .None {return fmt.tprint("text.system_init:", err)}
	defer text.system_destroy(&sys)
	list: draw.List
	if draw.list_init(&list, MAX_INSTANCES) != nil {return "out of memory"}
	defer draw.list_destroy(&list)

	p: platform.Platform
	hidden, _ := os.lookup_env("ODGX_HIDDEN", context.temp_allocator)
	if err := platform.init(&p, {app_name = "text", hidden = hidden != "" && hidden != "0"}); err != .None {return fmt.tprint("platform.init:", err)}
	defer platform.destroy(&p)
	window, window_err := platform.window_open(&p, {title = "Odgx text", size = SPECIMEN_SIZE, chrome = .System})
	if window_err != .None {return fmt.tprint("platform.window_open:", window_err)}
	device, device_err := gpu.device_create({adapter = options.adapter.? or_else .Hardware})
	if device_err != .None {return fmt.tprint("gpu.device_create:", device_err)}
	defer gpu.device_destroy(device)
	surface, surface_err := gpu.surface_create(device, platform.surface_target(&p, window), window_size_px(&p, window))
	if surface_err != .None {return fmt.tprint("gpu.surface_create:", surface_err)}
	events: [dynamic]platform.Event_Out
	defer delete(events)

	shown := false
	redraw := true
	for {
		if redraw {
			redraw = false
			info := platform.window_info(&p, window)
			if !info.occluded {
				size_px := window_size_px(&p, window)
				if gpu.surface_resize(device, surface, size_px) == .Device_Lost {return "the GPU device was lost"}
				scale := options.scale if options.scale != 0 else info.scale
				tally, status := render_frame(device, surface, &sys, &list, size_px, scale, true)
				free_all(context.temp_allocator)
				if status == .Device_Lost {return "the GPU device was lost"}
				redraw = tally.deferred > 0
			}
			if !shown {
				platform.window_show(&p, window)
				shown = true
			}
		}
		clear(&events)
		platform.pump(&p, 0 if redraw else -1, nil, &events)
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
	}
}

window_size_px :: proc(p: ^platform.Platform, window: platform.Window) -> [2]i32 {
	info := platform.window_info(p, window)
	size := draw.to_target(info.size, info.scale)
	return {i32(size.x + 0.5), i32(size.y + 0.5)}
}
