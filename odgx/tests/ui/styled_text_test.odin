package ui_test

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:mem"
import "core:os"
import "core:testing"
import "odgx:draw"
import "odgx:text"
import "odgx:ui"
import "odgx:uitest"
import fixtures "odgx:tests"

// Unless a test says otherwise, every label here is in the Mono font at size
// 10 and sits at (10, 10). A character and the ellipsis advance 6 px, the
// line is 13 px tall, the first baseline is at round(10 + 10.25) = 20, and an
// underline fills row 21. So the clusters of "aaaa" span x = 10 to 16, 16 to
// 22, 22 to 28, and 28 to 34.

YELLOW :: draw.Color{255, 255, 0, 255}

// The colors of the last frame's Glyph instances, in paint order.
glyph_colors :: proc(h: ^uitest.Harness) -> []draw.Color {
	colors := make([dynamic]draw.Color, context.temp_allocator)
	for inst in h.last.draw.instances {
		if inst.kind == .Glyph {append(&colors, inst.color)}
	}
	return colors[:]
}

// The left edge of each of the last frame's Glyph instances, in paint order.
glyph_lefts :: proc(h: ^uitest.Harness) -> []f32 {
	lefts := make([dynamic]f32, context.temp_allocator)
	for inst in h.last.draw.instances {
		if inst.kind == .Glyph {append(&lefts, inst.rect[0])}
	}
	return lefts[:]
}

expect_colors :: proc(t: ^testing.T, got, want: []draw.Color, loc := #caller_location) {
	if !testing.expectf(t, len(got) == len(want), "%d glyphs, want %d: %v", len(got), len(want), got, loc = loc) {return}
	for color, i in got {testing.expectf(t, color == want[i], "glyph %d is %v, want %v", i, color, want[i], loc = loc)}
}

// Writes the backend's image to build/captures/<name>.png for a person to
// look at.
save_capture :: proc(t: ^testing.T, img: image.Image, name: string) {
	os.make_directory_all(CAPTURE_DIR)
	path := fmt.tprintf("%s/%s.png", CAPTURE_DIR, name)
	capture := img
	testing.expectf(t, png.save_to_file(path, &capture) == nil, "cannot write %s", path)
}

// A white label in Mono at size 10, `width` wide.
mono :: proc(width: ui.Size = {}) -> ui.Style {
	return {w = width, font = .Mono, text_size = 10, text_color = WHITE}
}

Ranges_App :: struct {
	text:   string,
	ranges: []ui.Text_Range,
	style:  ui.Style,
}

ranges_build :: proc(cx: ^ui.Context, s: ^Ranges_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		ui.styled_label(cx, s.text, s.ranges, s.style)
	}
}

// Three ranges over "aaaa", each later one over part of the one before. Each
// cluster takes the text color of the last range over it that sets one, and
// the background of the first range shows under all four, since no later
// range sets one. The label is laid out and named as the plain label is, and
// its glyphs stay where the plain label's are.
@(test)
ranges_paint_their_clusters_and_move_no_glyph :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	style := mono(ui.px(40))
	s := Ranges_App{text = "aaaa", style = style}
	uitest.run(&h, &s, ranges_build)
	plain := glyph_lefts(&h)
	expect_colors(t, glyph_colors(&h), {WHITE, WHITE, WHITE, WHITE})

	ranges := [?]ui.Text_Range {
		{bytes = {0, 4}, paint = {text_color = RED, background = BLUE}},
		{bytes = {1, 3}, paint = {text_color = GREEN}},
		{bytes = {2, 4}, paint = {text_color = YELLOW}},
	}
	s.ranges = ranges[:]
	uitest.run(&h, &s, ranges_build)
	expect_colors(t, glyph_colors(&h), {RED, GREEN, YELLOW, YELLOW})
	expect_rects(t, rects_colored(&h, BLUE), {{10, 10, 34, 23}})
	lefts := glyph_lefts(&h)
	if testing.expect_value(t, len(lefts), 4) {
		for left, i in lefts {
			testing.expect_value(t, left, plain[i])
			testing.expect_value(t, left - lefts[0], f32(6 * i))
		}
	}
	label, found := uitest.find(&h, {role = .Label, name = "aaaa"})
	testing.expect(t, found, "the label is named by its whole text")
	testing.expect_value(t, label.rect, ui.Rect{{10, 10}, {50, 23}})
}

