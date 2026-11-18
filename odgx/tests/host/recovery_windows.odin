// Recovery from a lost GPU device on a real host. Direct3D 11 cannot remove a
// device on demand, so a frame of the test window forces the loss with
// gpu.simulate_device_loss, which exists only in a build with the define:
//   odin test tests/host -collection:trellis=. -define:TRELLIS_SIMULATE_DEVICE_LOSS=true -out:build/test-host-loss.exe
// In any other build each test here logs that and returns.
package host_test

import "core:fmt"
import "core:image/png"
import "core:log"
import "core:os"
import "core:sync"
import win32 "core:sys/windows"
import "core:testing"
import "core:time"
import "trellis:draw"
import "trellis:gpu"
import "trellis:host"
import "trellis:ui"

LOSS_TITLE :: "trellis host loss"
LOSS_CHILD_TITLE :: "trellis host loss child"

// The first window's frame whose GPU calls find the device lost. Its first
// frame and the one for the OS's window events come before it.
LOSS_FRAME :: 3

force_device_loss :: proc(times: int) {
	when gpu.SIMULATE_DEVICE_LOSS {gpu.simulate_device_loss(times)}
}

loss_simulated :: proc() -> bool {
	if !gpu.SIMULATE_DEVICE_LOSS {log.info("skipped: needs -define:TRELLIS_SIMULATE_DEVICE_LOSS=true")}
	return gpu.SIMULATE_DEVICE_LOSS
}

Loss_App :: struct {
	h:            ^host.Host,
	adapters:     [LOSS_FRAME + 1]gpu.Adapter, // the device each of the first window's frames drew with
	losses:       int, // gpu calls that find the device lost, from frame LOSS_FRAME on
	open_child:   bool, // frame LOSS_FRAME also opens a second window
	frames:       int, // the first window's frames, settling passes not counted
	child_frames: int,
}

// A label, so the window's frames need the glyph atlas. Asks for frames until
// LOSS_FRAME, whose own gpu calls then find the device lost. The frame after it,
// the redraw, asks the OS to close the window, so `run` returns once the
// recovery is done, however long it took.
build_loss :: proc(cx: ^ui.Context, app: ^Loss_App) {
	ui.label(cx, "Recovered")
	if ui.settling(cx) {return}
	app.frames += 1
	if app.frames <= len(app.adapters) {app.adapters[app.frames - 1] = app.h.device.adapter}
	if app.frames < LOSS_FRAME {ui.request_frame(cx)}
	if app.frames == LOSS_FRAME + 1 {post_close(win32.L(LOSS_TITLE))}
	if app.frames != LOSS_FRAME {return}
	force_device_loss(app.losses)
	if app.open_child {ui.open_window(cx, {title = LOSS_CHILD_TITLE, size = {200, 100}}, app, build_loss_child)}
}

// Closes itself in its second frame, the one for its window events.
build_loss_child :: proc(cx: ^ui.Context, app: ^Loss_App) {
	if !ui.settling(cx) {
		app.child_frames += 1
		if app.child_frames == 2 {post_close(win32.L(LOSS_CHILD_TITLE))}
	}
	ui.label(cx, "child")
}

// Opens the first window and runs the host until its windows close, or until
// the host gives up. Each test's script quits only as a safety net.
run_loss :: proc(t: ^testing.T, app: ^Loss_App, store: ^draw.Retained_Store = nil) -> (h: ^host.Host, run_err: host.Error, ok: bool) {
	h = new(host.Host)
	app.h = h
	init_err := host.init(h, {app_name = "host test", store = store})
	if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {
		free(h)
		return nil, nil, false
	}
	_, open_err := host.open_window(h, {title = LOSS_TITLE, size = {240, 120}}, app, build_loss)
	if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {
		end_loss(h)
		return nil, nil, false
	}
	return h, host.run(h), true
}

end_loss :: proc(h: ^host.Host) {
	host.destroy(h)
	free(h)
}

// H3. The frame that finds the device lost has consumed its input, so its
// one-shot window actions must still be applied once the device is back.
@(test)
a_window_that_a_lost_frame_asked_for_still_opens :: proc(t: ^testing.T) {
	if !loss_simulated() {return}
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "loss-open", "wait 10000\nquit\n") {return}
	defer script_env_clear()

	app := Loss_App {
		losses     = 1,
		open_child = true,
	}
	h, run_err, ok := run_loss(t, &app)
	if !ok {return}
	defer end_loss(h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expectf(t, app.child_frames == 2, "the window that frame %d asked for ran %d frames, not its first and the one for its window events", LOSS_FRAME, app.child_frames)
}

