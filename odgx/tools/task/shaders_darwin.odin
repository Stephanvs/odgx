package task

import "core:fmt"
import "core:os"

// The intermediate file between the two steps of the Metal compiler.
METAL_AIR :: BUILD_DIR + "/ui.air"

// How `xcrun metal` compiles ui.metal. Safe math and no fused multiply-add,
// because the shader evaluates its uv plane and its filter weights in the same
// f32 steps as gpu.reference_render: a sample 0.0002 of a weight step short of
// the next step lands on it when a multiply and an add are fused. macOS 13 is
// the oldest system the library loads on.
@(rodata)
METAL_FLAGS := [?]string{"-std=metal3.0", "-fmetal-math-mode=safe", "-ffp-contract=off", "-mmacosx-version-min=13.0", "-Werror"}

// Compiles ui.metal to AIR and links it into ui.metallib, with the Xcode tools.
compile_metal_shaders :: proc() -> bool {
	compile := make([dynamic]string)
	append(&compile, "xcrun", "-sdk", "macosx", "metal")
	append(&compile, ..METAL_FLAGS[:])
	append(&compile, "-c", METAL_SOURCE, "-o", METAL_AIR)
	steps := [?]Step {
		{"metal", compile[:], BUILD_DIR + "/shaders-metal.txt"},
		{"metallib", []string{"xcrun", "-sdk", "macosx", "metallib", METAL_AIR, "-o", METAL_LIBRARY}, BUILD_DIR + "/shaders-metallib.txt"},
	}
	if run_steps(steps[:], .Print_Log) != .Passed {return false}
	if !os.exists(METAL_LIBRARY) {
		fmt.eprintfln("task: %s was not written", METAL_LIBRARY)
		return false
	}
	return true
}
