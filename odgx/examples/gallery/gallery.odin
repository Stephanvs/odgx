// Package gallery builds a print specimen editor with application-styled ODGX controls.
// Run from odgx with odin run examples/gallery -collection:odgx=.
package gallery

import "core:fmt"
import "odgx:host"
import "odgx:text"
import "odgx:ui"

// The inks, stock, and work surface used by the gallery.
PAPER   :: ui.Color{249, 247, 237, 255}
SURFACE :: ui.Color{235, 231, 215, 255}
INK     :: ui.Color{27, 55, 44, 255}
MUTED   :: ui.Color{85, 102, 89, 255}
RULE    :: ui.Color{188, 194, 175, 255}
FERN    :: ui.Color{44, 103, 73, 255}
LIME    :: ui.Color{217, 235, 143, 255}
RUST    :: ui.Color{168, 69, 45, 255}

// State holds the editable draft and the title last applied to the proof.
State :: struct {
	draft:     ui.Text_Field,
	title:     [ui.TEXT_FIELD_CAPACITY]u8,
	title_len: int,
	typeface: int,
	title_size: f32,
	show_alphabet: bool,
	page: Page,
	ink: int,
	reverse: bool,
	reverse_slide: ui.Tween, // how far the Reverse print switch has slid: 0 = off, 1 = on
	glyphs: ui.List_State,
	stock: ui.Select_State,
	menu, reset_dialog: ui.Popup,
	summary_open: bool,
	details_open: bool,
	reviewed: [27]bool,
	press_mark: text.Picture, // printed at the head of the proof; 0 until load_press_mark
}

// The press mark: a ring around a leaf, white on transparent, 64 texels
// square. The proof prints it in its ink, as a tint.
PRESS_MARK_PNG :: #load("press_mark.png")

// Decodes the press mark and registers it with the text system the windows
// draw with. Without it the proof leaves the mark's place empty.
load_press_mark :: proc(state: ^State, ts: ^text.System) -> text.Picture_Error {
	pixels := text.picture_pixels_from_png(PRESS_MARK_PNG) or_return
	picture, err := text.picture_create(ts, &pixels)
	if err != .None {
		text.picture_pixels_destroy(&pixels)
		return err
	}
	state.press_mark = picture
	return .None
}

// init starts a specimen with its editable title already on the proof.
init :: proc(state: ^State) {
	state^ = {title_size = 42, show_alphabet = true}
	ui.text_field_set(&state.draft, "Fern & Field")
	apply_title(state)
}

@(private)
apply_title :: proc(state: ^State) {
	state.title_len = copy(state.title[:], transmute([]u8)ui.text_field_string(&state.draft))
}

// theme supplies the defaults for plain labels and the window background.
theme :: proc() -> ui.Theme {
	return {
		colors = {background = SURFACE, text = INK, border = RULE, icon = INK},
		metrics = {text_base = 16, icon_size = 16, caret_blink_timeout_ms = 10_000},
	}
}

main :: proc() {
	settings := theme()
	app: host.Host
	if err := host.init(&app, {app_name = "Type room", theme = &settings, icon_font = ICON_FONT}); err != nil {
		fmt.eprintln("Cannot start Type room:", err)
		return
	}
	defer host.destroy(&app)
	state: State
	init(&state)
	if err := load_press_mark(&state, &app.text_system); err != .None {fmt.eprintln("Cannot load the press mark:", err)}
	if _, err := host.open_window(&app, {
		title = "Type room | ODGX component gallery", size = {920, 620},
		min_size = {720, 600}, chrome = .Custom,
	}, &state, build); err != nil {
		fmt.eprintln("Cannot open Type room:", err)
		return
	}
	if err := host.run(&app); err != nil {fmt.eprintln("Type room stopped:", err)}
}

