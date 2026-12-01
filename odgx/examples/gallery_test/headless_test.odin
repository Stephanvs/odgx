// Package gallery_test exercises the build procedure used by the native example.
package gallery_test

import "core:testing"
import "odgx:draw"
import "odgx:gpu"
import "odgx:text"
import "odgx:ui"
import "odgx:uitest"
import gallery "../gallery"

@(test)
paper_selection_summary_and_confirmed_reset :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings, icon_font = gallery.ICON_FONT})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	uitest.run(&h, &state, gallery.build)
	if !click(t, &h, &state, {role = .Tab, name = "Ink"}) {return}
	if !click(t, &h, &state, {role = .Combobox, name = "Paper stock"}) {return}
	uitest.key(&h, "end")
	uitest.key(&h, "enter")
	uitest.run(&h, &state, gallery.build)
	actions, found := uitest.find(&h, {role = .Button, name = "Proof actions"})
	if !testing.expect(t, found) {return}
	uitest.pointer_move(&h, (actions.rect.min + actions.rect.max) / 2)
	uitest.run(&h, &state, gallery.build)
	uitest.advance(&h, 500)
	uitest.run(&h, &state, gallery.build)
	_, hint := uitest.find(&h, {role = .Tooltip, contains = "Review or reset this specimen"})
	testing.expect(t, hint)
	if !click(t, &h, &state, {role = .Button, name = "Proof actions"}) {return}
	if !click(t, &h, &state, {role = .Menu_Item, name = "Proof summary"}) {return}
	_, buff := uitest.find(&h, {role = .Label, name = "Buff"})
	testing.expect(t, buff)
	if !click(t, &h, &state, {role = .Button, name = "Close summary"}) {return}
	_, closed := uitest.find(&h, {role = .Tab, name = "Summary"})
	testing.expect(t, !closed)
	if !click(t, &h, &state, {role = .Button, name = "Proof actions"}) {return}
	if !click(t, &h, &state, {role = .Menu_Item, name = "Reset specimen…"}) {return}
	_, dialog := uitest.find(&h, {role = .Dialog, name = "Reset specimen?"})
	testing.expect(t, dialog)
	if !click(t, &h, &state, {role = .Button, name = "Reset", within = .Dialog}) {return}
	if !click(t, &h, &state, {role = .Tab, name = "Ink"}) {return}
	_, ivory := uitest.find(&h, {role = .Combobox, name = "Paper stock", contains = "Ivory"})
	testing.expect(t, ivory)
}

@(test)
ink_and_glyph_inspectors_update_the_same_print :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings, icon_font = gallery.ICON_FONT})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	uitest.run(&h, &state, gallery.build)
	if !click(t, &h, &state, {role = .Tab, name = "Ink"}) {return}
	if !click(t, &h, &state, {role = .Option, name = "Burnt sienna"}) {return}
	if !click(t, &h, &state, {role = .Switch, name = "Reverse print"}) {return}
	if !click(t, &h, &state, {role = .Tab, name = "Glyphs"}) {return}
	if !click(t, &h, &state, {role = .List_Item, contains = "Aa"}) {return}
	uitest.key(&h, "end")
	uitest.run(&h, &state, gallery.build)
	if !click(t, &h, &state, {role = .Disclosure, name = "Pair details"}) {return}
	_, codepoints := uitest.find(&h, {role = .Label, name = "U+005A  U+007A"})
	testing.expect(t, codepoints)
	selected, row_visible := uitest.find(&h, {role = .List_Item, contains = "Zz"})
	list, _ := uitest.find(&h, {role = .List})
	if !testing.expect(t, row_visible) {return}
	testing.expect(t, selected.rect.max.y <= list.rect.max.y)
	_, counted := uitest.find(&h, {role = .Group, within = .Tab})
	testing.expect(t, !counted, "no pair is reviewed yet, so the Glyphs tab shows no count")
	if !click(t, &h, &state, {role = .Checkbox, name = "Reviewed"}) {return}
	review, visible := uitest.find(&h, {role = .Progress_Bar, name = "Glyphs reviewed"})
	if !testing.expect(t, visible) {return}
	testing.expect_value(t, review.range_value.max, f32(27))
	testing.expect_value(t, review.range_value.value, f32(1))
	// The Glyphs tab spans 141.03 to 215.18 across and 54 to 96 down. Its count
	// is a 14 px square pinned 3 px under its top edge, at its right edge.
	tab, _ := uitest.find(&h, {role = .Tab, name = "Glyphs"})
	expect_rect(t, tab, {141.03, 54, 215.18, 96})
	badge, pinned := uitest.find(&h, {role = .Group, within = .Tab})
	if !testing.expect(t, pinned) {return}
	testing.expect_value(t, badge.text, "1")
	expect_rect(t, badge, {201.18, 57, 215.18, 71})
	if !click(t, &h, &state, {role = .Tab, name = "Type"}) {return}
	glyph, found := uitest.find(&h, {role = .Label, name = "Zz"})
	if !testing.expect(t, found) {return}
	print, err := gpu.reference_render(uitest.last_draw(&h), nil)
	if !testing.expect_value(t, err, gpu.Error.None) {return}
	defer delete(print.pixels)
	// The paper margin to the left of the display glyph carries the reversed ink.
	pixel := 4 * (int(glyph.rect.min.y) * print.width + int(glyph.rect.min.x) - 4)
	testing.expect_value(t, [3]u8{print.pixels[pixel], print.pixels[pixel+1], print.pixels[pixel+2]}, [3]u8{168, 69, 45})
}

