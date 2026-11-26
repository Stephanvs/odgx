// One window of settings, drawn in the look of four design systems.
//
// Run from odgx/:  odin run ../site/scripts/kits -collection:odgx=. -- midnight
//
// The controls and their layout are the same in every look: a text field, a
// radio group, a toggle, a slider, and two buttons. Only the styles differ.
// The landing page shows the frame odgx drew for each look, and the style of
// the primary button beside it, which it reads from the procedures below.
// scripts/captures.mjs runs this program once per look.
package kits

import "core:fmt"
import "core:os"
import "odgx:host"
import "odgx:ui"

// Paper: the inks of the Type room example.
PAPER   :: ui.Color{249, 247, 237, 255}
SURFACE :: ui.Color{235, 231, 215, 255}
INK     :: ui.Color{27, 55, 44, 255}
MOSS    :: ui.Color{85, 102, 89, 255}
RULE    :: ui.Color{188, 194, 175, 255}
FERN    :: ui.Color{44, 103, 73, 255}
RUST    :: ui.Color{168, 69, 45, 255}

// Midnight: an editor's dark panels.
NIGHT  :: ui.Color{30, 34, 39, 255}
PANEL  :: ui.Color{40, 44, 51, 255}
WELL   :: ui.Color{33, 37, 43, 255}
SLATE  :: ui.Color{70, 75, 87, 255}
MIST   :: ui.Color{220, 224, 229, 255}
HAZE   :: ui.Color{169, 175, 188, 255}
SKY    :: ui.Color{116, 173, 232, 255}
BRIGHT :: ui.Color{155, 196, 240, 255}

// Brutalist: black lines, one loud color, hard shadows.
WHITE  :: ui.Color{255, 255, 255, 255}
BLACK  :: ui.Color{17, 17, 17, 255}
CHALK  :: ui.Color{245, 243, 236, 255}
GRAY   :: ui.Color{94, 94, 94, 255}
YELLOW :: ui.Color{255, 221, 51, 255}
LEMON  :: ui.Color{255, 236, 128, 255}

// Soft: round shapes, no lines, a tinted shadow.
LILAC  :: ui.Color{240, 236, 250, 255}
CLOUD  :: ui.Color{246, 243, 252, 255}
PLUM   :: ui.Color{42, 37, 64, 255}
DUSK   :: ui.Color{108, 100, 138, 255}
PETAL  :: ui.Color{222, 214, 242, 255}
VIOLET :: ui.Color{110, 82, 235, 255}
IRIS   :: ui.Color{131, 106, 245, 255}

HARD_SHADOW := [?]ui.Shadow{{offset = {4, 4}, color = BLACK}}
CARD_HARD   := [?]ui.Shadow{{offset = {6, 6}, color = BLACK}}
GLOW        := [?]ui.Shadow{{offset = {0, 6}, blur = 8, color = {110, 82, 235, 90}}}
CARD_SOFT   := [?]ui.Shadow{{offset = {0, 12}, blur = 16, color = {72, 54, 140, 40}}}

paper_button :: proc() -> ui.Style {
	return {
		h = ui.px(36), pad = ui.pad_xy(16, 0),
		align = .Center, cursor = .Pointer,
		bg = INK, border_w = 2, border = INK,
		hover = {bg = FERN}, active = {bg = MOSS},
		focused = {border = RUST},
	}
}

midnight_button :: proc() -> ui.Style {
	return {
		h = ui.px(36), pad = ui.pad_xy(16, 0),
		align = .Center, cursor = .Pointer,
		bg = SKY, radius = 6, border_w = 1, border = SKY,
		hover = {bg = BRIGHT}, active = {bg = HAZE},
		focused = {border = MIST},
	}
}

brutalist_button :: proc() -> ui.Style {
	return {
		h = ui.px(36), pad = ui.pad_xy(16, 0),
		align = .Center, cursor = .Pointer,
		bg = YELLOW, border_w = 3, border = BLACK,
		shadows = HARD_SHADOW[:],
		hover = {bg = LEMON}, active = {bg = WHITE},
		focused = {border = GRAY},
	}
}

