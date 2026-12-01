package workbench

import "core:fmt"
import "core:math"
import example_style "odgx:examples"
import "odgx:ui"

@(private)
title_bar_style :: proc(cx: ^ui.Context) -> ui.Style {
	leading: f32 = 80 if cx.desc.os == .Mac else 8
	th := &example_style.palette
	return {
		w = ui.grow(), h = ui.px(th.metrics.title_bar_height), align = .Center, gap = 8, pad = {0, 0, 0, leading},
		bg = th.colors.title_bar_background if cx.input.active else th.colors.title_bar_inactive_background,
		border = th.colors.border_variant, border_w = 1, sides = {.Bottom},
	}
}

@(private)
tab_bar_style :: proc(th: ^example_style.Palette) -> ui.Style {
	return {
		w = ui.grow(), h = ui.px(th.metrics.tab_bar_height), bg = th.colors.tab_bar_background,
		border = th.colors.border, border_w = 1, sides = {.Bottom},
	}
}

// The preview of a tab that is dragged: its title on a raised chip. A preview
// starts at the corner of the box that was grabbed. The top margin hangs the
// chip one tab bar lower, so it covers neither the tabs nor the mark on the
// tab it is dragged over.
@(private)
tab_preview_style :: proc(th: ^example_style.Palette) -> ui.Style {
	return {
		margin = {th.metrics.tab_bar_height, 0, 0, 0},
		pad = ui.pad_xy(12, 6), bg = th.colors.elevated_surface_background,
		border = th.colors.border, border_w = 1, radius = th.metrics.radius_md, shadows = th.metrics.raised_shadows[:],
	}
}

// What a document's tab reports in one frame.
@(private)
Tab_Result :: struct {
	clicked: bool,
	closed:  bool,
	dropped: Maybe(u32), // the id of the document whose tab was dropped on this one
	after:   bool, // a tab dropped here goes after this one, and not before it
}

@(private)
document_tab :: proc(cx: ^ui.Context, doc: Doc, active: bool) -> (result: Tab_Result) {
	th := &example_style.palette
	st := ui.Style {
		h = ui.grow(), pad = ui.pad_xy(12, 0), gap = 6, align = .Center,
		bg = th.colors.tab_active_background if active else th.colors.tab_inactive_background,
		border = th.colors.border, border_w = 1, sides = {.Right},
	}
	if !active {st.hover = {bg = th.colors.ghost_element_hover}}
	// While its own drag is in progress the tab keeps its place at half
	// opacity, so the bar still shows where it came from.
	dragged, dragging := ui.dragging(cx, Drag)
	own_drag := dragging && dragged.key == u64(doc.id)
	if own_drag {st.opacity = 0.5}
	tab: ui.Signal
	if ui.tab(cx, doc.title, active, &tab, st, id = int(doc.id)) {
		// A tab is dragged as its document's id, and it takes any tab but
		// itself: it leaves the kind out while its own drag is in progress.
		ui.drag_source(cx, Drag.Tab, u64(doc.id))
		takes := bit_set[Drag]{} if own_drag else {.Tab}
		drop := ui.drop_target(cx, Drag, takes)
		result.after = tab.pointer.x >= (tab.rect.min.x + tab.rect.max.x) / 2
		if drop.over != nil {
			// A mark on the edge the dragged tab will go to. It is pinned in
			// the tab, so it takes no room and nothing moves when it shows.
			edge := ui.Float_Pin{top = 0, bottom = 0, right = 0} if result.after else ui.Float_Pin{top = 0, bottom = 0, left = 0}
			ui.divider(cx, {w = ui.px(2), bg = th.colors.text_accent, float = edge})
		}
		if dropped, ok := drop.dropped.?; ok {result.dropped = u32(dropped.key)}
		ui.label(cx, doc.title, {text_color = th.colors.text if active else th.colors.text_muted})
		close_style := ui.Style{w = ui.px(16), h = ui.px(16)}
		if active || tab.hovered {
			close_style.radius = th.metrics.radius_sm
			close_style.hover = {bg = th.colors.ghost_element_hover}
			close: ui.Signal
			if ui.tab_close(cx, fmt.tprintf("Close %s", doc.title), &close, close_style) {
				chrome_glyph(cx, .Close, th.colors.icon if close.hovered else th.colors.icon_muted)
			}
			result.closed = close.clicked
		} else {
			ui.div(cx, close_style) // reserve the same width while the close control is hidden
		}
	}
	result.clicked = tab.clicked
	return
}