@(private)
click :: proc(t: ^testing.T, h: ^uitest.Harness, state: ^gallery.State, query: uitest.Query) -> bool {
	node, found := uitest.find(h, query)
	if !testing.expect(t, found) {return false}
	uitest.click(h, node)
	uitest.run(h, state, gallery.build)
	return true
}

// `want` is the left, top, right, and bottom edge in logical px.
@(private)
expect_rect :: proc(t: ^testing.T, node: uitest.Node, want: [4]f32, loc := #caller_location) {
	got := [4]f32{node.rect.min.x, node.rect.min.y, node.rect.max.x, node.rect.max.y}
	for edge, i in got {
		if abs(edge - want[i]) > 0.01 {
			testing.expectf(t, false, "%v %q is at %v, want %v", node.role, node.text, got, want, loc = loc)
			return
		}
	}
}

// The chip of a reviewed pair: the innermost box that holds its text. The
// boxes around it hold that text too, and are built before it.
@(private)
pair_chip :: proc(h: ^uitest.Harness, pair: string) -> (chip: uitest.Node, found: bool) {
	holding := uitest.find_all(h, {role = .Group, contains = pair})
	if len(holding) == 0 {return}
	return holding[len(holding) - 1], true
}

// The Glyphs panel is 198 px wide, from x = 24 to 222, and ends at y = 596
// with the Pair details row, which is 32 px tall. The row of reviewed pairs
// ends 14 px above that row, at y = 550. A chip is 20 px tall and 26.4 wide:
// two letters of 7.2 px and 6 px of padding on either side. With 4 px between
// them, six chips are 178.4 px and a seventh would make 208.8, so it starts a
// second line, 4 px under the first.
@(test)
the_chips_of_the_reviewed_pairs_wrap_at_the_width_of_their_panel :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings, icon_font = gallery.ICON_FONT})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	// The pairs Aa to Ff. The selected pair, Ag, is not reviewed yet.
	for row in 1 ..= 6 {state.reviewed[row] = true}
	uitest.run(&h, &state, gallery.build)
	if !click(t, &h, &state, {role = .Tab, name = "Glyphs"}) {return}

	chips, shown := uitest.find(&h, {role = .Group, name = "Reviewed pairs"})
	if !testing.expect(t, shown) {return}
	expect_rect(t, chips, {24, 530, 222, 550})
	first, _ := pair_chip(&h, "Aa")
	expect_rect(t, first, {24, 530, 50.4, 550})
	last, _ := pair_chip(&h, "Ff")
	expect_rect(t, last, {176, 530, 202.4, 550})

	// Ag becomes the first chip, and Ff the seventh.
	if !click(t, &h, &state, {role = .Checkbox, name = "Reviewed"}) {return}
	chips, _ = uitest.find(&h, {role = .Group, name = "Reviewed pairs"})
	expect_rect(t, chips, {24, 506, 222, 550})
	first, _ = pair_chip(&h, "Aa")
	expect_rect(t, first, {54.4, 506, 80.8, 526})
	last, _ = pair_chip(&h, "Ff")
	expect_rect(t, last, {24, 530, 50.4, 550})
}

