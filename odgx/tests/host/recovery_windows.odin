// Recovery from a lost GPU device on a real host. Direct3D 11 cannot remove a
// device on demand, so a frame of the test window forces the loss with
// gpu.simulate_device_loss, which exists only in a build with the define:
//   odin test tests/host -collection:trellis=. -define:TRELLIS_SIMULATE_DEVICE_LOSS=true -out:build/test-host-loss.exe
// In any other build each test here logs that and returns.
package host_test

import "core:log"
import "core:sync"
import "core:testing"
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
	losses:       int, // gpu calls that find the device lost, from frame LOSS_FRAME on
	open_child:   bool, // frame LOSS_FRAME also opens a second window
	frames:       int, // the first window's frames, settling passes not counted
	child_frames: int,
}

// A label, so the window's frames need the glyph atlas. Asks for frames until
// LOSS_FRAME, whose own gpu calls then find the device lost.
build_loss :: proc(cx: ^ui.Context, app: ^Loss_App) {
	ui.label(cx, "Recovered")
	if ui.settling(cx) {return}
	app.frames += 1
	if app.frames < LOSS_FRAME {ui.request_frame(cx)}
	if app.frames != LOSS_FRAME {return}
	force_device_loss(app.losses)
	if app.open_child {ui.open_window(cx, {title = LOSS_CHILD_TITLE, size = {200, 100}}, app, build_loss_child)}
}

build_loss_child :: proc(cx: ^ui.Context, app: ^Loss_App) {
	if !ui.settling(cx) {app.child_frames += 1}
	ui.label(cx, "child")
}

// Opens the first window and runs the host until the script quits, or until
// the host gives up.
run_loss :: proc(t: ^testing.T, app: ^Loss_App, store: ^draw.Retained_Store = nil) -> (h: ^host.Host, run_err: host.Error, ok: bool) {
	h = new(host.Host)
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
	if !script_env(t, "loss-open", "wait 600\nquit\n") {return}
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
