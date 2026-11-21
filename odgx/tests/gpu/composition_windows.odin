package gpu_test

import "base:intrinsics"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"
import "odgx:draw"
import "odgx:gpu"

foreign import user32 "system:User32.lib"

@(default_calling_convention = "system")
foreign user32 {
	PrintWindow :: proc(hwnd: win32.HWND, hdc: win32.HDC, flags: win32.UINT) -> win32.BOOL ---
}

// Asks the compositor for what it shows of the window, DirectComposition included.
PW_RENDERFULLCONTENT :: 0x2

FILL :: 0x3574F0FF
EDGE :: 0xE5A50AFF
// How wide the frame's right and bottom edges are drawn in EDGE.
EDGE_WIDTH :: 8

// A window with no frame, so its client area is the whole window. It is not
// activated and stays off the taskbar. With `shown`, the compositor draws it,
// but it is cloaked before it is shown, so nobody at the desk sees it.
open_test_window :: proc(size: [2]i32, shown: bool) -> win32.HWND {
	win32.SetThreadDpiAwarenessContext(win32.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
	instance := win32.HINSTANCE(win32.GetModuleHandleW(nil))
	class := win32.WNDCLASSEXW {
		cbSize        = size_of(win32.WNDCLASSEXW),
		lpfnWndProc   = win32.DefWindowProcW,
		hInstance     = instance,
		lpszClassName = win32.L("OdgxGpuTest"),
	}
	// A second test finds the class registered already.
	win32.RegisterClassExW(&class)
	exstyle := win32.WS_EX_NOACTIVATE | win32.WS_EX_TOOLWINDOW
	hwnd := win32.CreateWindowExW(exstyle, win32.L("OdgxGpuTest"), win32.L("gpu_test"), win32.WS_POPUP, 64, 64, size.x, size.y, nil, nil, instance, nil)
	if hwnd != nil && shown {
		cloak := win32.BOOL(true)
		win32.DwmSetWindowAttribute(hwnd, u32(win32.DWMWINDOWATTRIBUTE.DWMWA_CLOAK), &cloak, size_of(cloak))
		win32.ShowWindow(hwnd, win32.SW_SHOWNA)
	}
	return hwnd
}

// The test frame: FILL with EDGE along the right and bottom edges, so a stretch
// moves the edges and anything the compositor fills in shows as neither.
edged_frame :: proc(list: ^draw.List, size: [2]i32, fill: u32 = FILL, edge: u32 = EDGE) {
	draw.list_reset(list, size, draw.hex(fill))
	w, h := f32(size.x), f32(size.y)
	draw.push(list, draw.rect_instance({{w - EDGE_WIDTH, 0}, {w, h}}, draw.hex(edge)))
	draw.push(list, draw.rect_instance({{0, h - EDGE_WIDTH}, {w, h}}, draw.hex(edge)))
}

// A pixel of the window that the compositor must show in a color: RGBA hex,
// as FILL and EDGE are written.
Probe :: struct {
	at:   [2]i32,
	want: u32,
}

// How long the compositor may take to show a present or a resize. It shows each
// at one of its own passes, and on a busy machine that pass can come many
// display refreshes later.
SHOW_TIMEOUT :: 2 * time.Second

// Reads the window after each composition pass until every probe shows its
// color, or SHOW_TIMEOUT passes. Returns the last read, in `allocator`, and nil
// when PrintWindow could not read the window.
read_when_shown :: proc(hwnd: win32.HWND, size: [2]i32, probes: []Probe, allocator := context.allocator) -> []u32 {
	start := time.tick_now()
	for {
		win32.DwmFlush()
		pixels := print_window(hwnd, size, allocator)
		shown := pixels != nil
		if shown {
			for p in probes {shown &&= near(rgb_at(pixels, size, p.at.x, p.at.y), p.want)}
		}
		if shown || time.tick_since(start) > SHOW_TIMEOUT {return pixels}
		delete(pixels, allocator)
	}
}

// What the compositor shows of the window, as BGRA rows of `size`.
print_window :: proc(hwnd: win32.HWND, size: [2]i32, allocator := context.temp_allocator) -> []u32 {
	info := win32.BITMAPINFO {
		bmiHeader = {
			biSize = size_of(win32.BITMAPINFOHEADER),
			biWidth = size.x,
			biHeight = -size.y, // top-down
			biPlanes = 1,
			biBitCount = 32,
			biCompression = win32.BI_RGB,
		},
	}
	dc := win32.CreateCompatibleDC(nil)
	defer win32.DeleteDC(dc)
	bits: rawptr
	bitmap := win32.CreateDIBSection(dc, &info, win32.DIB_RGB_COLORS, &bits, nil, 0)
	if bitmap == nil {return nil}
	defer win32.DeleteObject(win32.HGDIOBJ(bitmap))
	previous := win32.SelectObject(dc, win32.HGDIOBJ(bitmap))
	defer win32.SelectObject(dc, previous)
	if !PrintWindow(hwnd, dc, PW_RENDERFULLCONTENT) {return nil}
	pixels := make([]u32, int(size.x * size.y), allocator)
	copy(pixels, ([^]u32)(bits)[:len(pixels)])
	return pixels
}

// The pixel at (x, y) as 0xRRGGBB.
rgb_at :: proc(pixels: []u32, size: [2]i32, x, y: i32) -> u32 {
	return pixels[y * size.x + x] & 0xFFFFFF
}

near :: proc(rgb: u32, want: u32, tolerance: i32 = 8) -> bool {
	for shift in ([3]u32{0, 8, 16}) {
		a, b := i32((rgb >> shift) & 0xFF), i32((want >> 8 >> shift) & 0xFF)
		if abs(a - b) > tolerance {return false}
	}
	return true
}

@(test)
a_window_surface_is_composed :: proc(t: ^testing.T) {
	size := [2]i32{96, 64}
	hwnd := open_test_window(size, shown = false)
	if !testing.expect(t, hwnd != nil, "the test window opened") {return}
	defer win32.DestroyWindow(hwnd)
	d, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	s, surface_err := gpu.surface_create(d, gpu.Hwnd_Target{rawptr(hwnd)}, size)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	testing.expect_value(t, gpu.surface_presentation(d, s), gpu.Presentation.Composition)

	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	edged_frame(&list, size)
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
	img, capture_err := gpu.capture(d, s)
	if !testing.expect_value(t, capture_err, gpu.Error.None) {return}
	defer delete(img.pixels)
	testing.expect_value(t, [2]int{img.width, img.height}, [2]int{96, 64})
	testing.expect_value(t, [4]u8{img.pixels[0], img.pixels[1], img.pixels[2], img.pixels[3]}, [4]u8{0x35, 0x74, 0xF0, 0xFF})

	// A host recovering from a lost device recreates its surfaces on the same windows.
	gpu.surface_destroy(d, s)
	again, again_err := gpu.surface_create(d, gpu.Hwnd_Target{rawptr(hwnd)}, size)
	if !testing.expect_value(t, again_err, gpu.Error.None) {return}
	testing.expect_value(t, gpu.surface_presentation(d, again), gpu.Presentation.Composition)
}

// Red, green, then blue presented to a hidden window: after each present, a
// capture reads that frame and not an earlier one.
@(test)
a_capture_of_a_window_surface_reads_its_last_presented_frame :: proc(t: ^testing.T) {
	size := [2]i32{32, 16}
	hwnd := open_test_window(size, shown = false)
	if !testing.expect(t, hwnd != nil, "the test window opened") {return}
	defer win32.DestroyWindow(hwnd)
	d, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	s, surface_err := gpu.surface_create(d, gpu.Hwnd_Target{rawptr(hwnd)}, size)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}

	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	for color in ([]u32{0xFF0000FF, 0x00FF00FF, 0x0000FFFF}) {
		draw.list_reset(&list, size, draw.hex(color))
		testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
		img, capture_err := gpu.capture(d, s)
		if !testing.expect_value(t, capture_err, gpu.Error.None) {return}
		defer delete(img.pixels)
		testing.expect_value(t, [2]int{img.width, img.height}, [2]int{32, 16})
		want := [4]u8{u8(color >> 24), u8(color >> 16), u8(color >> 8), u8(color)}
		testing.expect_value(t, [4]u8{img.pixels[0], img.pixels[1], img.pixels[2], img.pixels[3]}, want)
	}
}

