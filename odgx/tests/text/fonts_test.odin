package text_test

import "core:testing"
import "trellis:text"

// The workbench example's icon font: Lucide, where U+E09A is the `command` icon.
LUCIDE :: #load("../../examples/workbench/icons.ttf")
COMMAND_ICON :: ""

PLEX_REGULAR :: #load("../../text/fonts/IBMPlexSans-Regular.ttf")

// The embedded faces only, so every machine sees the same set.
load_embedded :: proc(t: ^testing.T, fs: ^text.Font_Set) {
	testing.expect_value(t, text.font_set_load_default(fs, system_fallbacks = false), text.Error.None)
}

@(test)
embedded_set_holds_plex_regular_plex_semibold_and_lilex :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)

	testing.expect_value(t, fs.face_count, 3)
	testing.expect_value(t, fs.faces[0].source, "IBMPlexSans-Regular.ttf")
	testing.expect_value(t, fs.faces[1].source, "IBMPlexSans-SemiBold.ttf")
	testing.expect_value(t, fs.faces[2].source, "Lilex-Regular.ttf")
	testing.expect_value(t, fs.stack_len, [text.Font]int{.Ui = 1, .Ui_Semibold = 1, .Mono = 1, .Icons = 0})
	testing.expect_value(t, fs.stacks[.Ui][0], text.Face_Index(0))
	testing.expect_value(t, fs.stacks[.Ui_Semibold][0], text.Face_Index(1))
	testing.expect_value(t, fs.stacks[.Mono][0], text.Face_Index(2))
	testing.expect_value(t, len(fs.missing), 0)
}

@(test)
embedded_faces_report_their_hhea_metrics :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)

	// All three faces share one vertical design: 1000 units per em, 1025 above
	// the baseline, 275 below, no line gap.
	for i in 0 ..< 3 {
		face := fs.faces[i]
		testing.expect_value(t, face.units_per_em, 1000)
		testing.expect_value(t, face.ascent, 1025)
		testing.expect_value(t, face.descent, 275)
		testing.expect_value(t, face.line_gap, 0)
		testing.expect_value(t, face.index, 0)
	}
	testing.expect_value(t, len(fs.faces[0].data), 200_500)
	testing.expect_value(t, len(fs.faces[1].data), 202_632)
	testing.expect_value(t, len(fs.faces[2].data), 194_308)
}

@(test)
an_added_face_goes_in_front_of_its_stack :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)

	testing.expect_value(t, text.font_set_add_face(&fs, .Icons, LUCIDE), text.Error.None)
	testing.expect_value(t, fs.stack_len[.Icons], 1)
	testing.expect_value(t, fs.stacks[.Icons][0], text.Face_Index(3))
	testing.expect_value(t, fs.faces[3].units_per_em, 1000)
	testing.expect_value(t, fs.faces[3].ascent, 1000)
	testing.expect_value(t, fs.faces[3].descent, 0)

	testing.expect_value(t, text.font_set_add_face(&fs, .Mono, PLEX_REGULAR), text.Error.None)
	testing.expect_value(t, fs.stack_len[.Mono], 2)
	testing.expect_value(t, fs.stacks[.Mono][0], text.Face_Index(4))
	testing.expect_value(t, fs.stacks[.Mono][1], text.Face_Index(2))
	testing.expect_value(t, fs.face_count, 5)
}

@(test)
bytes_that_are_not_a_font_are_rejected :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)

	not_a_font := []u8{'n', 'o', 't', ' ', 'a', ' ', 'f', 'o', 'n', 't'}
	testing.expect_value(t, text.font_set_add_face(&fs, .Icons, not_a_font), text.Error.Font_Invalid)
	testing.expect_value(t, fs.face_count, 3)
	testing.expect_value(t, fs.stack_len[.Icons], 0)
}

@(test)
a_full_stack_refuses_another_face :: proc(t: ^testing.T) {
	fs: text.Font_Set
	load_embedded(t, &fs)
	defer text.font_set_destroy(&fs)

	for _ in 0 ..< text.MAX_STACK {
		testing.expect_value(t, text.font_set_add_face(&fs, .Icons, LUCIDE), text.Error.None)
	}
	testing.expect_value(t, text.font_set_add_face(&fs, .Icons, LUCIDE), text.Error.Too_Many_Faces)
	testing.expect_value(t, fs.stack_len[.Icons], 8)
	testing.expect_value(t, fs.face_count, 11)
}
