package ui

import "base:runtime"
import "core:strings"

// Opens a window drag region. On macOS the leading padding reserves at least
// 80 logical pixels for the native traffic lights. Children supply the title,
// interactive client areas, and any caption controls.
@(deferred_in_out = _title_bar_end)
title_bar :: proc(cx: ^Context, style := Style{}, loc := #caller_location) -> bool {
	st := style
	if cx.desc.os == .Mac {st.pad[3] = max(st.pad[3], 80)}
	if open_box(cx, st, .Title_Bar, {}, nil, loc) == nil {return false}
	interact(cx, {.Window_Drag})
	return true
}

@(private)
_title_bar_end :: proc(cx: ^Context, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// The operation advertised by a caption region. Maximize toggles on and off.
Caption_Control :: enum u8 {Minimize, Maximize, Close}

// Opens a named region for application-provided caption content. Windows owns
// the non-client click, including snap layouts. Linux delivers one window
// action per click. On macOS the native traffic lights own these controls.
@(deferred_in_out = _caption_region_end)
caption_region :: proc(cx: ^Context, control: Caption_Control, name: string, signal: ^Signal, style := Style{}, loc := #caller_location) -> bool {
	signal^ = {}
	if cx.desc.os == .Mac {return false}
	b := open_box(cx, style, .Button, {}, int(control), loc)
	if b == nil {return false}
	b.name = strings.clone(name, cx.curr.allocator)
	sense := [Caption_Control]Sense{.Minimize = .Window_Minimize, .Maximize = .Window_Maximize, .Close = .Window_Close}
	senses := Senses{.Hover, sense[control]}
	if cx.desc.os == .Linux {senses += {.Click}}
	signal^ = interact(cx, senses)
	if signal.clicked {
		switch control {
		case .Minimize: append(&cx.actions_out, Minimize_Window{})
		case .Maximize: append(&cx.actions_out, Toggle_Maximize{})
		case .Close:    append(&cx.actions_out, Close_Window{})
		}
	}
	return true
}

@(private)
_caption_region_end :: proc(cx: ^Context, _: Caption_Control, _: string, _: ^Signal, _: Style, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}
