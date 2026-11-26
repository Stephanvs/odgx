package gpu_test

import "core:image/png"
import "core:os"
import "core:testing"
import "odgx:draw"
import rects "odgx:examples/rects"
import "odgx:gpu"

// Set by `odin run tools/task -collection:odgx=. -- goldens`: each golden test
// writes its capture over the golden instead of comparing with it.
WRITE_GOLDENS :: #config(ODGX_WRITE_GOLDENS, false)

BACKEND :: "d3d11" when ODIN_OS == .Windows else "metal" when ODIN_OS == .Darwin else "gl"
GOLDEN_DIR :: #directory + "golden/" + BACKEND

// Every channel of every pixel may differ by this much from the golden.
GOLDEN_TOLERANCE :: 2

@(test)
rects_example_matches_its_golden :: proc(t: ^testing.T) {
	list: draw.List
	draw.list_init(&list, 64)
	defer draw.list_destroy(&list)
	rects.scene(&list, {480, 320}, 1)
	img, err := gpu.capture_list(&list, nil)
	testing.expect_value(t, err, gpu.Error.None)
	defer delete(img.pixels)
	if !testing.expect_value(t, [3]int{img.width, img.height, img.channels}, [3]int{480, 320, 4}) {return}
	path := GOLDEN_DIR + "/rects.png"

	when WRITE_GOLDENS {
		// On macOS and Linux a folder that is already there is the error Exist.
		if dir_err := os.make_directory_all(GOLDEN_DIR); dir_err != .Exist {testing.expect_value(t, dir_err, nil)}
		testing.expect_value(t, png.save_to_file(path, &img), nil)
	} else {
		bytes, read_err := os.read_entire_file(path, context.allocator)
		testing.expectf(t, read_err == nil, "cannot read %s: %v", path, read_err)
		if read_err != nil {return}
		defer delete(bytes)
		golden, load_err := png.load_from_bytes(bytes)
		testing.expectf(t, load_err == nil, "cannot decode %s: %v", path, load_err)
		if load_err != nil {return}
		defer png.destroy(golden)
		if !testing.expect_value(t, [3]int{golden.width, golden.height, golden.channels}, [3]int{480, 320, 4}) {return}

		worst, differing := 0, 0
		for i in 0 ..< len(img.pixels) {
			delta := abs(int(img.pixels[i]) - int(golden.pixels[i]))
			worst = max(worst, delta)
			if delta > GOLDEN_TOLERANCE {differing += 1}
		}
		testing.expectf(t, differing == 0, "%d channels differ from %s by more than %d (worst %d)", differing, path, GOLDEN_TOLERANCE, worst)
	}
}