soft_button :: proc() -> ui.Style {
	return {
		h = ui.px(36), pad = ui.pad_xy(20, 0),
		align = .Center, cursor = .Pointer,
		bg = VIOLET, radius = 18,
		shadows = GLOW[:],
		hover = {bg = IRIS}, active = {bg = PLUM},
		focused = {bg = IRIS},
	}
}

Look :: enum {Paper, Midnight, Brutalist, Soft}

// What the rest of the window takes from a look. The primary button has a
// style of its own, above.
Kit :: struct {
	window, card, field: ui.Color,
	text, muted, line:   ui.Color,
	accent, on_accent:   ui.Color,
	border_w:            f32,
	radius, card_radius: f32,
	knob_radius:         f32,
	mono:                bool,
	card_shadows:        []ui.Shadow,
	primary:             proc() -> ui.Style,
}

kit_of :: proc(look: Look) -> Kit {
	switch look {
	case .Paper:
		return {
			window = SURFACE, card = PAPER, field = PAPER, text = INK, muted = MOSS, line = RULE,
			accent = FERN, on_accent = PAPER, border_w = 1, knob_radius = 6, primary = paper_button,
		}
	case .Midnight:
		return {
			window = NIGHT, card = PANEL, field = WELL, text = MIST, muted = HAZE, line = SLATE,
			accent = SKY, on_accent = NIGHT, border_w = 1, radius = 6, card_radius = 10, knob_radius = 6,
			primary = midnight_button,
		}
	case .Brutalist:
		return {
			window = CHALK, card = WHITE, field = WHITE, text = BLACK, muted = GRAY, line = BLACK,
			accent = YELLOW, on_accent = BLACK, border_w = 3, mono = true,
			card_shadows = CARD_HARD[:], primary = brutalist_button,
		}
	case .Soft:
		return {
			window = LILAC, card = WHITE, field = CLOUD, text = PLUM, muted = DUSK, line = PETAL,
			accent = VIOLET, on_accent = WHITE, radius = 12, card_radius = 24, knob_radius = 7,
			card_shadows = CARD_SOFT[:], primary = soft_button,
		}
	}
	return {}
}

State :: struct {
	look:   Look,
	name:   ui.Text_Field,
	plan:   int,
	digest: bool,
	seats:  f32,
}

PLANS := [?]string{"Free", "Team", "Studio"}
SEATS :: ui.Slider_Range{1, 20, 1}

main :: proc() {
	state := State{plan = 1, digest = true, seats = 8}
	if len(os.args) > 1 {
		switch os.args[1] {
		case "paper":     state.look = .Paper
		case "midnight":  state.look = .Midnight
		case "brutalist": state.look = .Brutalist
		case "soft":      state.look = .Soft
		case:
			fmt.eprintln("usage: kits [paper|midnight|brutalist|soft]")
			return
		}
	}
	ui.text_field_set(&state.name, "Canopy")

	kit := kit_of(state.look)
	theme := ui.Theme {
		colors  = {background = kit.window, text = kit.text, border = kit.line, icon = kit.text},
		metrics = {text_base = 15, icon_size = 16, caret_blink_timeout_ms = 10_000},
	}
	app: host.Host
	if err := host.init(&app, {app_name = "kits", theme = &theme}); err != nil {
		fmt.eprintln("kits: cannot start:", err)
		return
	}
	defer host.destroy(&app)
	if _, err := host.open_window(&app, {title = "Workspace settings", size = {460, 372}}, &state, build); err != nil {
		fmt.eprintln("kits: cannot open a window:", err)
		return
	}
	if err := host.run(&app); err != nil {fmt.eprintln("kits: stopped:", err)}
}

