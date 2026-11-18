package task

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

// A log that names two files whose missing-library panics stopped a check: a
// scratch file outside the Odin root that also holds a real compile guard, and
// vendor/miniaudio/common.odin, whose first #panic is about shared linking.
@(test)
the_overlay_blanks_only_missing_library_panics_in_vendor_files :: proc(t: ^testing.T) {
	sync.guard(&working_directory_lock)
	root :: BUILD_DIR + "/overlay-test"
	testing.expect_value(t, os.make_directory_all(root), nil)
	guard := root + "/guard.odin"
	guard_text := "package guard\n\n#panic(\"" + MISSING_LIBRARY_PANIC + " guard library\")\n#panic(\"Unsupported ABI: a real compile guard\")\n"
	testing.expect_value(t, os.write_entire_file(guard, transmute([]u8)guard_text), nil)
	vendor, _ := strings.replace_all(ODIN_ROOT + "vendor/miniaudio/common.odin", "\\", "/")
	log_path := root + "/log.txt"
	log := fmt.tprintf(
		"%s(3:1) Error: Compile time panic: %s guard library\n%s(27:3) Error: Compile time panic: %s miniaudio library\n",
		guard,
		MISSING_LIBRARY_PANIC,
		vendor,
		MISSING_LIBRARY_PANIC,
	)
	testing.expect_value(t, os.write_entire_file(log_path, transmute([]u8)log), nil)

	overlay: Overlay
	testing.expect(t, grow_overlay(&overlay, root + "/overlay.json", {name = "overlay-test", log_path = log_path}))
	testing.expectf(t, guard not_in overlay.replace, "the overlay replaced %s, which is outside the Odin root's vendor directory", guard)
	testing.expect_value(t, len(overlay.replace), 1)

	source, source_err := os.read_entire_file(vendor, context.allocator)
	testing.expect_value(t, source_err, nil)
	copied, copied_err := os.read_entire_file(overlay.replace[vendor], context.allocator)
	testing.expect_value(t, copied_err, nil)
	source_lines := strings.split(string(source), "\n")
	copied_lines := strings.split(string(copied), "\n")
	testing.expect_value(t, len(copied_lines), len(source_lines))
	if len(copied_lines) != len(source_lines) {return}
	for line, i in source_lines {
		blank := strings.contains(line, "#panic(") && strings.contains(line, MISSING_LIBRARY_PANIC)
		testing.expectf(t, copied_lines[i] == ("" if blank else line), "line %d of the copy is %q, from %q", i + 1, copied_lines[i], line)
	}
}
