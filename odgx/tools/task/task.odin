// Run from trellis/:  odin run tools/task -collection:trellis=. -- <command>
//
// The task runner. It type-checks, tests, and builds the Trellis tree with one
// command that works the same on every OS. It owns which packages a command
// covers and how each compiler run is invoked. Every file it writes, logs and
// executables alike, goes under build/.
package task

import "core:encoding/json"
import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:slice"
import "core:strings"

BUILD_DIR :: "build"
EXE :: ".exe" when ODIN_OS == .Windows else ""

// The Direct3D shader source, the file that records the hash of that source and
// of each DXBC compiled from it, and one row per compiled entry point.
SHADER_SOURCE :: "gpu/shaders/ui.hlsl"
SHADER_HASH :: "gpu/shaders/ui.hash"

Shader_Stage :: struct {
	entry:   cstring,
	profile: cstring,
	output:  string,
}

@(rodata)
SHADER_STAGES := [?]Shader_Stage{{"vs_main", "vs_5_0", "gpu/shaders/ui_vs.dxbc"}, {"ps_main", "ps_5_0", "gpu/shaders/ui_ps.dxbc"}}

// The targets `check` type-checks. Checking does not link, so all of them work
// from any machine.
@(rodata)
CHECK_TARGETS := [?]string{"windows_amd64", "darwin_arm64", "linux_amd64"}

// A vendor package whose compiled library is missing for the target stops the
// check with a compile-time panic that says this, although checking never
// links. The Odin release for Windows ships no Linux libraries.
MISSING_LIBRARY_PANIC :: "Could not find the compiled"

// Where `check` writes the vendor files it checks without their panics, and
// the overlay of each target that needed them.
OVERLAY_DIR :: BUILD_DIR + "/overlay"

// How many times `check` reruns one target with a grown overlay.
OVERLAY_ROUNDS :: 8

// The JSON `odin check -overlay:` reads. The compiler reads each key's file
// from the path the key maps to.
Overlay :: struct {
	replace: map[string]string `json:"Replace"`,
}

// The tool's exit code.
Outcome :: enum {
	Passed = 0,
	Failed = 1,
	Usage  = 2,
}

// One compiler run. Its stdout and stderr both go to `log_path`.
Step :: struct {
	name:     string,
	command:  []string,
	log_path: string,
}

// Runs one step. The note, empty or starting with spaces, ends the step's
// summary line.
Runner :: proc(step: Step) -> (passed: bool, note: string)

// What a failing step shows besides its summary line.
On_Failure :: enum {
	Name_Log,
	Print_Log,
}

// One row of the command table, which drives both dispatch and the usage text.
Command :: struct {
	name:    string,
	params:  string, // empty when the command takes no arguments
	summary: string,
	run:     proc(names: []string) -> Outcome,
}

@(rodata)
COMMANDS := [?]Command {
	{"check", "", "type-check every package for windows_amd64, darwin_arm64, and linux_amd64", check},
	{"test", "[name...]", "run the packages under tests/ and examples/*_test, or only the named ones", test},
	{"examples", "", "build every example into build/ with -debug", examples},
	{"shaders", "", "compile gpu/shaders/ui.hlsl to DXBC and record the hash of each (Windows only)", shaders},
	{"goldens", "", "rewrite the golden images under tests/gpu/golden/ from this machine", goldens},
}

main :: proc() {
	outcome := Outcome.Usage
	if len(os.args) >= 2 {
		for command in COMMANDS {
			if command.name == os.args[1] && (command.params != "" || len(os.args) == 2) {
				outcome = command.run(os.args[2:])
				break
			}
		}
	}
	if outcome == .Usage {
		fmt.eprintln("usage: odin run tools/task -collection:trellis=. -- <command>")
		fmt.eprintln()
		for command in COMMANDS {
			fmt.eprintfln("  %-9s %-10s %s", command.name, command.params, command.summary)
		}
	}
	os.exit(int(outcome))
}

check :: proc(_: []string) -> Outcome {
	dirs, err := package_dirs()
	if err != nil {
		fmt.eprintfln("task: cannot list the packages: %v", err)
		return .Failed
	}
	steps: [len(CHECK_TARGETS)]Step
	for target, i in CHECK_TARGETS {
		command := make([dynamic]string)
		append(&command, "odin", "check")
		append(&command, ..dirs)
		append(&command, "-workspace", "-no-entry-point", "-collection:trellis=.", "-vet", "-strict-style")
		append(&command, fmt.aprintf("-target:%s", target))
		steps[i] = {target, command[:], fmt.aprintf("%s/check-%s.txt", BUILD_DIR, target)}
	}
	shaders_current := check_shader_hash()
	outcome := run_steps(steps[:], .Print_Log, check_target)
	return outcome if shaders_current else .Failed
}