// The track and the knob of the Reverse print switch as a frame drew them, in
// target px. On the Ink page the track is the only rectangle of 32 by 18 and
// the knob the only one of 12 by 12.
@(private)
switch_parts :: proc(t: ^testing.T, r: ui.Frame_Result, loc := #caller_location) -> (track, knob: draw.Instance) {
	tracks, knobs := 0, 0
	for inst in r.draw.instances {
		if inst.kind != .Rect {continue}
		size := [2]f32{inst.rect[2] - inst.rect[0], inst.rect[3] - inst.rect[1]}
		if size == {32, 18} {
			track = inst
			tracks += 1
		}
		if size == {12, 12} {
			knob = inst
			knobs += 1
		}
	}
	testing.expect_value(t, [2]int{tracks, knobs}, [2]int{1, 1}, loc = loc)
	return
}

// The Reverse print switch slides. Its track is 32 by 18 with its corner at
// (27, 432). Its knob is 12 by 12 and rests 3 px inside the track's left edge
// while the switch is off, at x = 30, and 14 px further while it is on, at
// x = 44. The slide takes 120 ms and slows into its place, and the track goes
// from MUTED to FERN with it.
//
// The harness clock moves 10 ms per frame, and a click is a frame for the
// press and one for the release. So the first frame runs at 0 ms, the click on
// the Ink tab takes the frames at 10 and 20 ms, and the click on the switch
// those at 30 and 40 ms: the slide begins at 40 ms. At 100 ms half of its
// time has passed, which is 1 - 0.5^3 = 0.875 of the way. The knob is 12.25 px
// along, drawn from the whole pixel 42, and the track is 0.875 of the way from
// MUTED to FERN. At 160 ms the slide is over, and the window is idle again.
@(test)
the_reverse_print_switch_slides_and_then_asks_for_no_frame :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings, icon_font = gallery.ICON_FONT, frame_ms = 10})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	uitest.run(&h, &state, gallery.build)
	ink, tab_found := uitest.find(&h, {role = .Tab, name = "Ink"})
	if !testing.expect(t, tab_found) {return}
	uitest.click(&h, ink)
	r := uitest.run(&h, &state, gallery.build)
	track, knob := switch_parts(t, r)
	testing.expect_value(t, track.rect, [4]f32{27, 432, 59, 450})
	testing.expect_value(t, track.color, draw.Color{85, 102, 89, 255}) // MUTED
	testing.expect_value(t, knob.rect, [4]f32{30, 435, 42, 447})
	testing.expect_value(t, r.next, ui.Next_Frame{})

	// The frame of the click shows the switch where it was, and asks for the
	// next one.
	reverse, switch_found := uitest.find(&h, {role = .Switch, name = "Reverse print"})
	if !testing.expect(t, switch_found) {return}
	uitest.click(&h, reverse)
	r = uitest.run(&h, &state, gallery.build)
	testing.expect(t, state.reverse)
	track, knob = switch_parts(t, r)
	testing.expect_value(t, track.color, draw.Color{85, 102, 89, 255})
	testing.expect_value(t, knob.rect, [4]f32{30, 435, 42, 447})
	testing.expect_value(t, r.next, ui.Next_Frame{asap = true})

	uitest.advance(&h, 50) // the next frame runs at 100 ms
	r = uitest.run(&h, &state, gallery.build)
	track, knob = switch_parts(t, r)
	testing.expect_value(t, track.rect, [4]f32{27, 432, 59, 450})
	testing.expect_value(t, track.color, draw.Color{49, 103, 75, 255})
	testing.expect_value(t, knob.rect, [4]f32{42, 435, 54, 447})
	testing.expect_value(t, r.next, ui.Next_Frame{asap = true})

	uitest.advance(&h, 50) // the next frame runs at 160 ms
	r = uitest.run(&h, &state, gallery.build)
	track, knob = switch_parts(t, r)
	testing.expect_value(t, track.color, draw.Color{44, 103, 73, 255}) // FERN
	testing.expect_value(t, knob.rect, [4]f32{44, 435, 56, 447})
	testing.expect_value(t, r.next, ui.Next_Frame{})

	r = uitest.run(&h, &state, gallery.build)
	testing.expect_value(t, r.next, ui.Next_Frame{})
	testing.expect(t, !r.present, "a switch at rest draws the same frame again")
}

