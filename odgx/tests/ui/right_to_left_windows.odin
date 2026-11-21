package ui_test

import "core:fmt"
import "core:image/png"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:text"
import "odgx:ui"
import example_style "odgx:examples"
import "odgx:uitest"
import fixtures "odgx:tests"

// A harness whose fonts fall back to the system's, for the Hebrew that the
// embedded fonts do not cover: Segoe UI supplies the letters and Plex the
// space. At 10 px "אבג" is 16.455 px wide and "דהו" 14.023.
Hebrew :: struct {
	fonts: text.Font_Set,
	h:     uitest.Harness,
}

// False, with a skip logged, on a system without Segoe UI.
hebrew_init :: proc(t: ^testing.T, x: ^Hebrew, size: ui.Logical) -> bool {
	testing.expect_value(t, text.font_set_load_default(&x.fonts), text.Error.None)
	for path in x.fonts.missing {
		if strings.has_suffix(path, `\segoeui.ttf`) {
			log.infof("skipped: this system has no %s", path)
			text.font_set_destroy(&x.fonts)
			return false
		}
	}
	fixtures.init(&x.h, {size = size, fonts = &x.fonts})
	return true
}

hebrew_destroy :: proc(x: ^Hebrew) {
	uitest.destroy(&x.h)
	text.font_set_destroy(&x.fonts)
}

Hebrew_Field_App :: struct {
	field: ui.Text_Field,
}

// The field's text starts at x = 16: 10 px of padding around the column and
// 6 inside the field.
hebrew_field_build :: proc(cx: ^ui.Context, s: ^Hebrew_Field_App) {
	if ui.v_flex(cx, {pad = ui.pad_all(10)}) {
		example_style.field(cx, &s.field, name = "Name", style = {w = ui.px(200), text_size = 10})
	}
}

// The x range of the last frame's Rect instances in `color` that are `height`
// target px tall, or of all of them when height is 0: from the smallest x0 to
// the largest x1, and the width of the first one.
rects_in :: proc(h: ^uitest.Harness, color: ui.Color, height: f32 = 0) -> (x0, x1, first_width: f32, count: int) {
	for inst in h.last.draw.instances {
		if inst.kind != .Rect || inst.color != color {continue}
		if height > 0 && inst.rect[3] - inst.rect[1] != height {continue}
		if count == 0 {x0, x1, first_width = inst.rect[0], inst.rect[2], inst.rect[2] - inst.rect[0]}
		x0, x1 = min(x0, inst.rect[0]), max(x1, inst.rect[2])
		count += 1
	}
	return
}

// The caret of byte 0 of a right-to-left line is at its right end, so the
// selection runs from the caret of the end of the text, on the left, to it.
@(test)
selecting_right_to_left_text_paints_the_span_between_its_two_carets :: proc(t: ^testing.T) {
	x: Hebrew
	if !hebrew_init(t, &x, {300, 100}) {return}
	defer hebrew_destroy(&x)
	s: Hebrew_Field_App
	uitest.run(&x.h, &s, hebrew_field_build)
	uitest.key(&x.h, "tab")
	uitest.type_text(&x.h, "אבג דהו")
	uitest.key(&x.h, "ctrl-a")
	uitest.run(&x.h, &s, hebrew_field_build)

	x0, x1, width, count := rects_in(&x.h, example_style.palette.colors.text_selection_background)
	testing.expect_value(t, count, 1)
	testing.expect_value(t, width, 33)
	testing.expect_value(t, x0, 16)
	testing.expect_value(t, x1, 49)
}

// An input method composes right-to-left text: the underline spans it.
@(test)
a_right_to_left_composition_is_underlined_from_end_to_end :: proc(t: ^testing.T) {
	x: Hebrew
	if !hebrew_init(t, &x, {300, 100}) {return}
	defer hebrew_destroy(&x)
	s: Hebrew_Field_App
	uitest.run(&x.h, &s, hebrew_field_build)
	uitest.key(&x.h, "tab")
	uitest.send(&x.h, ui.Ime_Event{kind = .Compose, text = "אבג", caret = 6})
	uitest.run(&x.h, &s, hebrew_field_build)

	x0, x1, width, count := rects_in(&x.h, x.h.theme.colors.text, height = 1)
	testing.expect_value(t, count, 1)
	testing.expect_value(t, width, 16)
	testing.expect_value(t, x0, 16)
	testing.expect_value(t, x1, 32)
}

Hebrew_Label_App :: struct {
	width: f32,
}

hebrew_label_build :: proc(cx: ^ui.Context, s: ^Hebrew_Label_App) {
	ui.label(cx, "אבג דהו", style = {w = ui.px(s.width), text_size = 10})
}