// A surface that has rendered nothing at its current size has no frame to
// read: right after it is created, and right after a resize replaced its
// buffers. A capture then reports an error, not pixels that nobody rendered.
@(test)
a_capture_before_a_frame_at_the_current_size_reads_no_pixels :: proc(t: ^testing.T) {
	size := [2]i32{32, 16}
	hwnd := open_test_window(size, shown = false)
	if !testing.expect(t, hwnd != nil, "the test window opened") {return}
	defer win32.DestroyWindow(hwnd)
	d, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	s, surface_err := gpu.surface_create(d, gpu.Hwnd_Target{rawptr(hwnd)}, size)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)

	created, created_err := gpu.capture(d, s)
	delete(created.pixels)
	testing.expect_value(t, created_err, gpu.Error.No_Frame)

	draw.list_reset(&list, size, draw.hex(0xFF0000FF))
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
	rendered, rendered_err := gpu.capture(d, s)
	defer delete(rendered.pixels)
	testing.expect_value(t, rendered_err, gpu.Error.None)

	resized_size := [2]i32{48, 24}
	testing.expect_value(t, gpu.surface_resize(d, s, resized_size), gpu.Status.Ok)
	resized, resized_err := gpu.capture(d, s)
	delete(resized.pixels)
	testing.expect_value(t, resized_err, gpu.Error.No_Frame)

	draw.list_reset(&list, resized_size, draw.hex(0x00FF00FF))
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
	again, again_err := gpu.capture(d, s)
	defer delete(again.pixels)
	if !testing.expect_value(t, again_err, gpu.Error.None) {return}
	testing.expect_value(t, [2]int{again.width, again.height}, [2]int{48, 24})
	testing.expect_value(t, [4]u8{again.pixels[0], again.pixels[1], again.pixels[2], again.pixels[3]}, [4]u8{0, 255, 0, 255})
}

