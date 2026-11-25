// Run from odgx/:  odin test tools/task -collection:odgx=. -out:build/test-task.exe
package task

import "core:fmt"
import "core:os"
import "core:sync"
import "core:testing"

// Held by every test that depends on the working directory, because this one
// changes it for the whole process while the others run on other threads.
working_directory_lock: sync.Mutex

// Copies every shader source, its record, and the files compiled from it under
// build/, then runs the check `check` runs from that copy: once as checked in,
// once with the pixel shader's blob replaced by the vertex shader's.
@(test)
shader_check_fails_when_a_blob_differs_from_its_record :: proc(t: ^testing.T) {
	sync.guard(&working_directory_lock)
	root :: BUILD_DIR + "/shader-hash-test"
	testing.expect_value(t, make_directory_all(root + "/gpu/shaders"), nil)
	for set in SHADER_SETS {
		for path in ([]string{set.source, set.hash}) {copy_into(t, root, path)}
		for path in set.compiled {copy_into(t, root, path)}
	}
	odgx, cwd_err := os.get_working_directory(context.allocator)
	testing.expect_value(t, cwd_err, nil)
	testing.expect_value(t, os.change_directory(root), nil)
	defer testing.expect_value(t, os.change_directory(odgx), nil)

	testing.expect(t, check_shader_hash(), "the check failed on unchanged copies of the shader files")
	vertex, _ := os.read_entire_file(SHADER_STAGES[0].output, context.allocator)
	testing.expect_value(t, os.write_entire_file(SHADER_STAGES[1].output, vertex), nil)
	testing.expect(t, !check_shader_hash(), "the check passed with ui_ps.dxbc replaced by a copy of ui_vs.dxbc")
}

copy_into :: proc(t: ^testing.T, root, path: string, loc := #caller_location) {
	data, read_err := os.read_entire_file(path, context.allocator)
	testing.expect_value(t, read_err, nil, loc = loc)
	testing.expect_value(t, os.write_entire_file(fmt.tprintf("%s/%s", root, path), data), nil, loc = loc)
}