// One loss. The frame after the lost one is the redraw, and it shows what the
// window showed before: its text, from a glyph atlas uploaded again to the new
// device. The lost frame presents nothing. Then a retained layer of the host's
// store draws on the new device, from the store's CPU copy.
@(test)
a_lost_frame_is_redrawn_by_the_next_frame_as_it_was_before :: proc(t: ^testing.T) {
	if !loss_simulated() {return}
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "loss-redraw", "wait 10000\nquit\n") {return}
	defer script_env_clear()
	captures := "build/host-test/loss-redraw"
	frame_png :: proc(dir: string, frame: int) -> string {return fmt.tprintf("%s/1-%05d.png", dir, frame)}
	for frame in 1 ..= LOSS_FRAME + 1 {_ = os.remove(frame_png(captures, frame))}
	_ = os.set_env("TRELLIS_CAPTURE", captures)
	defer os.unset_env("TRELLIS_CAPTURE")

	store: draw.Retained_Store
	draw.retained_store_init(&store)
	defer draw.retained_store_destroy(&store)
	layer, layer_err := draw.retained_create(&store, 1)
	if !testing.expect_value(t, layer_err, draw.Error.None) {return}
	draw.retained_write(&store, layer, 0, {draw.rect_instance({{0, 0}, {8, 8}}, {255, 0, 0, 255})})

	app := Loss_App {
		losses = 1,
	}
	h, run_err, ok := run_loss(t, &app, &store)
	if !ok {return}
	defer end_loss(h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, app.frames, LOSS_FRAME + 1)
	testing.expectf(t, !os.exists(frame_png(captures, LOSS_FRAME)), "the lost frame %d presented nothing", LOSS_FRAME)

	before, before_err := png.load_from_file(frame_png(captures, 1))
	if !testing.expectf(t, before_err == nil, "the first frame's capture: %v", before_err) {return}
	defer png.destroy(before)
	after, after_err := png.load_from_file(frame_png(captures, LOSS_FRAME + 1))
	if !testing.expectf(t, after_err == nil, "the redraw's capture: %v", after_err) {return}
	defer png.destroy(after)
	testing.expect_value(t, [2]int{after.width, after.height}, [2]int{before.width, before.height})
	// The first frame may come from the software device and the redraw from
	// the hardware one, whose pixels may differ by a little.
	largest := 0
	for p, i in before.pixels {largest = max(largest, abs(int(p) - int(after.pixels[i])))}
	testing.expectf(t, len(before.pixels) == len(after.pixels) && largest <= 2, "the redraw after the loss looks as the first frame did: the largest difference in a channel is %d", largest)

	s, surface_err := gpu.surface_create(h.device, gpu.Offscreen_Target{{8, 8}}, {8, 8})
	if !testing.expect_value(t, surface_err, gpu.Error.None) {return}
	defer gpu.surface_destroy(h.device, s)
	list: draw.List
	draw.list_init(&list, 4)
	defer draw.list_destroy(&list)
	draw.list_reset(&list, {8, 8}, {0, 0, 255, 255})
	testing.expect(t, draw.push_retained(&list, &store, layer, 0, 0), "the layer is drawn whole")
	testing.expect_value(t, gpu.render(h.device, s, &list), gpu.Status.Ok)
	img, capture_err := gpu.capture(h.device, s)
	if !testing.expect_value(t, capture_err, gpu.Error.None) {return}
	defer delete(img.pixels)
	testing.expect_value(t, [4]u8{img.pixels[0], img.pixels[1], img.pixels[2], img.pixels[3]}, [4]u8{255, 0, 0, 255})
}

// The loss comes back at each of the three recovery attempts. `run` stops with
// Device_Lost after the attempts' waits (50, 250, and 1000 ms), long before the
// script's quit, and the window runs no frame after the lost one.
@(test)
a_loss_that_outlasts_every_recovery_attempt_stops_run_with_device_lost :: proc(t: ^testing.T) {
	if !loss_simulated() {return}
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "loss-stop", "wait 5000\nquit\n") {return}
	defer script_env_clear()

	app := Loss_App {
		losses = 1 + host.RECOVER_ATTEMPTS,
	}
	start := time.tick_now()
	h, run_err, ok := run_loss(t, &app)
	if !ok {return}
	defer end_loss(h)
	elapsed := time.tick_since(start)
	lost, is_gpu := run_err.(gpu.Error)
	testing.expectf(t, is_gpu && lost == .Device_Lost, "host.run returned %v, not gpu.Error.Device_Lost", run_err)
	testing.expect_value(t, app.frames, LOSS_FRAME)
	testing.expectf(t, elapsed < 3 * time.Second, "run stopped after %v, not at the script's quit", elapsed)
}

// Three losses in a row: the frame, then the first two attempts. The third
// attempt recovers, and the window is redrawn.
@(test)
three_losses_in_a_row_recover_at_the_last_attempt :: proc(t: ^testing.T) {
	if !loss_simulated() {return}
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !script_env(t, "loss-three", "wait 10000\nquit\n") {return}
	defer script_env_clear()

	app := Loss_App {
		losses = host.RECOVER_ATTEMPTS,
	}
	h, run_err, ok := run_loss(t, &app)
	if !ok {return}
	defer end_loss(h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, app.frames, LOSS_FRAME + 1)
}