// Grows a shown window in steps, then shrinks it. After each step the surface
// is resized as a host does on WM_SIZE, and before the next frame is rendered
// the window's own pixels must show the last frame stretched: its edges at the
// new edges, and no strip that the compositor filled in. Then the next frame
// must show at its own size. Each state is read once the compositor shows it,
// which under load can take many refreshes.
@(test)
a_resized_window_shows_its_last_frame_stretched_until_the_next :: proc(t: ^testing.T) {
	size := [2]i32{160, 100}
	hwnd := open_test_window(size, shown = true)
	if !testing.expect(t, hwnd != nil, "the test window opened") {return}
	defer win32.DestroyWindow(hwnd)
	d, device_err := gpu.device_create({})
	if !testing.expect_value(t, device_err, gpu.Error.None) {return}
	defer gpu.device_destroy(d)
	s, surface_err := gpu.surface_create(d, gpu.Hwnd_Target{rawptr(hwnd)}, size)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	edged_frame(&list, size)
	testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
	first := read_when_shown(hwnd, size, {{{size.x - 2, size.y / 2}, EDGE}, {{size.x / 3, size.y / 3}, FILL}})
	if !testing.expect(t, first != nil, "PrintWindow read the window") {return}
	delete(first)

	steps := [?][2]i32{{200, 120}, {240, 150}, {280, 170}, {320, 200}, {250, 130}}
	for step in steps {
		win32.SetWindowPos(hwnd, nil, 0, 0, step.x, step.y, win32.SWP_NOMOVE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE)
		testing.expect_value(t, gpu.surface_resize(d, s, step), gpu.Status.Ok)
		stretched := read_when_shown(hwnd, step, {{{step.x - 2, step.y / 2}, EDGE}, {{step.x / 2, step.y - 2}, EDGE}, {{step.x / 3, step.y / 3}, FILL}})
		defer delete(stretched)
		if !testing.expect(t, stretched != nil, "PrintWindow read the window") {return}
		right := rgb_at(stretched, step, step.x - 2, step.y / 2)
		bottom := rgb_at(stretched, step, step.x / 2, step.y - 2)
		middle := rgb_at(stretched, step, step.x / 3, step.y / 3)
		testing.expectf(t, near(right, EDGE), "at %v the new right edge shows %06X, not the last frame's edge %06X", step, right, EDGE >> 8)
		testing.expectf(t, near(bottom, EDGE), "at %v the new bottom edge shows %06X, not the last frame's edge %06X", step, bottom, EDGE >> 8)
		testing.expectf(t, near(middle, FILL), "at %v the middle shows %06X, not the last frame's fill %06X", step, middle, FILL >> 8)

		edged_frame(&list, step)
		testing.expect_value(t, gpu.render(d, s, &list), gpu.Status.Ok)
		shown := read_when_shown(hwnd, step, {{{step.x - EDGE_WIDTH - 2, step.y / 2}, FILL}, {{step.x - 2, step.y / 2}, EDGE}})
		defer delete(shown)
		if !testing.expect(t, shown != nil, "PrintWindow read the window") {return}
		inside := rgb_at(shown, step, step.x - EDGE_WIDTH - 2, step.y / 2)
		edge := rgb_at(shown, step, step.x - 2, step.y / 2)
		testing.expectf(t, near(inside, FILL) && near(edge, EDGE), "at %v the new frame shows at its own size: %06X left of its edge, %06X on it", step, inside, edge)
	}
}