@(private)
window_controls :: proc(cx: ^ui.Context) {
	if cx.desc.os == .Mac {return}
	th := &example_style.palette
	if ui.div(cx, {h = ui.grow()}, id = "window controls") {
		names := [ui.Caption_Control]string{.Minimize = "Minimize", .Maximize = "Restore" if cx.input.maximized else "Maximize", .Close = "Close"}
		glyphs := [ui.Caption_Control]Chrome_Glyph{.Minimize = .Minimize, .Maximize = .Restore if cx.input.maximized else .Maximize, .Close = .Close}
		for control in ui.Caption_Control {
			st := ui.Style {
				w = ui.px(46), h = ui.grow(),
				hover = {bg = th.colors.ghost_element_hover}, active = {bg = th.colors.ghost_element_active},
			}
			if control == .Close {
				st.hover = {bg = th.colors.window_close_hover}
				st.active = st.hover
			}
			s: ui.Signal
			if ui.caption_region(cx, control, names[control], &s, st) {
				color := th.colors.icon
				if control == .Close && (s.hovered || s.held) {color = {255, 255, 255, 255}}
				chrome_glyph(cx, glyphs[control], color)
			}
		}
	}
}

@(private)
Chrome_Glyph :: enum u8 {Minimize, Maximize, Restore, Close}

// One physical pixel at ordinary DPI. Snap in window coordinates so that the
// same glyph remains crisp when its container starts on a fractional pixel.
@(private)
chrome_glyph :: proc(cx: ^ui.Context, glyph: Chrome_Glyph, color: ui.Color) {
	if ui.canvas(cx, {w = ui.grow(), h = ui.grow()}) {
		rect := ui.interact(cx, {}).rect
		if rect == {} {return}
		scale := cx.input.scale
		origin := cast([2]f32)rect.min * scale
		left, top := math.round(origin.x), math.round(origin.y)
		right, bottom := math.round(rect.max.x * scale), math.round(rect.max.y * scale)
		stroke := max(1, math.floor(scale)) / scale
		c := ([2]f32{math.floor((left + right) / 2), math.floor((top + bottom) / 2)} - origin) / scale + stroke / 2
		half := math.round(clamp(min(right - left, bottom - top) / 4, 3 * scale, 5 * scale)) / scale
		switch glyph {
		case .Close:
			ui.draw_line(cx, c - half, c + half, stroke, color)
			ui.draw_line(cx, {c.x - half, c.y + half}, {c.x + half, c.y - half}, stroke, color)
		case .Minimize:
			ui.draw_line(cx, {c.x - half, c.y}, {c.x + half, c.y}, stroke, color)
		case .Maximize:
			ui.draw_rect(cx, {c - half - stroke / 2, c + half + stroke / 2}, {}, border = color, border_w = stroke)
		case .Restore:
			gap := math.round(2 * scale) / scale
			front_min := [2]f32{c.x - half, c.y - half + gap}
			front_max := [2]f32{c.x + half - gap, c.y + half}
			ui.draw_rect(cx, {front_min - stroke / 2, front_max + stroke / 2}, {}, border = color, border_w = stroke)
			back_corner := [2]f32{front_max.x + gap, front_min.y - gap}
			ui.draw_line(cx, front_min + {gap, -gap}, back_corner, stroke, color)
			ui.draw_line(cx, back_corner, front_max + {gap, -gap}, stroke, color)
		}
	}
}
