// Run from odgx/:  odin run examples/hello -collection:odgx=.
//
// The smallest Odgx program: one window, a centered label, and a button
// that counts clicks.
//
// The shape every Odgx program has:
//   1. main sets up a host, opens windows, and hands each one a build procedure.
//   2. The host owns the loop. It calls `build` only when this window needs a
//      frame: input arrived, a background thread rang the window's waker, an
//      animation is running, or the window was resized. Idle windows cost nothing.
//   3. `build` rebuilds the whole window from the application's own state, every
//      frame. Widgets return what happened to them this frame (a Signal); the
//      application reacts by changing its own state. No callbacks, no retained
//      widget objects.
package hello

import "core:fmt"
import "odgx:host"
import "odgx:ui"
import "odgx:widgets"

Hello :: struct {
	clicks: int,
}

main :: proc() {
	h: host.Host
	if err := host.init(&h, {app_name = "hello"}); err != nil {
		fmt.eprintln("hello: cannot start:", err)
		return
	}
	defer host.destroy(&h)

	state: Hello
	if _, err := host.open_window(&h, {title = "Hello", size = {420, 260}}, &state, build); err != nil {
		fmt.eprintln("hello: cannot open a window:", err)
		return
	}
	// Returns when the last window has closed, or with an error the host could
	// not recover from (a GPU device that stays lost).
	if err := host.run(&h); err != nil {
		fmt.eprintln("hello: stopped:", err)
	}
}

// `cx` is this window's UI context. Every ui procedure takes it explicitly;
// there is no hidden global or thread-local state.
build :: proc(cx: ^ui.Context, state: ^Hello) {
	th := ui.theme(cx)

	// A container is an `if`: the scope ends itself when the block ends, so an
	// unbalanced begin/end cannot be written. Style is one struct literal; any
	// field left out keeps its zero value, and zero always means "default".
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), align = .Center, justify = .Center, gap = 12, bg = th.colors.background}) {
		ui.label(cx, "Hello from Odgx", {text_size = th.metrics.text_lg})

		// The button's identity comes from this call site, so the changing label
		// text does not change which widget it is.
		if widgets.button(cx, fmt.tprintf("Clicked %d times", state.clicks), kind = .Filled).clicked {
			state.clicks += 1
		}
	}
}