// The picture each device of the move test presents, so that a read tells
// which device's frame the window shows.
@(rodata)
MOVE_PICTURES := [2][2]u32{{FILL, EDGE}, {0x2E8B57FF, 0x8E44ADFF}}

// What a thread that reads the compositor's view of a window counts.
Watch :: struct {
	hwnd:    win32.HWND,
	size:    [2]i32,
	want:    [2][]u32, // a whole frame of each picture: 0xRRGGBB per pixel
	running: bool, // atomic
	request: int, // atomic: incremented when the test needs a fresh read
	seen:    [2]int, // atomic: latest request that showed each picture whole
	samples: int,
	wrong:   int, // reads that are neither picture whole, within 2 in a channel
	first:   [2]u32, // the first wrong read's first wrong pixel: what it showed, what the picture of its first pixel has there
}

watch_window :: proc(w: ^Watch) {
	for intrinsics.atomic_load(&w.running) {
		request := intrinsics.atomic_load(&w.request)
		pixels := print_window(w.hwnd, w.size, context.allocator)
		if pixels == nil {continue}
		defer delete(pixels)
		w.samples += 1
		picture := 1 if near(pixels[0] & 0xFFFFFF, w.want[1][0] << 8, 2) else 0
		whole := true
		for p, i in pixels {
			if !near(p & 0xFFFFFF, w.want[picture][i] << 8, 2) {
				if w.wrong == 0 {w.first = {p & 0xFFFFFF, w.want[picture][i]}}
				w.wrong += 1
				whole = false
				break
			}
		}
		if whole {intrinsics.atomic_store(&w.seen[picture], request)}
	}
}

// Only a read started after this request can confirm what this phase shows.
watch_until :: proc(w: ^Watch, picture: int) -> bool {
	request := intrinsics.atomic_add(&w.request, 1) + 1
	start := time.tick_now()
	for intrinsics.atomic_load(&w.seen[picture]) != request {
		if time.tick_since(start) > SHOW_TIMEOUT {return false}
		pump_for(time.Millisecond)
	}
	return true
}

// PrintWindow from another thread waits for this one to answer the window's
// messages, so the test thread pumps while it waits.
pump_for :: proc(duration: time.Duration) {
	start := time.tick_now()
	for time.tick_since(start) < duration {
		msg: win32.MSG
		for win32.PeekMessageW(&msg, nil, 0, 0, win32.PM_REMOVE) {win32.DispatchMessageW(&msg)}
		time.sleep(time.Millisecond)
	}
}