// A loss of the software device, before the hardware device is there: the
// recovery takes the hardware device being created as the new device, so the
// redraw draws on it and nothing is left to move.
@(test)
a_software_device_lost_before_the_move_recovers_on_the_hardware_device :: proc(t: ^testing.T) {
	if !loss_simulated() {return}
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !hardware_present() {
		log.info("skipped: no hardware device on this machine")
		return
	}
	if !script_env(t, "loss-software", "wait 10000\nquit\n") {return}
	defer script_env_clear()

	app := Loss_App {
		losses = 1,
	}
	h, run_err, ok := run_loss(t, &app)
	if !ok {return}
	defer end_loss(h)
	testing.expectf(t, run_err == nil, "host.run: %v", run_err)
	testing.expect_value(t, app.frames, LOSS_FRAME + 1)
	testing.expect_value(t, app.adapters, [LOSS_FRAME + 1]gpu.Adapter{.Software, .Software, .Software, .Hardware})
	testing.expect(t, h.retired == nil && h.upgrade == nil, "nothing is left to move")
}

// Where in the move a loss comes.
Move_Loss :: enum {
	After_Move, // in a frame after every window drew on the hardware device
	During_Move, // in the move's own frame: the window still shows its software frame
}

Move_Loss_App :: struct {
	h:        ^host.Host,
	at:       Move_Loss,
	lost_at:  int, // the frame whose gpu calls found the device lost; 0 = none yet
	frames:   int,
	adapters: [64]gpu.Adapter,
	retired:  [64]bool, // whether the software device was still there
}

// Asks for frames until the frame `at` names, which forces one loss. The frame
// after it is the redraw, which closes the window.
build_move_loss :: proc(cx: ^ui.Context, app: ^Move_Loss_App) {
	ui.label(cx, "Recovered")
	if ui.settling(cx) {return}
	app.frames += 1
	if app.frames <= len(app.adapters) {
		app.adapters[app.frames - 1] = app.h.device.adapter
		app.retired[app.frames - 1] = app.h.retired != nil
	}
	if app.lost_at != 0 {
		if app.frames == app.lost_at + 1 {post_close(win32.L(LOSS_TITLE))}
		return
	}
	due := false
	switch app.at {
	case .After_Move:
		due = app.h.device.adapter == .Hardware && app.h.retired == nil
	case .During_Move:
		due = app.h.retired != nil
	}
	if due {
		app.lost_at = app.frames
		force_device_loss(1)
	}
	ui.request_frame(cx)
}

// A loss of the hardware device after the move, and a loss in the move's own
// frame, while the window still shows its last frame of the software device:
// both recover, and the redraw draws on a new hardware device with no software
// device left.
@(test)
a_loss_during_or_after_the_move_recovers_on_a_new_hardware_device :: proc(t: ^testing.T) {
	if !loss_simulated() {return}
	sync.mutex_lock(&window_tests)
	defer sync.mutex_unlock(&window_tests)
	if !hardware_present() {
		log.info("skipped: no hardware device on this machine")
		return
	}
	if !script_env(t, "loss-move", "wait 10000\nquit\n") {return}
	defer script_env_clear()

	for at in Move_Loss {
		h := new(host.Host)
		defer free(h)
		app := Move_Loss_App {
			h  = h,
			at = at,
		}
		init_err := host.init(h, {app_name = "host test"})
		if !testing.expectf(t, init_err == nil, "host.init: %v", init_err) {return}
		defer host.destroy(h)
		_, open_err := host.open_window(h, {title = LOSS_TITLE, size = {240, 120}}, &app, build_move_loss)
		if !testing.expectf(t, open_err == nil, "host.open_window: %v", open_err) {return}
		run_err := host.run(h)
		testing.expectf(t, run_err == nil, "%v: host.run: %v", at, run_err)
		if !testing.expectf(t, app.lost_at > 0 && app.lost_at < len(app.adapters), "%v: a frame forced the loss (%d frames)", at, app.frames) {continue}
		testing.expectf(t, app.frames == app.lost_at + 1, "%v: %d frames, not the lost frame %d and its redraw", at, app.frames, app.lost_at)
		testing.expectf(t, app.adapters[0] == .Software, "%v: the first frame drew on %v", at, app.adapters[0])
		testing.expectf(t, app.retired[app.lost_at - 1] == (at == .During_Move), "%v: the software device was there at the lost frame: %v", at, app.retired[app.lost_at - 1])
		testing.expectf(t, app.adapters[app.lost_at] == .Hardware && !app.retired[app.lost_at], "%v: the redraw drew on %v, with the software device there: %v", at, app.adapters[app.lost_at], app.retired[app.lost_at])
		testing.expect(t, h.retired == nil, "the software device is gone")
	}
}