// Field by field, the last range that covers a cluster and sets a field
// decides it, and the label gives what no range sets. On "aaaa" with the
// label's white text and no underline:
//
//   [0, 4) blue background, underline     all four
//   [1, 2) red text                       the second, unless a later range sets its color
//   [1, 3) green text                     the second and the third
//   [3, 4) transparent background         clears the fourth's
//   [2, 3) no underline                   takes the third's away
//
// So the text is white, green, green, white; the background runs under the
// first three; and the underline is white, green, none, white. With the red
// range moved after the green one, the second letter and its underline are
// red.
@(test)
overlapping_ranges_resolve_field_by_field_in_caller_order :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	style := mono(ui.px(40))
	under := ui.Text_Range{bytes = {0, 4}, paint = {background = BLUE, underline = true}}
	red := ui.Text_Range{bytes = {1, 2}, paint = {text_color = RED}}
	green := ui.Text_Range{bytes = {1, 3}, paint = {text_color = GREEN}}
	cleared := ui.Text_Range{bytes = {3, 4}, paint = {background = ui.Color{}}}
	no_rule := ui.Text_Range{bytes = {2, 3}, paint = {underline = false}}

	first := [?]ui.Text_Range{under, red, green, cleared, no_rule}
	s := Ranges_App{text = "aaaa", ranges = first[:], style = style}
	uitest.run(&h, &s, ranges_build)
	expect_colors(t, glyph_colors(&h), {WHITE, GREEN, GREEN, WHITE})
	expect_rects(t, rects_colored(&h, BLUE), {{10, 10, 28, 23}})
	expect_rects(t, rects_colored(&h, WHITE), {{10, 21, 16, 22}, {28, 21, 34, 22}})
	expect_rects(t, rects_colored(&h, GREEN), {{16, 21, 22, 22}})

	second := [?]ui.Text_Range{under, green, red, cleared, no_rule}
	s.ranges = second[:]
	uitest.run(&h, &s, ranges_build)
	expect_colors(t, glyph_colors(&h), {WHITE, RED, GREEN, WHITE})
	expect_rects(t, rects_colored(&h, RED), {{16, 21, 22, 22}})
	expect_rects(t, rects_colored(&h, GREEN), {})
}

Pointer_App :: struct {
	text:    string,
	ranges:  []ui.Text_Range,
	style:   ui.Style,
	hovered: ui.Text_Tag,
	clicks:  [3]int, // per tag
}

pointer_build :: proc(cx: ^ui.Context, s: ^Pointer_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		signal := ui.styled_label(cx, s.text, s.ranges, s.style)
		s.hovered = signal.hovered
		if signal.clicked != 0 {s.clicks[signal.clicked] += 1}
	}
}

// "aa aa" wraps at 20 px into "aa " and "aa", each 12 px wide and centered:
// x = 14 to 26. A match over all five bytes draws one background per line,
// each a line box tall, and an underline under each. The space that hangs at
// the end of the first line, from x = 26 to 32, gets no background, no
// underline, and takes no pointer.
@(test)
a_match_on_a_wrapped_label_has_a_background_per_line_and_none_where_space_hangs :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	style := mono(ui.px(20))
	style.wrap, style.text_align = true, .Center
	match := [1]ui.Text_Range{{bytes = {0, 5}, paint = {background = BLUE, underline = true}, tag = 1}}
	s := Pointer_App{text = "aa aa", ranges = match[:], style = style}
	uitest.run(&h, &s, pointer_build)
	label, _ := uitest.find(&h, {role = .Label})
	testing.expect_value(t, label.rect, ui.Rect{{10, 10}, {30, 36}})
	expect_rects(t, rects_colored(&h, BLUE), {{14, 10, 26, 23}, {14, 23, 26, 36}})
	expect_rects(t, rects_colored(&h, WHITE), {{14, 21, 26, 22}, {14, 34, 26, 35}})

	images := render_both(t, &h)
	defer delete_images(images)
	expect_pixel(t, images, 20, 22, BLUE) // under the first line's letters, below their underline
	expect_pixel(t, images, 28, 15, WINDOW) // the space that hangs
	expect_pixel(t, images, 28, 28, WINDOW) // right of the second line
	save_capture(t, images[0], "styled-text-wrap")

	Probe :: struct {
		at:      ui.Logical,
		hovered: ui.Text_Tag,
	}
	for p in ([?]Probe{{{20, 16}, 1}, {{28, 16}, 0}, {{20, 29}, 1}, {{28, 29}, 0}}) {
		uitest.pointer_move(&h, p.at)
		uitest.run(&h, &s, pointer_build)
		testing.expectf(t, s.hovered == p.hovered, "at %v the hovered link is %v, want %v", p.at, s.hovered, p.hovered)
	}
}