// A shown, cloaked window moves ten times between a software device and a
// hardware one (a second software one where there is no hardware), and each
// device presents a picture of its own. Another thread reads what the
// compositor shows of the window as often as it can. Every read must be one
// picture whole: never nothing, never a stale size, never a mix of the old
// device's last frame and the new one's first. After each move the new
// device's picture must appear.
@(test)
a_window_moved_to_another_device_always_shows_a_whole_frame :: proc(t: ^testing.T) {
	size := [2]i32{160, 100}
	hwnd := open_test_window(size, shown = true)
	if !testing.expect(t, hwnd != nil, "the test window opened") {return}
	defer win32.DestroyWindow(hwnd)
	devices: [2]^gpu.Device
	for adapter, i in ([2]gpu.Adapter{.Software, .Hardware}) {
		err: gpu.Error
		devices[i], err = gpu.device_create({adapter = adapter})
		if !testing.expect_value(t, err, gpu.Error.None) {return}
	}
	defer for d in devices {gpu.device_destroy(d)}
	testing.expect_value(t, devices[0].adapter, gpu.Adapter.Software)

	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	watch := Watch {
		hwnd    = hwnd,
		size    = size,
		running = true,
	}
	for &want, picture in watch.want {
		want = make([]u32, int(size.x * size.y))
		fill, edge := MOVE_PICTURES[picture][0], MOVE_PICTURES[picture][1]
		for y in 0 ..< size.y {
			for x in 0 ..< size.x {
				want[y * size.x + x] = (edge if x >= size.x - EDGE_WIDTH || y >= size.y - EDGE_WIDTH else fill) >> 8
			}
		}
	}
	defer for want in watch.want {delete(want)}

	on := 0
	s, surface_err := gpu.surface_create(devices[on], gpu.Hwnd_Target{rawptr(hwnd)}, size)
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	edged_frame(&list, size, MOVE_PICTURES[on][0], MOVE_PICTURES[on][1])
	testing.expect_value(t, gpu.render(devices[on], s, &list), gpu.Status.Ok)
	first := read_when_shown(hwnd, size, {{{size.x - 2, size.y / 2}, EDGE}, {{size.x / 3, size.y / 3}, FILL}})
	if !testing.expect(t, first != nil, "PrintWindow read the window") {return}
	delete(first)

	watcher := thread.create_and_start_with_poly_data(&watch, watch_window)
	MOVES :: 10
	for move in 1 ..= MOVES {
		pump_for(40 * time.Millisecond)
		if !testing.expectf(t, watch_until(&watch, on), "move %d: the old device's picture was missing before the move", move) {break}
		to := 1 - on
		moved, move_err := gpu.surface_move(devices[on], s, devices[to])
		if !testing.expect_value(t, move_err, gpu.Error.None) {break}
		testing.expect_value(t, gpu.surface_presentation(devices[to], moved), gpu.Presentation.Composition)
		pump_for(20 * time.Millisecond)
		if !testing.expectf(t, watch_until(&watch, on), "move %d: the old device's picture was missing before the new device presented", move) {break}
		edged_frame(&list, size, MOVE_PICTURES[to][0], MOVE_PICTURES[to][1])
		testing.expect_value(t, gpu.render(devices[to], moved, &list), gpu.Status.Ok)
		gpu.surface_destroy(devices[on], s)
		s, on = moved, to
		if !testing.expectf(t, watch_until(&watch, on), "move %d: the window never showed the new device's picture %06X", move, MOVE_PICTURES[on][0] >> 8) {break}
	}
	pump_for(60 * time.Millisecond)
	intrinsics.atomic_store(&watch.running, false)
	for !thread.is_done(watcher) {pump_for(time.Millisecond)}
	thread.join(watcher)
	thread.destroy(watcher)
	testing.expectf(t, watch.samples >= MOVES * 3, "the compositor was read %d times across %d moves", watch.samples, MOVES)
	testing.expectf(t, watch.wrong == 0, "%d of %d reads showed neither picture whole; the first showed %06X where its picture has %06X", watch.wrong, watch.samples, watch.first[0], watch.first[1])
}

