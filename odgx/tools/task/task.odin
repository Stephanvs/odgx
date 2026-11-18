// Run from trellis/:  odin run tools/task -collection:trellis=. -- <command>
//
// The task runner. It type-checks, tests, and builds the Trellis tree with one
// command that works the same on every OS. It owns which packages a command
// covers and how each compiler run is invoked. Every file it writes, logs and
// executables alike, goes under build/.
package task

import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:slice"
import "core:strings"

BUILD_DIR :: "build"
EXE :: ".exe" when ODIN_OS == .Windows else ""

// The Direct3D shader source, the file that records which source the checked-in
// DXBC was compiled from, and one row per compiled entry point.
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
	{"shaders", "", "compile gpu/shaders/ui.hlsl to DXBC and record its hash (Windows only)", shaders},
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
	outcome := run_steps(steps[:], .Print_Log)
	return outcome if shaders_current else .Failed
}

// Fails when ui.hlsl no longer matches the hash `shaders` recorded beside the DXBC.
check_shader_hash :: proc() -> bool {
	recorded, read_err := os.read_entire_file(SHADER_HASH, context.allocator)
	current, hash_ok := shader_source_hash()
	if read_err != nil || !hash_ok || strings.trim_space(string(recorded)) != current {
		fmt.printfln("FAIL  %-16s %s changed since its DXBC was compiled: run `-- shaders` and commit the result", "shaders", SHADER_SOURCE)
		return false
	}
	fmt.printfln("pass  %-16s %s", "shaders", SHADER_HASH)
	return true
}

// XXH3-64 of the shader source with carriage returns removed, so a checkout's
// line endings do not change it.
shader_source_hash :: proc() -> (hex: string, ok: bool) {
	source, err := os.read_entire_file(SHADER_SOURCE, context.allocator)
	if err != nil {return "", false}
	lines, _ := strings.remove_all(string(source), "\r")
	return fmt.aprintf("xxh3-64 %016x", xxhash.XXH3_64_default(transmute([]u8)lines)), true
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
		hash, _ := shader_source_hash()
		if err := os.write_entire_file(SHADER_HASH, transmute([]u8)fmt.aprintf("%s\n", hash)); err != nil {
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

// Runs every step, prints one line per step, and fails if any step failed.
run_steps :: proc(steps: []Step, on_failure: On_Failure) -> Outcome {
	if !os.is_directory(BUILD_DIR) {
		if err := os.make_directory(BUILD_DIR); err != nil {
			fmt.eprintfln("task: cannot create %s/: %v", BUILD_DIR, err)
			return .Failed
		}
	}
	outcome := Outcome.Passed
	for step in steps {
		passed := run_step(step)
		fmt.printfln("%s  %-16s %s", "pass" if passed else "FAIL", step.name, step.log_path)
		if passed {continue}
		outcome = .Failed
		if on_failure == .Print_Log {
			log, _ := os.read_entire_file(step.log_path, context.allocator)
			fmt.print(string(log))
		}
	}
	return outcome
}

// Passes when the process starts and exits with code 0.
run_step :: proc(step: Step) -> (passed: bool) {
	log, open_err := os.open(step.log_path, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
	if open_err != nil {
		fmt.eprintfln("task: cannot open %s: %v", step.log_path, open_err)
		return false
	}
	defer os.close(log)

	process, start_err := os.process_start({command = step.command, stdout = log, stderr = log})
	if start_err != nil {
		fmt.eprintfln("task: cannot start %s: %v", step.command[0], start_err)
		return false
	}
	state, wait_err := os.process_wait(process)
	return wait_err == nil && state.exited && state.exit_code == 0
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