// The pixel at (x, y) of the last frame as the reference renderer draws it.
@(private)
proof_pixel :: proc(t: ^testing.T, h: ^uitest.Harness, x, y: int, loc := #caller_location) -> [3]u8 {
	print, err := gpu.reference_render(uitest.last_draw(h), nil)
	defer delete(print.pixels)
	if !testing.expect_value(t, err, gpu.Error.None, loc = loc) {return {}}
	at := 4 * (y * print.width + x)
	return {print.pixels[at], print.pixels[at + 1], print.pixels[at + 2]}
}

// The press mark heads the proof, 16 px square, and prints in the proof's
// ink. It is drawn from its level of 16 texels, one texel to a pixel, so the
// pixel one right of its corner and seven down, inside its ring, is the ink
// itself, and its corner, outside the ring, is the paper.
@(test)
the_press_mark_prints_in_the_ink_of_the_proof :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings, icon_font = gallery.ICON_FONT})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	testing.expect_value(t, gallery.load_press_mark(&state, &h.text_system), text.Picture_Error.None)
	r := uitest.run(&h, &state, gallery.build)
	mark, found := uitest.find(&h, {role = .Image, name = "Press mark"})
	if !testing.expect(t, found) {return}
	expect_rect(t, mark, {278, 149.1, 294, 165.1})
	testing.expect_value(t, r.next, ui.Next_Frame{})
	testing.expect_value(t, proof_pixel(t, &h, 279, 156), [3]u8{44, 103, 73}) // FERN
	testing.expect_value(t, proof_pixel(t, &h, 278, 149), [3]u8{249, 247, 237}) // PAPER

	if !click(t, &h, &state, {role = .Tab, name = "Ink"}) {return}
	if !click(t, &h, &state, {role = .Option, name = "Burnt sienna"}) {return}
	testing.expect_value(t, proof_pixel(t, &h, 279, 156), [3]u8{168, 69, 45}) // RUST
	r = uitest.run(&h, &state, gallery.build)
	testing.expect(t, !r.present, "a proof at rest draws the same frame again")
}

@(test)
type_controls_change_the_proof :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	uitest.run(&h, &state, gallery.build)
	if !click(t, &h, &state, {role = .Radio, name = "Mono"}) {return}
	_, mono := uitest.find(&h, {role = .Label, name = "Lilex"})
	testing.expect(t, mono)
	if !click(t, &h, &state, {role = .Slider, name = "Title size"}) {return}
	uitest.key(&h, "end")
	uitest.run(&h, &state, gallery.build)
	_, largest := uitest.find(&h, {role = .Label, name = "60 px"})
	testing.expect(t, largest)
	if !click(t, &h, &state, {role = .Checkbox, name = "Character set"}) {return}
	_, alphabet := uitest.find(&h, {role = .Label, name = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"})
	testing.expect(t, !alphabet)
}

@(test)
apply_changes_the_print_proof_and_disables_until_the_next_edit :: proc(t: ^testing.T) {
	settings := gallery.theme()
	h: uitest.Harness
	uitest.init(&h, {size = {920, 620}, theme = &settings})
	defer uitest.destroy(&h)
	state: gallery.State
	gallery.init(&state)
	uitest.run(&h, &state, gallery.build)
	field, found := uitest.find(&h, {role = .Text_Field, name = "Specimen title"})
	if !testing.expect(t, found) {return}
	button, present := uitest.find(&h, {role = .Button, name = "Apply title"})
	if !testing.expect(t, present) {return}
	testing.expect(t, button.disabled)
	uitest.click(&h, field)
	uitest.key(&h, "mod-a")
	uitest.type_text(&h, "Night garden")
	uitest.run(&h, &state, gallery.build)
	_, previous := uitest.find(&h, {role = .Label, name = "Fern & Field"})
	testing.expect(t, previous)
	button, _ = uitest.find(&h, {role = .Button, name = "Apply title"})
	testing.expect(t, !button.disabled)
	uitest.click(&h, button)
	uitest.run(&h, &state, gallery.build)
	// One copy is inside the editor, the other is on the proof.
	testing.expect_value(t, len(uitest.find_all(&h, {role = .Label, name = "Night garden"})), 2)
	applied, _ := uitest.find(&h, {role = .Button, name = "Apply title"})
	testing.expect(t, applied.disabled)
	testing.expect_value(t, applied.id, button.id)
}