// "aaaa" in 18 px keeps "aa" and the ellipsis. A red, underlined, blue, linked
// range over the last three letters shows on the second only. The ellipsis
// stands where the third begins, at x = 22, and takes the label's own look: it
// is white, has no background, no underline, and takes no click. In 4 px only
// the ellipsis is left, cut at the label's right edge, and no range shows.
@(test)
a_truncated_label_shows_only_the_ranges_it_keeps_and_its_ellipsis_takes_the_label_look :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	style := mono(ui.px(18))
	style.h = ui.px(13)
	link := [1]ui.Text_Range{{bytes = {1, 4}, paint = {text_color = RED, background = BLUE, underline = true}, tag = 2}}
	s := Pointer_App{text = "aaaa", ranges = link[:], style = style}
	uitest.run(&h, &s, pointer_build)
	expect_colors(t, glyph_colors(&h), {WHITE, RED, WHITE})
	expect_rects(t, rects_colored(&h, BLUE), {{16, 10, 22, 23}})
	expect_rects(t, rects_colored(&h, RED), {{16, 21, 22, 22}})
	expect_rects(t, rects_colored(&h, WHITE), {})

	images := render_both(t, &h)
	expect_pixel(t, images, 19, 22, BLUE)
	expect_pixel(t, images, 25, 22, WINDOW)
	save_capture(t, images[0], "styled-text-truncated")
	delete_images(images)

	uitest.click_at(&h, {25, 16})
	uitest.run(&h, &s, pointer_build)
	testing.expect_value(t, s.clicks[2], 0)
	uitest.click_at(&h, {19, 16})
	uitest.run(&h, &s, pointer_build)
	testing.expect_value(t, s.clicks[2], 1)

	s.style.w = ui.px(4)
	uitest.run(&h, &s, pointer_build)
	expect_colors(t, glyph_colors(&h), {WHITE})
	for inst in h.last.draw.instances {
		if inst.kind == .Glyph {testing.expect_value(t, h.last.draw.clips[inst.clip], draw.Rect{{10, 10}, {14, 23}})}
	}
	expect_rects(t, rects_colored(&h, BLUE), {})
	uitest.click_at(&h, {12, 16})
	uitest.run(&h, &s, pointer_build)
	testing.expect_value(t, s.clicks[2], 1)
}

