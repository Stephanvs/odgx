// A manual check of the platform layer with the custom frame: dragging,
// snapping, resizing while the window keeps drawing, the caption buttons,
// moving between monitors, and the input events, each printed as it arrives
// (pointer moves excepted). The input method's candidate window should open at
// the short line under the title bar.
//
// Run from trellis/:
//   odin run tests/platform/frame -collection:trellis=. -out:build/frame.exe
//   build/frame.exe --hidden   draws one frame into the hidden window, writes it
//                              to build/captures/frame-hidden.png, and exits
package frame

import "core:fmt"
import "core:image/png"
import "core:os"
import "trellis:draw"
import "trellis:gpu"
import "trellis:platform"
import "trellis:ui"

TITLE_BAR :: 32
BUTTON :: 46
CARET :: ui.Rect{{20, 60}, {22, 80}}
HIDDEN_CAPTURE :: "build/captures/frame-hidden.png"

App :: struct {
	p:       platform.Platform,
	w:       platform.Window,
	device:  ^gpu.Device,
	surface: gpu.Surface,
	list:    draw.List,
	pointer: ui.Logical,
}

main :: proc() {
	hidden := len(os.args) > 1 && os.args[1] == "--hidden"
	if message := run(hidden); message != "" {
		fmt.eprintln("frame:", message)
		os.exit(1)
	}
}

run :: proc(hidden: bool) -> string {
	app: App
	on_modal_tick :: proc(user: rawptr) {render((^App)(user))}
	if err := platform.init(&app.p, {app_name = "frame", on_modal_tick = on_modal_tick, user = &app}); err != .None {
		return fmt.tprint("platform.init:", err)
	}
	defer platform.destroy(&app.p)
	w, open_err := platform.window_open(&app.p, {title = "Trellis frame check", size = {640, 400}, chrome = .Custom})
	if open_err != .None {return fmt.tprint("platform.window_open:", open_err)}
	app.w = w
	device, device_err := gpu.device_create({})
	if device_err != .None {return fmt.tprint("gpu.device_create:", device_err)}
	defer gpu.device_destroy(device)
	app.device = device
	surface, surface_err := gpu.surface_create(device, platform.surface_target(&app.p, w), size_px(&app))
	if surface_err != .None {return fmt.tprint("gpu.surface_create:", surface_err)}
	app.surface = surface
	if draw.list_init(&app.list, 64) != nil {return "out of memory"}
	defer draw.list_destroy(&app.list)

	render(&app)
	if hidden {
		img, capture_err := gpu.capture(device, surface)
		if capture_err != .None {return fmt.tprint("gpu.capture:", capture_err)}
		defer delete(img.pixels)
		os.make_directory_all("build/captures")
		if err := png.save_to_file(HIDDEN_CAPTURE, &img); err != nil {return fmt.tprint("cannot write", HIDDEN_CAPTURE, err)}
		fmt.println("frame: wrote", HIDDEN_CAPTURE, "at", platform.window_info(&app.p, w))
		return ""
	}
	platform.window_show(&app.p, w)
	events: [dynamic]platform.Event_Out
	defer delete(events)
	for {
		clear(&events)
		platform.pump(&app.p, -1, nil, &events, context.temp_allocator)
		for out in events {
			if pointer, ok := out.event.(ui.Pointer_Event); ok {
				app.pointer = pointer.pos
				if pointer.kind == .Move {continue}
			}
			fmt.println(out.event)
			if window, ok := out.event.(ui.Window_Event); ok && window.kind == .Close_Requested {return ""}
		}
		render(&app)
		free_all(context.temp_allocator)
	}
}

size_px :: proc(app: ^App) -> [2]i32 {
	info := platform.window_info(&app.p, app.w)
	size := draw.to_target(info.size, info.scale)
	return {i32(size.x + 0.5), i32(size.y + 0.5)}
}

// A title bar with three buttons on the right, published as hit regions, and
// the caret of a text field with focus.
render :: proc(app: ^App) {
	info := platform.window_info(&app.p, app.w)
	if info.occluded {return}
	out := ui.Window_Out{ime = {active = true, caret = CARET}, region_count = 4}
	right := info.size.x
	out.regions[0] = {{{right - BUTTON, 0}, {right, TITLE_BAR}}, .Close}
	out.regions[1] = {{{right - 2 * BUTTON, 0}, {right - BUTTON, TITLE_BAR}}, .Maximize}
	out.regions[2] = {{{right - 3 * BUTTON, 0}, {right - 2 * BUTTON, TITLE_BAR}}, .Minimize}
	out.regions[3] = {{{0, 0}, {right, TITLE_BAR}}, .Caption}
	platform.window_publish(&app.p, app.w, &out)

	size := size_px(app)
	if gpu.surface_resize(app.device, app.surface, size) == .Device_Lost {return}
	draw.list_reset(&app.list, size, draw.hex(0x1E1F22FF))
	s := info.scale
	draw.push(&app.list, draw.rect_instance(draw.rect_to_target(out.regions[3].rect, s), draw.hex(0x2B2D30FF)))
	for region in out.regions[:3] {
		hovered := draw.rect_contains(region.rect, app.pointer)
		color: u32 = 0x2B2D30FF
		if hovered {color = 0xC42B1CFF if region.zone == .Close else 0x3C3F45FF}
		inner := ui.Rect{region.rect.min + {16, 15}, region.rect.max - {16, 15}}
		draw.push(&app.list, draw.rect_instance(draw.rect_to_target(region.rect, s), draw.hex(color)))
		draw.push(&app.list, draw.rect_instance(draw.rect_to_target(inner, s), draw.hex(0xDCE0E5FF)))
	}
	draw.push(&app.list, draw.rect_instance(draw.rect_to_target(CARET, s), draw.hex(0x74ADE8FF)))
	gpu.render(app.device, app.surface, &app.list)
}
