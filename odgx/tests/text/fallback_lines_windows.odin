package text_test

import "core:log"
import "core:strings"
import "core:testing"
import "trellis:text"

@(test)
a_right_to_left_line_that_fallback_faces_split_wraps_between_its_words :: proc(t: ^testing.T) {
	fs: text.Font_Set
	testing.expect_value(t, text.font_set_load_default(&fs), text.Error.None)
	defer text.font_set_destroy(&fs)
	for path in fs.missing {
		if strings.has_suffix(path, `\segoeui.ttf`) {
			log.infof("skipped: this system has no %s", path)
			return
		}
	}
	shaper := text.shaper_create(&fs)
	defer text.shaper_destroy(&shaper)

	// Segoe UI supplies the letters and Plex the space, so kb_text_shape
	// returns three runs. At 10 px "אבג" is 16.455 px wide (3,370 of Segoe UI's
	// 2,048 units per em) and "דהו", kerned, 14.023 (2,872 units).
	run := text.shape(&shaper, "אבג דהו", .Ui)
	defer text.shaped_run_destroy(&run)
	lines: [dynamic]text.Line
	defer delete(lines)
	text.wrap(&run, 10, 18, &lines)
	expect_lines(t, lines[:], {{3, 7, 0, 7, 16.455}, {0, 3, 7, 13, 14.023}})

	// The line reads right to left: the caret before its first byte is at the
	// right end.
	expect_near(t, text.caret_x(&run, 10, 0), run.width_em * 10)
}