// "office" in the Ui font at size 10 shapes "fi" as one glyph, the cluster at
// byte 2, which holds bytes 2 and 3 and spans x = 18.78 to 24.45. A range
// over byte 3 alone starts in no cluster and changes nothing. A range over
// bytes 2 and 3 colors the whole ligature and puts its background under all
// of it, from round(18.78) = 19 to round(24.45) = 24. Neither moves the
// label, which stays 24.91 px wide.
@(test)
a_ligature_takes_the_range_its_first_byte_is_in :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	Case :: struct {
		bytes:  text.Byte_Range,
		colors: [5]draw.Color,
		blue:   [][4]f32,
		pixel:  draw.Color, // at (21, 22), under the ligature and below its baseline
	}
	cases := [?]Case {
		{{3, 4}, {WHITE, WHITE, WHITE, WHITE, WHITE}, {}, WINDOW},
		{{2, 4}, {WHITE, WHITE, RED, WHITE, WHITE}, {{19, 10, 24, 23}}, BLUE},
	}
	for &c in cases {
		ranges := [1]ui.Text_Range{{bytes = c.bytes, paint = {text_color = RED, background = BLUE}}}
		s := Ranges_App{text = "office", ranges = ranges[:], style = {h = ui.px(13), font = .Ui, text_size = 10, text_color = WHITE}}
		uitest.run(&h, &s, ranges_build)
		colors := c.colors
		expect_colors(t, glyph_colors(&h), colors[:])
		expect_rects(t, rects_colored(&h, BLUE), c.blue)
		label, _ := uitest.find(&h, {role = .Label})
		testing.expectf(t, abs(label.rect.max.x - 34.91) < 0.005 && label.rect.min == {10, 10} && label.rect.max.y == 23, "the label spans %v", label.rect)
		images := render_both(t, &h)
		expect_pixel(t, images, 21, 22, c.pixel)
		delete_images(images)
	}
}

// Two Hebrew letters read right to left: aleph, bytes 0 and 1, is drawn at
// the right, and bet, bytes 2 and 3, at its left. Start puts the line at the
// right edge of the 40 px box: bet spans x = 38 to 44 and aleph 44 to 50. Each
// range's background and link follow its letter, not the order the glyphs
// are drawn in.
@(test)
right_to_left_ranges_follow_their_source_bytes :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	style := mono(ui.px(40))
	ranges := [2]ui.Text_Range {
		{bytes = {0, 2}, paint = {background = BLUE}, tag = 1},
		{bytes = {2, 4}, paint = {background = RED}, tag = 2},
	}
	s := Pointer_App{text = "אב", ranges = ranges[:], style = style}
	uitest.run(&h, &s, pointer_build)
	expect_rects(t, rects_colored(&h, BLUE), {{44, 10, 50, 23}})
	expect_rects(t, rects_colored(&h, RED), {{38, 10, 44, 23}})

	uitest.click_at(&h, {47, 16})
	uitest.run(&h, &s, pointer_build)
	testing.expect_value(t, s.clicks, [3]int{0, 1, 0})
	uitest.click_at(&h, {41, 16})
	uitest.run(&h, &s, pointer_build)
	testing.expect_value(t, s.clicks, [3]int{0, 1, 1})
}

Link_App :: struct {
	first_tag:    ui.Text_Tag,
	cover:        bool,
	hovered:      ui.Text_Tag,
	clicks:       [3]int, // per tag
	row_clicks:   int,
	cover_clicks: int,
}

// A clickable row holding "aaaa", whose first letter is the link `first_tag`
// and whose third is the link 2, both blue and underlined. With `cover`, a
// button lies over the first letter.
link_build :: proc(cx: ^ui.Context, s: ^Link_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		if ui.div(cx, {}, id = "row") {
			row := ui.interact(cx)
			ranges := [2]ui.Text_Range {
				{bytes = {0, 1}, paint = {text_color = BLUE, underline = true}, tag = s.first_tag},
				{bytes = {2, 3}, paint = {text_color = BLUE, underline = true}, tag = 2},
			}
			style := mono(ui.px(40))
			style.cursor = .Pointer
			signal := ui.styled_label(cx, "aaaa", ranges[:], style)
			s.hovered = signal.hovered
			if signal.clicked != 0 {s.clicks[signal.clicked] += 1}
			if row.clicked {s.row_clicks += 1}
			if s.cover {
				cover: ui.Signal
				if ui.button(cx, "Cover", &cover, {w = ui.px(6), h = ui.px(13), float = ui.Float_Pin{top = 0, left = 0}}) {}
				if cover.clicked {s.cover_clicks += 1}
			}
		}
	}
}

link_build_raw :: proc(cx: ^ui.Context, user: rawptr) {
	link_build(cx, (^Link_App)(user))
}