// Checks one target. While the check fails on missing vendor libraries, it
// checks again with the files whose panics said so read through an overlay.
// Any other error, or a panic left after the last round, fails the target.
check_target :: proc(step: Step) -> (passed: bool, note: string) {
	overlay: Overlay
	overlay_path := fmt.aprintf("%s/%s.json", OVERLAY_DIR, step.name)
	overlaid := step
	overlaid.command = slice.concatenate([][]string{step.command, {fmt.aprintf("-overlay:%s", overlay_path)}})
	for round in 0 ..= OVERLAY_ROUNDS {
		passed, _ = run_step(step if len(overlay.replace) == 0 else overlaid)
		if passed || round == OVERLAY_ROUNDS || !grow_overlay(&overlay, overlay_path, step) {break}
	}
	if passed && len(overlay.replace) > 0 {
		note = fmt.aprintf("  (%d vendor libraries missing, checked without them)", len(overlay.replace))
	}
	return passed, note
}

// Adds each file that a missing-library panic in the step's log names and the
// overlay lacks, as a copy under OVERLAY_DIR whose `#panic(` lines are blank,
// then writes the overlay to `overlay_path`. False when nothing was added.
grow_overlay :: proc(overlay: ^Overlay, overlay_path: string, step: Step) -> (grew: bool) {
	log, read_err := os.read_entire_file(step.log_path, context.allocator)
	if read_err != nil {
		fmt.eprintfln("task: cannot read %s: %v", step.log_path, read_err)
		return false
	}
	if err := os.make_directory_all(OVERLAY_DIR); err != nil {
		fmt.eprintfln("task: cannot create %s/: %v", OVERLAY_DIR, err)
		return false
	}
	log_text := string(log)
	for line in strings.split_lines_iterator(&log_text) {
		// A panic reads `<path>(<line>:<column>) Error: Compile time panic: <message>`.
		at := strings.index(line, ") Error: Compile time panic: ")
		if at < 0 || !strings.contains(line[at:], MISSING_LIBRARY_PANIC) {continue}
		source := line[:max(strings.last_index_byte(line[:at], '('), 0)]
		if source == "" || source in overlay.replace || !in_odin_vendor(source) {continue}

		text, source_err := os.read_entire_file(source, context.allocator)
		if source_err != nil {
			fmt.eprintfln("task: cannot read %s: %v", source, source_err)
			return false
		}
		lines := strings.split(string(text), "\n")
		for &source_line in lines {
			if strings.contains(source_line, "#panic(") && strings.contains(source_line, MISSING_LIBRARY_PANIC) {source_line = ""}
		}
		copy_path := fmt.aprintf("%s/%s-%d-%s", OVERLAY_DIR, step.name, len(overlay.replace), os.base(source))
		if err := os.write_entire_file(copy_path, transmute([]u8)strings.join(lines, "\n")); err != nil {
			fmt.eprintfln("task: cannot write %s: %v", copy_path, err)
			return false
		}
		absolute, absolute_err := os.get_absolute_path(copy_path, context.allocator)
		if absolute_err != nil {
			fmt.eprintfln("task: cannot resolve %s: %v", copy_path, absolute_err)
			return false
		}
		overlay.replace[source] = absolute
		grew = true
	}
	if !grew {return false}
	data, marshal_err := json.marshal(overlay^, {sort_maps_by_key = true})
	if marshal_err != nil {
		fmt.eprintfln("task: cannot encode %s: %v", overlay_path, marshal_err)
		return false
	}
	if err := os.write_entire_file(overlay_path, data); err != nil {
		fmt.eprintfln("task: cannot write %s: %v", overlay_path, err)
		return false
	}
	return true
}

// True when `path` lies under the vendor directory of the Odin root. Only those
// files ship the missing-library panics the overlay may blank. Windows paths
// compare without case, and either slash.
in_odin_vendor :: proc(path: string) -> bool {
	normal :: proc(path: string) -> string {
		forward, _ := strings.replace_all(path, "\\", "/")
		return strings.to_lower(forward) if ODIN_OS == .Windows else forward
	}
	return strings.has_prefix(normal(path), normal(ODIN_ROOT + "vendor/"))
}