// What the glyph instances of the last frame draw, left to right: the byte
// offset of the cluster of `str` that each one is a glyph of, or -1 for an
// ellipsis. A glyph is known by the atlas slot it samples, at any of the four
// pen phases.
drawn_clusters :: proc(h: ^uitest.Harness, str: string, px: f32) -> []int {
	ts := &h.text_system
	Known :: struct {
		page:    draw.Page_Index,
		uv:      [4]f32,
		cluster: int,
	}
	known := make([dynamic]Known, context.temp_allocator)
	runs := [2]^text.Shaped_Run{text.shape_cached(ts, str, .Ui), text.shape_cached(ts, "…", .Ui)}
	for run, k in runs {
		for g in run.glyphs {
			for phase in u8(0) ..< 4 {
				slot, status := text.glyph(ts, {face = g.face, id = g.id, size_q4 = u16(px * 4), subpx = phase, mode = .Coverage})
				if status == .Ready {append(&known, Known{slot.page, slot.uv, int(g.cluster) if k == 0 else -1})}
			}
		}
	}
	Drawn :: struct {
		x:       f32,
		cluster: int,
	}
	drawn := make([dynamic]Drawn, context.temp_allocator)
	for inst in h.last.draw.instances {
		if inst.kind != .Glyph {continue}
		cluster := -2
		for k in known {
			if k.page == inst.page && k.uv == inst.data {
				cluster = k.cluster
				break
			}
		}
		append(&drawn, Drawn{inst.rect[0], cluster})
	}
	slice.sort_by(drawn[:], proc(a, b: Drawn) -> bool {return a.x < b.x})
	clusters := make([]int, len(drawn), context.temp_allocator)
	for d, i in drawn {clusters[i] = d.cluster}
	return clusters
}

// A truncated label keeps the start of its text. In a right-to-left line the
// start is at the right, so the ellipsis goes at the left end, where the text
// would go on. 25 px holds the ellipsis and "אבג", whose letters start at
// bytes 4, 2, and 0 from left to right.
@(test)
a_truncated_right_to_left_label_keeps_its_start_and_ends_on_the_left :: proc(t: ^testing.T) {
	x: Hebrew
	if !hebrew_init(t, &x, {300, 100}) {return}
	defer hebrew_destroy(&x)
	s := Hebrew_Label_App{width = 200}
	uitest.run(&x.h, &s, hebrew_label_build)
	testing.expect(t, slice.equal(drawn_clusters(&x.h, "אבג דהו", 10), []int{11, 9, 7, 4, 2, 0}), "the whole line, read right to left")

	s.width = 25
	uitest.run(&x.h, &s, hebrew_label_build)
	got := drawn_clusters(&x.h, "אבג דהו", 10)
	testing.expectf(t, slice.equal(got, []int{-1, 4, 2, 0}), "the ellipsis, then the start of the text: %v", got)
}

Hebrew_Capture_App :: struct {
	field: ui.Text_Field,
}

hebrew_capture_build :: proc(cx: ^ui.Context, s: ^Hebrew_Capture_App) {
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), pad = ui.pad_all(10), gap = 8, bg = example_style.palette.colors.panel_background}) {
		example_style.field(cx, &s.field, name = "Name", style = {w = ui.px(120)})
		ui.label(cx, "אבג דהו")
		ui.label(cx, "אבג דהו", style = {w = ui.px(34)})
	}
}

// Writes hebrew.png under build/captures at 200% for a person to look at: a
// field with all of its Hebrew text selected, the whole line, and the line
// truncated with its ellipsis on the left.
@(test)
right_to_left_text_renders :: proc(t: ^testing.T) {
	x: Hebrew
	if !hebrew_init(t, &x, {160, 110}) {return}
	defer hebrew_destroy(&x)
	x.h.scale = 2
	os.make_directory_all(CAPTURE_DIR)
	s: Hebrew_Capture_App
	uitest.run(&x.h, &s, hebrew_capture_build)
	uitest.key(&x.h, "tab")
	uitest.type_text(&x.h, "אבג דהו")
	uitest.key(&x.h, "ctrl-a")
	r := uitest.run(&x.h, &s, hebrew_capture_build)
	for i := 0; r.next.asap && i < 100; i += 1 {r = uitest.run(&x.h, &s, hebrew_capture_build)}
	img, err := gpu.capture_list(uitest.last_draw(&x.h), nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(img.pixels)
	path := fmt.tprintf("%s/hebrew.png", CAPTURE_DIR)
	testing.expectf(t, png.save_to_file(path, &img) == nil, "cannot write %s", path)
}