// The first letter spans x = 10 to 16 and the third 22 to 28. Only the links
// take the pointer: the hand shows over them, and the row under the label
// takes what lands on its plain letters.
@(test)
a_link_reports_hover_and_clicks_once_when_pressed_and_released_on_it :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s := Link_App{first_tag = 1}
	uitest.run(&h, &s, link_build)

	uitest.pointer_move(&h, {13, 16})
	r := uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.hovered, 1)
	testing.expect_value(t, r.out.cursor, ui.Cursor.Pointer)
	uitest.pointer_move(&h, {19, 16})
	r = uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.hovered, 0)
	testing.expect_value(t, r.out.cursor, ui.Cursor.Arrow)

	uitest.click_at(&h, {13, 16})
	uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.clicks, [3]int{0, 1, 0})
	testing.expect_value(t, s.row_clicks, 0)

	// A plain letter belongs to the row.
	uitest.click_at(&h, {19, 16})
	uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.clicks, [3]int{0, 1, 0})
	testing.expect_value(t, s.row_clicks, 1)

	// A button over the first letter takes the click from the link under it.
	s.cover = true
	uitest.run(&h, &s, link_build)
	uitest.click_at(&h, {13, 16})
	uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.cover_clicks, 1)
	testing.expect_value(t, s.clicks, [3]int{0, 1, 0})
	testing.expect_value(t, s.row_clicks, 1)
}

// A click needs the press and the release on the same link. While the button
// is held on the first link, the third letter, the second link, shows no
// hover, and a release there clicks neither. A press on a plain letter that
// is released on a link clicks no link: the row took the press, and takes the
// click.
@(test)
a_press_released_on_another_link_or_off_any_link_clicks_no_link :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s := Link_App{first_tag = 1}
	uitest.run(&h, &s, link_build)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {13, 16}})
	uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.hovered, 1)
	uitest.send(&h, ui.Pointer_Event{kind = .Move, pos = {25, 16}})
	uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.hovered, 0)
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {25, 16}})
	uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.clicks, [3]int{0, 0, 0})
	testing.expect_value(t, s.row_clicks, 0)

	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {19, 16}})
	uitest.run(&h, &s, link_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {13, 16}})
	uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.clicks, [3]int{0, 0, 0})
	testing.expect_value(t, s.row_clicks, 1)
}

// A label with no row under it: a press on its plain letter lands on nothing,
// and its release on the link clicks nothing.
@(test)
a_press_on_plain_text_released_on_a_link_clicks_nothing :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	style := mono(ui.px(40))
	link := [1]ui.Text_Range{{bytes = {0, 1}, paint = {underline = true}, tag = 1}}
	s := Pointer_App{text = "aaaa", ranges = link[:], style = style}
	uitest.run(&h, &s, pointer_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Down, pos = {19, 16}})
	uitest.run(&h, &s, pointer_build)
	uitest.send(&h, ui.Pointer_Event{kind = .Up, pos = {13, 16}})
	uitest.run(&h, &s, pointer_build)
	testing.expect_value(t, s.clicks, [3]int{0, 0, 0})
	uitest.click_at(&h, {13, 16})
	uitest.run(&h, &s, pointer_build)
	testing.expect_value(t, s.clicks, [3]int{0, 1, 0})
}

// The pointer rests on the first letter while the application gives it the
// tag 2. The label keeps its Id, and still the hovered link becomes 2. The
// frame learns it after its first pass, so its second pass reports it, and it
// asks for the next frame, whose build has seen it from its start.
@(test)
a_link_whose_tag_changes_under_a_resting_pointer_reports_the_new_tag :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s := Link_App{first_tag = 1}
	uitest.run(&h, &s, link_build)
	uitest.pointer_move(&h, {13, 16})
	uitest.run(&h, &s, link_build)
	label, _ := uitest.find(&h, {role = .Label})
	testing.expect_value(t, s.hovered, 1)

	s.first_tag = 2
	r := uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.hovered, 2)
	testing.expect(t, r.next.asap, "the frame asks for one that settles the new link")
	again, _ := uitest.find(&h, {role = .Label})
	testing.expect_value(t, again.id, label.id)
	r = uitest.run(&h, &s, link_build)
	testing.expect_value(t, s.hovered, 2)
	testing.expect(t, !r.next.asap, "settled")
}

