// Tests of text drawn by the GPU backend: the specimen of examples/text against
// its goldens at four scales, probes of exact colors and of ink bounds, and the
// atlas uploads of a repeated frame. Everything renders on the software
// adapter with the embedded fonts only, so the pictures depend on this
// repository and not on the fonts a machine has installed.
package text_render_test

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:testing"
import specimen "odgx:examples/text"
import "odgx:text"

// Set by -define:ODGX_WRITE_GOLDENS=true: each golden test writes its capture
// over the golden instead of comparing with it.
WRITE_GOLDENS :: #config(ODGX_WRITE_GOLDENS, false)

BACKEND :: "d3d11" when ODIN_OS == .Windows else "metal" when ODIN_OS == .Darwin else "gl"
GOLDEN_DIR :: #directory + "golden/" + BACKEND

// Every channel of every pixel may differ by this much from the golden.
GOLDEN_TOLERANCE :: 2

@(test)
specimen_matches_its_golden_at_100_percent :: proc(t: ^testing.T) {
	expect_specimen_golden(t, 1, "specimen-100.png", {640, 440})
}

@(test)
specimen_matches_its_golden_at_125_percent :: proc(t: ^testing.T) {
	expect_specimen_golden(t, 1.25, "specimen-125.png", {800, 550})
}

@(test)
specimen_matches_its_golden_at_150_percent :: proc(t: ^testing.T) {
	expect_specimen_golden(t, 1.5, "specimen-150.png", {960, 660})
}

@(test)
specimen_matches_its_golden_at_200_percent :: proc(t: ^testing.T) {
	expect_specimen_golden(t, 2, "specimen-200.png", {1280, 880})
}

// The embedded faces and the icon font, as the specimen loads them, without
// the OS fallback faces.
load_fonts :: proc(t: ^testing.T, fonts: ^text.Font_Set, loc := #caller_location) {
	testing.expect_value(t, specimen.load_fonts(fonts, false), text.Error.None, loc = loc)
}

expect_specimen_golden :: proc(t: ^testing.T, scale: f32, name: string, size: [2]int) {
	fonts: text.Font_Set
	load_fonts(t, &fonts)
	defer text.font_set_destroy(&fonts)
	img, message := specimen.render_offscreen(&fonts, scale, false, .Software)
	testing.expectf(t, message == "", "render_offscreen: %s", message)
	if message != "" {return}
	defer delete(img.pixels)
	testing.expect_value(t, [3]int{img.width, img.height, img.channels}, [3]int{size.x, size.y, 4})
	path := fmt.tprintf("%s/%s", GOLDEN_DIR, name)

	when WRITE_GOLDENS {
		// On macOS and Linux a folder that is already there is the error Exist.
		if dir_err := os.make_directory_all(GOLDEN_DIR); dir_err != .Exist {testing.expect_value(t, dir_err, nil)}
		testing.expect_value(t, png.save_to_file(path, &img), nil)
	} else {
		golden, ok := load_png(t, path)
		if !ok {return}
		defer png.destroy(golden)
		testing.expect_value(t, [3]int{golden.width, golden.height, golden.channels}, [3]int{size.x, size.y, 4})
		same_size := [3]int{img.width, img.height, img.channels} == [3]int{golden.width, golden.height, golden.channels}
		if !testing.expectf(t, same_size, "the capture is %dx%dx%d and %s is %dx%dx%d", img.width, img.height, img.channels, path, golden.width, golden.height, golden.channels) {return}
		worst, differing := 0, 0
		for i in 0 ..< len(img.pixels) {
			delta := abs(int(img.pixels[i]) - int(golden.pixels[i]))
			worst = max(worst, delta)
			if delta > GOLDEN_TOLERANCE {differing += 1}
		}
		testing.expectf(t, differing == 0, "%d channels differ from %s by more than %d (worst %d)", differing, path, GOLDEN_TOLERANCE, worst)
	}
}

load_png :: proc(t: ^testing.T, path: string) -> (img: ^image.Image, ok: bool) {
	bytes, read_err := os.read_entire_file(path, context.allocator)
	testing.expectf(t, read_err == nil, "cannot read %s: %v", path, read_err)
	if read_err != nil {return nil, false}
	defer delete(bytes)
	decoded, load_err := png.load_from_bytes(bytes)
	testing.expectf(t, load_err == nil, "cannot decode %s: %v", path, load_err)
	return decoded, load_err == nil
}