// Fails when ui.hlsl or either DXBC no longer matches what `shaders` recorded.
check_shader_hash :: proc() -> bool {
	recorded, read_err := os.read_entire_file(SHADER_HASH, context.allocator)
	current, record_ok := shader_record()
	recorded_text, _ := strings.remove_all(string(recorded), "\r")
	if read_err != nil || !record_ok || recorded_text != current {
		fmt.printfln("FAIL  %-16s %s or its DXBC changed since %s was written: run `-- shaders` and commit the result", "shaders", SHADER_SOURCE, SHADER_HASH)
		return false
	}
	fmt.printfln("pass  %-16s %s", "shaders", SHADER_HASH)
	return true
}

// What SHADER_HASH holds: one line per file, the XXH3-64 of the source and then
// of each stage's DXBC. Carriage returns are removed from the source first, so a
// checkout's line endings do not change its hash.
shader_record :: proc() -> (record: string, ok: bool) {
	paths: [1 + len(SHADER_STAGES)]string = {0 = SHADER_SOURCE}
	for stage, i in SHADER_STAGES {paths[1 + i] = stage.output}
	builder := strings.builder_make()
	for path in paths {
		data, err := os.read_entire_file(path, context.allocator)
		if err != nil {return "", false}
		if path == SHADER_SOURCE {
			text, _ := strings.remove_all(string(data), "\r")
			data = transmute([]u8)text
		}
		fmt.sbprintfln(&builder, "xxh3-64 %016x  %s", xxhash.XXH3_64_default(data), path)
	}
	return strings.to_string(builder), true
}

shaders :: proc(_: []string) -> Outcome {
	when ODIN_OS != .Windows {
		fmt.eprintln("task: shaders calls d3dcompiler_47.dll, so it runs only on Windows")
		return .Failed
	} else {
		source, read_err := os.read_entire_file(SHADER_SOURCE, context.allocator)
		if read_err != nil {
			fmt.eprintfln("task: cannot read %s: %v", SHADER_SOURCE, read_err)
			return .Failed
		}
		for stage in SHADER_STAGES {
			code, message, ok := compile_hlsl(source, "ui.hlsl", stage.entry, stage.profile)
			if !ok {
				fmt.printfln("FAIL  %-16s %s", stage.entry, SHADER_SOURCE)
				fmt.print(message)
				return .Failed
			}
			if err := os.write_entire_file(stage.output, code); err != nil {
				fmt.eprintfln("task: cannot write %s: %v", stage.output, err)
				return .Failed
			}
			fmt.printfln("pass  %-16s %s", stage.entry, stage.output)
		}
		record, record_ok := shader_record()
		if !record_ok {
			fmt.eprintfln("task: cannot read the shader files back to hash them")
			return .Failed
		}
		if err := os.write_entire_file(SHADER_HASH, transmute([]u8)record); err != nil {
			fmt.eprintfln("task: cannot write %s: %v", SHADER_HASH, err)
			return .Failed
		}
		fmt.printfln("pass  %-16s %s", "hash", SHADER_HASH)
		return .Passed
	}
}

// Runs the gpu tests with TRELLIS_WRITE_GOLDENS set, which makes each golden
// test write its capture instead of comparing with it.
goldens :: proc(_: []string) -> Outcome {
	out := fmt.aprintf("-out:%s/goldens%s", BUILD_DIR, EXE)
	command := slice.clone([]string{"odin", "test", "tests/gpu", "-collection:trellis=.", "-vet", "-strict-style", "-define:TRELLIS_WRITE_GOLDENS=true", out})
	return run_steps({{"goldens", command, fmt.aprintf("%s/goldens.txt", BUILD_DIR)}}, .Print_Log)
}

test :: proc(names: []string) -> Outcome {
	tests, tests_err := subdirectories("tests")
	examples, examples_err := subdirectories("examples")
	if err := tests_err if tests_err != nil else examples_err; err != nil {
		fmt.eprintfln("task: cannot list the test packages: %v", err)
		return .Failed
	}
	packages := make([dynamic]string)
	append(&packages, ..tests)
	for path in examples {
		if strings.has_suffix(path, "_test") {append(&packages, path)}
	}

	package_names := make([]string, len(packages))
	for path, i in packages {package_names[i] = os.base(path)}
	for name in names {
		if !slice.contains(package_names, name) {
			fmt.eprintfln("task: no test package is named %q", name)
			return .Usage
		}
	}

	steps := make([dynamic]Step)
	for path, i in packages {
		name := package_names[i]
		if len(names) > 0 && !slice.contains(names, name) {continue}
		out := fmt.aprintf("-out:%s/test-%s%s", BUILD_DIR, name, EXE)
		command := slice.clone([]string{"odin", "test", path, "-collection:trellis=.", "-vet", "-strict-style", out})
		append(&steps, Step{name, command, fmt.aprintf("%s/test-%s.txt", BUILD_DIR, name)})
	}
	return run_steps(steps[:], .Name_Log)
}