Hover_Look_App :: struct {
	hovered: ui.Text_Tag,
}

// Two links in blue; the hovered one is underlined, from what the label
// reported in the pass before.
hover_look_build :: proc(cx: ^ui.Context, s: ^Hover_Look_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		ranges := [2]ui.Text_Range {
			{bytes = {0, 1}, paint = {text_color = BLUE, underline = s.hovered == 1}, tag = 1},
			{bytes = {2, 3}, paint = {text_color = BLUE, underline = s.hovered == 2}, tag = 2},
		}
		style := mono(ui.px(40))
		s.hovered = ui.styled_label(cx, "aaaa", ranges[:], style).hovered
	}
}

// The underline shows under the link the pointer is on in the frame it gets
// there, and the build that draws it is repeatable: the harness's checks find
// nothing.
@(test)
a_hover_look_drawn_from_the_signal_shows_in_the_frame_the_pointer_arrives :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s: Hover_Look_App
	uitest.run(&h, &s, hover_look_build)
	Probe :: struct {
		at:        ui.Logical,
		underline: [][4]f32,
	}
	for p in ([?]Probe{{{13, 16}, {{10, 21, 16, 22}}}, {{25, 16}, {{22, 21, 28, 22}}}, {{19, 16}, {}}}) {
		uitest.pointer_move(&h, p.at)
		r := uitest.run(&h, &s, hover_look_build)
		expect_rects(t, rects_colored(&h, BLUE), p.underline)
		testing.expect(t, !r.next.asap, "the look settled in this frame")
	}
}

Ownership_App :: struct {
	clicked: ui.Text_Tag,
}

// The ranges come from a fresh allocation in each pass, and the build
// overwrites them once the label has them. The label keeps what it was
// given: red text and the link 7.
ownership_build :: proc(cx: ^ui.Context, s: ^Ownership_App) {
	if ui.div(cx, {pad = ui.pad_all(10)}) {
		ranges := make([]ui.Text_Range, 1, context.temp_allocator)
		ranges[0] = {bytes = {0, 4}, paint = {text_color = RED}, tag = 7}
		style := mono(ui.px(40))
		signal := ui.styled_label(cx, "aaaa", ranges, style)
		ranges[0] = {bytes = {0, 4}, paint = {text_color = GREEN}, tag = 9}
		if signal.clicked != 0 {s.clicked = signal.clicked}
	}
}

@(test)
a_label_keeps_a_copy_of_its_ranges :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {100, 50}})
	defer uitest.destroy(&h)
	s: Ownership_App
	uitest.run(&h, &s, ownership_build)
	expect_colors(t, glyph_colors(&h), {RED, RED, RED, RED})
	uitest.click_at(&h, {13, 16})
	uitest.run(&h, &s, ownership_build)
	testing.expect_value(t, s.clicked, 7)
}

Changing_Range_App :: struct {
	passes: int,
}

// A range whose color counts the passes.
changing_range_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Changing_Range_App)(user)
	s.passes += 1
	ranges := [1]ui.Text_Range{{bytes = {0, 1}, paint = {text_color = draw.Color{u8(s.passes), 0, 0, 255}}}}
	ui.styled_label(cx, "aa", ranges[:])
}

// The settle check compares a label's ranges: a range that differs in the
// extra pass is an Unsettled finding about the content.
@(test)
a_range_that_differs_between_passes_is_an_unsettled_finding :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s: Changing_Range_App
	r := ui.frame(&d.cx, {size = {100, 50}, scale = 1}, changing_range_build, &s)
	if !testing.expect_value(t, len(r.findings), 1) {return}
	finding, unsettled := r.findings[0].(ui.Unsettled)
	testing.expect(t, unsettled, "the finding is Unsettled")
	testing.expect_value(t, finding.reason, ui.Unsettled_Reason.Content)
}

// "é" is two bytes, so a range that ends after its first byte splits it.
split_character_build :: proc(cx: ^ui.Context, _: rawptr) {
	ranges := [1]ui.Text_Range{{bytes = {0, 1}, paint = {text_color = RED}}}
	ui.styled_label(cx, "é", ranges[:])
}

