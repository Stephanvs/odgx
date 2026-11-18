package task

import "core:image"
import "core:image/png"
import "core:os"
import "core:sync"
import "core:testing"

// Two RGBA pixels, a copy whose second pixel's green is 3 higher, and a
// single pixel.
@(test)
compare_fails_above_the_tolerance_and_on_a_size_mismatch :: proc(t: ^testing.T) {
	sync.guard(&working_directory_lock)
	root :: BUILD_DIR + "/compare-test"
	testing.expect_value(t, os.make_directory_all(root), nil)
	write :: proc(t: ^testing.T, path: string, width: int, texels: []u8) {
		img := image.Image {
			width    = width,
			height   = 1,
			channels = 4,
			depth    = 8,
		}
		append(&img.pixels, ..texels)
		defer delete(img.pixels)
		testing.expect_value(t, png.save_to_file(path, &img), nil)
	}
	write(t, root + "/a.png", 2, {10, 20, 30, 255, 40, 50, 60, 255})
	write(t, root + "/b.png", 2, {10, 20, 30, 255, 40, 53, 60, 255})
	write(t, root + "/one.png", 1, {10, 20, 30, 255})

	testing.expect_value(t, compare({root + "/a.png", root + "/a.png"}), Outcome.Passed)
	testing.expect_value(t, compare({root + "/a.png", root + "/b.png"}), Outcome.Failed)
	testing.expect_value(t, compare({root + "/a.png", root + "/b.png", "3"}), Outcome.Passed)
	testing.expect_value(t, compare({root + "/a.png", root + "/one.png", "255"}), Outcome.Failed)
	testing.expect_value(t, compare({root + "/a.png", root + "/b.png", "two"}), Outcome.Usage)
}