examples :: proc(_: []string) -> Outcome {
	dirs, err := subdirectories("examples")
	if err != nil {
		fmt.eprintfln("task: cannot list the examples: %v", err)
		return .Failed
	}
	steps := make([dynamic]Step)
	for path in dirs {
		name := os.base(path)
		if strings.has_suffix(name, "_test") {continue}
		out := fmt.aprintf("-out:%s/%s%s", BUILD_DIR, name, EXE)
		command := slice.clone([]string{"odin", "build", path, "-collection:trellis=.", "-debug", out})
		append(&steps, Step{name, command, fmt.aprintf("%s/examples-%s.txt", BUILD_DIR, name)})
	}
	return run_steps(steps[:], .Print_Log)
}

// Runs every step with `run`, prints one line per step, and fails if any step
// failed.
run_steps :: proc(steps: []Step, on_failure: On_Failure, run: Runner = run_step) -> Outcome {
	if !os.is_directory(BUILD_DIR) {
		if err := os.make_directory(BUILD_DIR); err != nil {
			fmt.eprintfln("task: cannot create %s/: %v", BUILD_DIR, err)
			return .Failed
		}
	}
	outcome := Outcome.Passed
	for step in steps {
		passed, note := run(step)
		fmt.printfln("%s  %-16s %s%s", "pass" if passed else "FAIL", step.name, step.log_path, note)
		if passed {continue}
		outcome = .Failed
		if on_failure == .Print_Log {
			log, _ := os.read_entire_file(step.log_path, context.allocator)
			fmt.print(string(log))
		}
	}
	return outcome
}

// Passes when the process starts and exits with code 0. It adds no note.
run_step :: proc(step: Step) -> (passed: bool, note: string) {
	log, open_err := os.open(step.log_path, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
	if open_err != nil {
		fmt.eprintfln("task: cannot open %s: %v", step.log_path, open_err)
		return false, ""
	}
	defer os.close(log)

	process, start_err := os.process_start({command = step.command, stdout = log, stderr = log})
	if start_err != nil {
		fmt.eprintfln("task: cannot start %s: %v", step.command[0], start_err)
		return false, ""
	}
	state, wait_err := os.process_wait(process)
	return wait_err == nil && state.exited && state.exit_code == 0, ""
}

// Every directory under the current one that directly holds a .odin file,
// sorted, skipping build/. A new package needs no edit here.
package_dirs :: proc(allocator := context.allocator) -> (dirs: []string, err: os.Error) {
	found := make([dynamic]string, allocator)
	collect_package_dirs(".", &found, allocator) or_return
	slice.sort(found[:])
	return found[:], nil
}

collect_package_dirs :: proc(dir: string, found: ^[dynamic]string, allocator := context.allocator) -> os.Error {
	entries := os.read_all_directory_by_path(dir, allocator) or_return
	holds_odin := false
	for entry in entries {
		#partial switch entry.type {
		case .Directory:
			path := entry.name if dir == "." else fmt.aprintf("%s/%s", dir, entry.name, allocator = allocator)
			if path != BUILD_DIR {collect_package_dirs(path, found, allocator) or_return}
		case .Regular:
			if strings.has_suffix(entry.name, ".odin") {holds_odin = true}
		}
	}
	if holds_odin {append(found, dir)}
	return nil
}

// The directories directly inside dir as dir/name, sorted. None when dir does
// not exist.
subdirectories :: proc(dir: string, allocator := context.allocator) -> (paths: []string, err: os.Error) {
	if !os.is_directory(dir) {return nil, nil}
	entries := os.read_all_directory_by_path(dir, allocator) or_return
	found := make([dynamic]string, allocator)
	for entry in entries {
		if entry.type == .Directory {append(&found, fmt.aprintf("%s/%s", dir, entry.name, allocator = allocator))}
	}
	slice.sort(found[:])
	return found[:], nil
}