// A range must start and end on UTF-8 boundaries: one that does not is a
// mistake in the program, and the label asserts.
@(test)
a_range_that_splits_a_character_asserts :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	testing.expect_assert(t, "ui.styled_label: a range is reversed, ends past its text, or splits a UTF-8 sequence")
	ui.frame(&d.cx, {size = {100, 50}, scale = 1}, split_character_build, nil)
}

// What a debug build panics with when a label or a pass has more ranges than
// it keeps.
TEXT_RANGE_LIMIT_MESSAGE :: "ODGX: text range limit; a styled_label keeps 256 ranges, and a build pass Limits.max_text_ranges"

Two_Labels_App :: struct {
	clicked: ui.Text_Tag,
}

// Two labels "aa", each with a red first letter and a green second one, the
// second label's a link.
two_labels_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^Two_Labels_App)(user)
	if ui.v_flex(cx, {pad = ui.pad_all(10)}) {
		first := [2]ui.Text_Range{{bytes = {0, 1}, paint = {text_color = RED}}, {bytes = {1, 2}, paint = {text_color = GREEN}}}
		ui.styled_label(cx, "aa", first[:], mono())
		second := [2]ui.Text_Range{{bytes = {0, 1}, paint = {text_color = RED}}, {bytes = {1, 2}, paint = {text_color = GREEN}, tag = 5}}
		signal := ui.styled_label(cx, "aa", second[:], mono())
		if signal.clicked != 0 {s.clicked = signal.clicked}
	}
}

// Four ranges fit a pass of four, in every pass: the extra pass of the
// settle check counts again from 0.
@(test)
a_build_pass_keeps_max_text_ranges_and_each_pass_counts_again :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {max_text_ranges = 4})
	defer direct_destroy(&d)
	s: Two_Labels_App
	for frame in 0 ..< 2 {
		r := ui.frame(&d.cx, {time_ns = i64(frame) * 16_000_000, size = {100, 60}, scale = 1}, two_labels_build, &s)
		testing.expect_value(t, r.over_limit, ui.Limits_Hit{})
		testing.expect_value(t, len(r.findings), 0)
		colors: [dynamic]draw.Color
		colors.allocator = context.temp_allocator
		for inst in r.draw.instances {
			if inst.kind == .Glyph {append(&colors, inst.color)}
		}
		expect_colors(t, colors[:], {RED, GREEN, RED, GREEN})
	}
}

// With three ranges to a pass, the second label keeps its first range only:
// its second letter is the label's own white and no link. A release build
// reports the limit and goes on.
@(test)
a_pass_past_max_text_ranges_drops_the_ranges_that_do_not_fit :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {max_text_ranges = 3})
	defer direct_destroy(&d)
	s: Two_Labels_App

	when ODIN_DEBUG {testing.expect_assert(t, TEXT_RANGE_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {size = {100, 60}, scale = 1}, two_labels_build, &s)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Text_Ranges})
	colors: [dynamic]draw.Color
	colors.allocator = context.temp_allocator
	for inst in r.draw.instances {
		if inst.kind == .Glyph {append(&colors, inst.color)}
	}
	expect_colors(t, colors[:], {RED, GREEN, RED, WHITE})

	// The second label's second letter, at (16, 23) to (22, 36), is no link.
	events := [?]ui.Event{ui.Pointer_Event{kind = .Down, pos = {19, 29}}, ui.Pointer_Event{kind = .Up, pos = {19, 29}}}
	for i in 0 ..< len(events) {
		ui.frame(&d.cx, {time_ns = i64(i + 1) * 16_000_000, events = events[i:][:1], size = {100, 60}, scale = 1}, two_labels_build, &s)
	}
	testing.expect_value(t, s.clicked, 0)
}

One_Letter_App :: struct {
	ranges: []ui.Text_Range,
}

one_letter_build :: proc(cx: ^ui.Context, user: rawptr) {
	s := (^One_Letter_App)(user)
	ui.styled_label(cx, "a", s.ranges, mono())
}