// A window that has moved to another device is resized before the new surface
// presents. Until that present, the window shows the old device's last frame,
// so it must show that frame stretched to the new size, as on one device:
// larger, then smaller. Then the new surface's frame shows at its own size.
@(test)
a_window_resized_between_a_move_and_its_first_present_shows_its_last_frame_stretched :: proc(t: ^testing.T) {
	devices: [2]^gpu.Device
	for adapter, i in ([2]gpu.Adapter{.Software, .Hardware}) {
		err: gpu.Error
		devices[i], err = gpu.device_create({adapter = adapter})
		if !testing.expect_value(t, err, gpu.Error.None) {return}
	}
	defer for d in devices {gpu.device_destroy(d)}
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)

	size := [2]i32{200, 120}
	for step in ([?][2]i32{{320, 200}, {150, 90}}) {
		hwnd := open_test_window(size, shown = true)
		if !testing.expect(t, hwnd != nil, "the test window opened") {return}
		defer win32.DestroyWindow(hwnd)
		s, surface_err := gpu.surface_create(devices[0], gpu.Hwnd_Target{rawptr(hwnd)}, size)
		if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
		edged_frame(&list, size)
		testing.expect_value(t, gpu.render(devices[0], s, &list), gpu.Status.Ok)
		first := read_when_shown(hwnd, size, {{{size.x - 2, size.y / 2}, EDGE}, {{size.x / 3, size.y / 3}, FILL}})
		if !testing.expect(t, first != nil, "PrintWindow read the window") {return}
		delete(first)

		moved, move_err := gpu.surface_move(devices[0], s, devices[1])
		if !testing.expect_value(t, move_err, gpu.Error.None) {return}
		win32.SetWindowPos(hwnd, nil, 0, 0, step.x, step.y, win32.SWP_NOMOVE | win32.SWP_NOZORDER | win32.SWP_NOACTIVATE)
		testing.expect_value(t, gpu.surface_resize(devices[1], moved, step), gpu.Status.Ok)
		stretched := read_when_shown(hwnd, step, {{{step.x - 2, step.y / 2}, EDGE}, {{step.x / 2, step.y - 2}, EDGE}, {{step.x / 3, step.y / 3}, FILL}})
		defer delete(stretched)
		if !testing.expect(t, stretched != nil, "PrintWindow read the window") {return}
		right := rgb_at(stretched, step, step.x - 2, step.y / 2)
		bottom := rgb_at(stretched, step, step.x / 2, step.y - 2)
		middle := rgb_at(stretched, step, step.x / 3, step.y / 3)
		testing.expectf(t, near(right, EDGE), "at %v after the move the new right edge shows %06X, not the last frame's edge %06X", step, right, EDGE >> 8)
		testing.expectf(t, near(bottom, EDGE), "at %v after the move the new bottom edge shows %06X, not the last frame's edge %06X", step, bottom, EDGE >> 8)
		testing.expectf(t, near(middle, FILL), "at %v after the move the middle shows %06X, not the last frame's fill %06X", step, middle, FILL >> 8)

		edged_frame(&list, step)
		testing.expect_value(t, gpu.render(devices[1], moved, &list), gpu.Status.Ok)
		gpu.surface_destroy(devices[0], s)
		shown := read_when_shown(hwnd, step, {{{step.x - EDGE_WIDTH - 2, step.y / 2}, FILL}, {{step.x - 2, step.y / 2}, EDGE}})
		defer delete(shown)
		if !testing.expect(t, shown != nil, "PrintWindow read the window") {return}
		inside := rgb_at(shown, step, step.x - EDGE_WIDTH - 2, step.y / 2)
		edge := rgb_at(shown, step, step.x - 2, step.y / 2)
		testing.expectf(t, near(inside, FILL) && near(edge, EDGE), "at %v the new device's frame shows at its own size: %06X left of its edge, %06X on it", step, inside, edge)
		gpu.surface_destroy(devices[1], moved)
	}
}