// build draws the controls and the print proof from the same state on every frame.
build :: proc(cx: ^ui.Context, state: ^State) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), bg = SURFACE}) {
		title_bar(cx)
		if ui.h_flex(cx, {w = ui.grow(), h = ui.px(42), align = .Center, bg = PAPER, pad = {0, 24, 0, 0}}) {
			page_tabs(cx, state)
			proof_actions(cx, state)
		}
		if ui.h_flex(cx, {w = ui.grow(), h = ui.grow(), gap = 20, pad = ui.pad_all(24)}) {
			if ui.v_flex(cx, {w = ui.px(206), h = ui.grow(), pad = {4, 8, 0, 0}, gap = 14}) {
				ui.label(cx, PAGE_NAMES[state.page], {text_size = 24, font = .Ui_Semibold})
				ui.divider(cx, {w = ui.grow(), h = ui.px(1), bg = RULE})
				switch state.page {
				case .Type:
					title_controls(cx, state)
					type_controls(cx, state)
				case .Ink:
					stock_select(cx, state)
					ink_controls(cx, state)
				case .Glyphs:
					glyph_list(cx, state)
					glyph_review(cx, state)
				case .Summary: proof_summary(cx, state)
				}
			}
			proof(cx, state)
		}
		reset_dialog(cx, state)
	}
}

@(private)
title_controls :: proc(cx: ^ui.Context, state: ^State) {
	ui.label(cx, "Specimen title", {font = .Ui_Semibold, text_size = 15})
	field := ui.text_field(cx, &state.draft, "Enter a title", "Specimen title", style = {
		w = ui.grow(), h = ui.px(38), pad = ui.pad_xy(10, 0), align = .Center,
		bg = PAPER, text_color = INK, border_w = 1, border = RULE,
		focused = {border = FERN}, cursor = .Text,
	}, paint = {
		placeholder = MUTED, selection = LIME, caret = INK, caret_width = 2,
		composition = FERN, underline_width = 1,
	}, id = "specimen-title")
	title := ui.text_field_string(&state.draft)
	changed := title != "" && title != string(state.title[:state.title_len])
	style := ui.Style{
		h = ui.px(34), pad = ui.pad_xy(12, 0), align = .Center, cursor = .Pointer,
		bg = INK, border_w = 2, border = INK, hover = {bg = FERN},
		active = {bg = MUTED}, focused = {border = RUST},
	}
	if !changed {style = {h = style.h, pad = style.pad, align = .Center, bg = RULE}}
	action: ui.Signal
	if ui.button(cx, "Apply title", &action, style, disabled = !changed, id = "apply-title") {
		ui.label(cx, "Apply title", {font = .Ui_Semibold, text_size = 15, text_color = PAPER if changed else INK})
	}
	if changed && (action.clicked || field.submitted) {apply_title(state)}
}

@(private)
proof :: proc(cx: ^ui.Context, state: ^State) {
	font := text.Font.Ui_Semibold if state.typeface == 0 else text.Font.Mono
	paper, ink := STOCK[state.stock.value].color, INKS[state.ink].color
	if state.reverse {paper, ink = ink, paper}
	if ui.v_flex(cx, {
		w = ui.grow(), h = ui.grow(), pad = ui.pad_all(28), gap = 14, clip = true,
		bg = paper, border_w = 1, border = RULE,
	}) {
		if ui.h_flex(cx, {w = ui.grow(), align = .Center}) {
			ui.picture(cx, state.press_mark, {w = ui.px(16), h = ui.px(16), margin = {0, 8, 0, 0}, text_color = ink}, name = "Press mark")
			ui.label(cx, "TYPE SPECIMEN", {font = .Mono, text_size = 13, text_color = ink})
			ui.spacer(cx)
			ui.label(cx, "IBM Plex Sans" if state.typeface == 0 else "Lilex", {text_size = 14, text_color = ink})
		}
		ui.divider(cx, {w = ui.grow(), h = ui.px(3), bg = ink})
		ui.spacer(cx)
		ui.label(cx, glyph_pair(state.glyphs.selected), {text_size = 108, font = font, text_color = ink})
		ui.label(cx, string(state.title[:state.title_len]), {
			w = ui.grow(), text_size = state.title_size, font = font, text_color = ink,
		})
		ui.spacer(cx)
		if state.show_alphabet {
			ui.divider(cx, {w = ui.grow(), h = ui.px(1), bg = RULE})
			ui.label(cx, "ABCDEFGHIJKLMNOPQRSTUVWXYZ", {w = ui.grow(), font = font, text_size = 20, text_color = ink})
			ui.label(cx, "abcdefghijklmnopqrstuvwxyz  0123456789", {w = ui.grow(), font = font, text_size = 17, text_color = ink})
		}
	}
}