// 257 ranges over one letter: 256 green, then one red. A label keeps 256, so
// the red one, which would win, is left out.
@(test)
a_label_keeps_at_most_256_ranges :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	ranges := make([]ui.Text_Range, 257, context.temp_allocator)
	for &r in ranges {r = {bytes = {0, 1}, paint = {text_color = GREEN}}}
	ranges[256].paint.text_color = RED
	s := One_Letter_App{ranges}

	when ODIN_DEBUG {testing.expect_assert(t, TEXT_RANGE_LIMIT_MESSAGE)}
	r := ui.frame(&d.cx, {size = {100, 50}, scale = 1}, one_letter_build, &s)
	testing.expect_value(t, r.over_limit, ui.Limits_Hit{.Text_Ranges})
	for inst in r.draw.instances {
		if inst.kind == .Glyph {testing.expect_value(t, inst.color, GREEN)}
	}
}

// A checking Context, driven by hand, through a hover and a click on a link:
// the settle check builds every settled frame again, and nothing is found.
// Each frame runs with a panic allocator as the default one, so neither the
// frame nor this build takes memory from the heap: ranges, cells, and hit
// boxes all come from the frame arena.
@(test)
a_checking_build_finds_nothing_with_ranges_and_a_hovered_link :: proc(t: ^testing.T) {
	d: Direct
	direct_init(t, &d, {})
	defer direct_destroy(&d)
	s := Link_App{first_tag = 1}
	events := [?]ui.Event {
		ui.Pointer_Event{kind = .Move, pos = {13, 16}},
		ui.Pointer_Event{kind = .Down, pos = {13, 16}},
		ui.Pointer_Event{kind = .Up, pos = {13, 16}},
	}
	for frame in 0 ..= len(events) {
		input := ui.Frame_Input{time_ns = i64(frame) * 16_000_000, size = {100, 50}, scale = 1}
		if frame > 0 {input.events = events[frame - 1:][:1]}
		r: ui.Frame_Result
		{
			context.allocator = mem.panic_allocator()
			r = ui.frame(&d.cx, input, link_build_raw, &s)
		}
		testing.expectf(t, len(r.findings) == 0, "frame %d: %v", frame, r.findings)
		testing.expect_value(t, r.over_limit, ui.Limits_Hit{})
	}
	testing.expect_value(t, s.hovered, 1)
	testing.expect_value(t, s.clicks, [3]int{0, 1, 0})
}

// "█ █" in Mono at size 20: two full blocks 12 px wide with a space between,
// from x = 10 to 46, one line of 26 px from y = 10 to 36. The first block is
// red, and a range over the space and the second block paints them green
// over blue. Both renderers agree, and show red at the first block's middle,
// blue across the whole line box in the space, green at the second block's
// middle, and the window after the label.
@(test)
a_styled_label_renders_its_colors_and_backgrounds :: proc(t: ^testing.T) {
	h: uitest.Harness
	fixtures.init(&h, {size = {60, 46}})
	defer uitest.destroy(&h)
	ranges := [2]ui.Text_Range {
		{bytes = {0, 3}, paint = {text_color = RED}},
		{bytes = {3, 7}, paint = {text_color = GREEN, background = BLUE}},
	}
	s := Ranges_App{text = "█ █", ranges = ranges[:], style = {font = .Mono, text_size = 20, text_color = WHITE}}
	r := uitest.run(&h, &s, ranges_build)
	for i := 0; r.next.asap && i < 8; i += 1 {r = uitest.run(&h, &s, ranges_build)}
	label, _ := uitest.find(&h, {role = .Label})
	testing.expect_value(t, label.rect, ui.Rect{{10, 10}, {46, 36}})
	expect_rects(t, rects_colored(&h, BLUE), {{22, 10, 46, 36}})

	images := render_both(t, &h)
	defer delete_images(images)
	expect_pixel(t, images, 16, 23, RED)
	expect_pixel(t, images, 28, 11, BLUE)
	expect_pixel(t, images, 28, 34, BLUE)
	expect_pixel(t, images, 40, 23, GREEN)
	expect_pixel(t, images, 50, 23, WINDOW)
	save_capture(t, images[0], "styled-text")
}
