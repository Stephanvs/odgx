// Run from odgx/:  odin run examples/open_folder -collection:odgx=.
//
// Asks the OS for a folder and shows the answer. The dialog is a request and
// a later answer: the click asks with ui.dialog_open, the window goes on
// drawing while the dialog is open, and ui.dialog_answer reads the answer in
// the frame it arrives. A second click while the dialog is open is answered
// Busy at once.
//
// A scripted run answers the dialog instead of a person:
//   key ctrl-o
//   dialog C:\some\folder
package open_folder

import "core:fmt"
import "core:strings"
import "odgx:host"
import "odgx:ui"
import example_style "odgx:examples"

FOLDER_DIALOG :: ui.Id(1)

Open_Folder :: struct {
	answer: string, // what the last answer said; owned
}

Command :: enum u8 {
	Open_Folder,
}

main :: proc() {
	theme := example_style.one_dark()
	keymap: ui.Keymap
	ui.keymap_init(&keymap, ui.DEFAULT_OS)
	defer ui.keymap_destroy(&keymap)
	ui.keymap_add_defaults(&keymap)
	ensure(ui.keymap_bind(&keymap, "mod-o", Command.Open_Folder) == .None)

	h: host.Host
	if err := host.init(&h, {theme = &theme, keymap = &keymap, app_name = "open_folder"}); err != nil {
		fmt.eprintln("open_folder: cannot start:", err)
		return
	}
	defer host.destroy(&h)

	state: Open_Folder
	defer delete(state.answer)
	if _, err := host.open_window(&h, {title = "Open Folder", size = {520, 200}}, &state, build); err != nil {
		fmt.eprintln("open_folder: cannot open a window:", err)
		return
	}
	if err := host.run(&h); err != nil {
		fmt.eprintln("open_folder: stopped:", err)
	}
}

build :: proc(cx: ^ui.Context, state: ^Open_Folder) {
	th := &example_style.palette
	if answer, ok := ui.dialog_answer(cx, FOLDER_DIALOG); ok {
		delete(state.answer)
		switch answer.outcome {
		case .Chosen:
			state.answer = strings.clone(answer.paths[0])
		case .Cancelled:
			state.answer = strings.clone("Cancelled")
		case .Busy:
			state.answer = strings.clone("A folder dialog is already open")
		case .Failed:
			state.answer = strings.clone("The folder dialog could not open")
		}
	}

	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), align = .Center, justify = .Center, gap = 12, bg = th.colors.background}) {
		button: ui.Signal
		focus := th.colors.border_focused
		caption := fmt.tprintf("Open Folder… (%s)", ui.binding_label(cx, Command.Open_Folder))
		if ui.button(cx, caption, &button, style = {
			h = ui.px(22), pad = ui.pad_xy(8, 0), align = .Center, radius = 4, cursor = .Pointer,
			bg = th.colors.element_background, border_w = 1, border = {focus.r, focus.g, focus.b, 0},
			hover = {bg = th.colors.element_hover}, active = {bg = th.colors.element_active}, focused = {border = focus},
		}) {ui.label(cx, caption)}
		if button.clicked || ui.action(cx, Command.Open_Folder) {
			ui.dialog_open(cx, {id = FOLDER_DIALOG, pick = .Folder, title = "Open Folder"})
		}
		ui.label(cx, state.answer if state.answer != "" else "No folder chosen yet", {text_color = th.colors.text_muted})
	}
}