build :: proc(cx: ^ui.Context, state: ^State) {
	kit := kit_of(state.look)
	body: ui.Style = {font = .Mono if kit.mono else .Ui, text_size = 14, text_color = kit.text}
	strong := body
	strong.font = .Mono if kit.mono else .Ui_Semibold

	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(20), bg = kit.window}) {
		if ui.v_flex(cx, {
			w = ui.grow(), h = ui.grow(), pad = ui.pad_all(20), gap = 14,
			bg = kit.card, radius = kit.card_radius, border_w = kit.border_w, border = kit.line,
			shadows = kit.card_shadows,
		}) {
			heading := strong
			heading.text_size = 20
			ui.label(cx, "Workspace settings", heading)

			if ui.v_flex(cx, {w = ui.grow(), gap = 6}) {
				ui.label(cx, "Name", strong)
				ui.text_field(cx, &state.name, "Name your workspace", "Name", style = {
					w = ui.grow(), h = ui.px(36), pad = ui.pad_xy(12, 0), align = .Center, cursor = .Text,
					bg = kit.field, radius = kit.radius, border_w = kit.border_w, border = kit.line,
					font = body.font, text_size = 14, text_color = kit.text,
					focused = {border = kit.accent},
				}, paint = {placeholder = kit.muted, selection = kit.line, caret = kit.text, caret_width = 2}, id = "name")
			}

			if ui.radio_group(cx, "Plan", &state.plan, {w = ui.grow(), gap = 6}, id = "plan") {
				for name, i in PLANS {
					selected := state.plan == i
					option: ui.Signal
					if ui.radio_option(cx, name, i, &option, {
						w = ui.grow(), h = ui.px(34), align = .Center, justify = .Center, cursor = .Pointer,
						bg = kit.accent if selected else kit.field, radius = kit.radius,
						border_w = kit.border_w, border = kit.accent if selected && kit.border_w < 3 else kit.line,
						focused = {border = kit.text},
					}) {
						label := strong if selected else body
						label.text_color = kit.on_accent if selected else kit.text
						ui.label(cx, name, label)
					}
				}
			}

			digest: ui.Signal
			if ui.toggle(cx, "Weekly digest", &state.digest, &digest, {
				w = ui.grow(), h = ui.px(26), align = .Center, gap = 10, cursor = .Pointer,
			}, id = "digest") {
				if ui.h_flex(cx, {
					w = ui.px(38), h = ui.px(22), align = .Center, pad = ui.pad_xy(4, 0),
					justify = .End if state.digest else .Start,
					bg = kit.accent if state.digest else kit.line,
					radius = 11 if kit.knob_radius > 0 else 0, border_w = kit.border_w if kit.border_w >= 3 else 0, border = kit.line,
				}) {
					ui.divider(cx, {w = ui.px(14), h = ui.px(14), bg = kit.on_accent if state.digest else kit.card, radius = kit.knob_radius})
				}
				ui.label(cx, "Weekly digest", body)
			}

			if ui.h_flex(cx, {w = ui.grow(), align = .Center, gap = 12}) {
				ui.label(cx, "Seats", strong)
				slider: ui.Signal
				if ui.slider(cx, "Seats", &state.seats, SEATS, &slider, {
					w = ui.grow(), h = ui.px(22), align = .Center, cursor = .Pointer,
				}, id = "seats") {
					left := (SEATS.max - state.seats) / (SEATS.max - SEATS.min)
					if left < 1 {ui.divider(cx, {w = ui.grow(1 - left), h = ui.px(4), bg = kit.accent, radius = kit.knob_radius / 3})}
					ui.divider(cx, {
						w = ui.px(14), h = ui.px(14), bg = kit.accent, radius = kit.knob_radius,
						border_w = kit.border_w if kit.border_w >= 3 else 0, border = kit.line,
					})
					if left > 0 {ui.divider(cx, {w = ui.grow(left), h = ui.px(4), bg = kit.line, radius = kit.knob_radius / 3})}
				}
				count := body
				count.font = .Mono
				count.text_color = kit.muted
				ui.label(cx, fmt.tprintf("%d", int(state.seats)), count)
			}

			ui.spacer(cx)
			if ui.h_flex(cx, {w = ui.grow(), align = .Center, gap = 10}) {
				ui.spacer(cx)
				cancel: ui.Signal
				if ui.button(cx, "Cancel", &cancel, {
					h = ui.px(36), pad = ui.pad_xy(16, 0), align = .Center, cursor = .Pointer,
					bg = kit.field, radius = kit.radius if kit.card_radius < 24 else 18,
					border_w = kit.border_w, border = kit.line,
					hover = {bg = kit.line}, focused = {border = kit.text},
				}, id = "cancel") {
					ui.label(cx, "Cancel", body)
				}
				save: ui.Signal
				if ui.button(cx, "Save changes", &save, kit.primary(), id = "save") {
					label := strong
					label.text_color = kit.on_accent
					ui.label(cx, "Save changes", label)
				}
			}
		}
	}
}
