# Working on Odgx

These rules apply to every change in this folder, whether a person or an agent makes it. [docs/plan.md](docs/plan.md) holds the design decisions and the milestones.

## Read the contract first

- Every package starts with a header comment that says what the package owns. Read it before you edit the package.
- A stub's signature and its doc comment are the contract. Keep both unless you can say why a change is needed, and keep every example compiling.
- The comments inside a stub body are a sketch. Follow the sketch or depart from it. Delete those comments once the body exists.

## Keep package boundaries

Arrows point at what a package imports.

```
host ──► platform ──► ui ──► text ──► draw
  │          └──► gpu ──────────────────┘
  └──► gpu, ui, text, draw              uitest ──► ui, text, draw
```

- A package may import any package below it in the diagram, not only the next one. `platform` imports `draw` for the conversions between logical and target pixels.
- `ui` imports neither `platform` nor `gpu`, and it never calls an OS or a GPU API.
- Put control semantics, input routing, and focus behavior in `ui/`. Keep application palettes, icons, sizes, and sample control faces in `examples/`. The gallery and workbench compose their own content from the same controls.
- OS types stay inside `platform`. GPU API types stay inside `gpu`.
- Use only Odin's `base:` and `core:` packages and the `vendor:` packages that the plan names. Add no other dependency.
- Put OS-specific code in a file named `*_windows.odin`, `*_darwin.odin`, or `*_linux.odin`. Odin compiles such a file only for that OS.

## Write code this way

- Name the data shape before you write logic. Prefer a table, an enum, or a tagged union to conditionals spread over several procedures.
- Pass `cx: ^ui.Context` explicitly. Keep no global or thread-local UI state.
- Return errors as values. Use `assert` and `ensure` for programmer errors only, never for a condition that can happen at run time.
- Allocate nothing during a frame except from the frame arena or a fixed pool. A procedure that allocates takes an allocator parameter.
- Give every loop and every buffer a limit. At a limit, follow the policy written on `ui.Limits`.
- Write full words in names. Never name a struct field after an imported package, because that field hides the package from the fields declared after it.
- Write a doc comment on each public declaration that states its contract. Inside a body, comment only a reason that the code cannot show.
- Do not use the long dash character in comments or in docs.

## Run the checks

Run every command from this folder. Each task prints one line per item and writes the full output to a file under `build/`. Search that file instead of printing it.

```
odin run tools/task -collection:odgx=. -- check
odin run tools/task -collection:odgx=. -- test draw
odin run tools/task -collection:odgx=. -- test -debug draw
odin run tools/task -collection:odgx=. -- test -debug ui gallery_test
odin run tools/task -collection:odgx=. -- examples
odin run tools/task -collection:odgx=. -- compare a.png b.png
```

- `check` type-checks every package directory for Windows, macOS, and Linux, and fails when a compiled shader no longer matches its source. Run it before every commit.
- `test` runs the test packages you name, or all of them when you name none. A test package is a directory under `tests/`, an `examples/*_test` directory, or `tools/task` itself. With `-debug` it builds them with `-debug`, which turns on the asserts that a default build leaves out.
- `examples` builds every example into `build/` with `-debug`.
- `compare` prints the largest difference per channel between two PNGs and fails above a tolerance, 2 unless you pass another.
- `shaders` recompiles the shader of the backend this OS runs: `gpu/shaders/ui.hlsl` to DXBC on Windows, `gpu/shaders/ui.metal` to `ui.metallib` on macOS. A change to one shader needs a run on its own OS, and the other shader must get the same change. `goldens` regenerates the golden images of this OS's backend. Run them only when you mean to change those files.
- `odin run` and `odin test` write their executable to the current directory. When you call them yourself, pass `-out:` with a path under `build/`.
- The device-loss tests need a define. Without it they log that they skipped, and pass. Run them before you commit a change to recovery in `host` or `gpu`:

```
odin test tests/host -collection:odgx=. -define:ODGX_SIMULATE_DEVICE_LOSS=true -out:build/test-host-loss.exe
odin test tests/gpu -collection:odgx=. -define:ODGX_SIMULATE_DEVICE_LOSS=true -out:build/test-gpu-loss.exe
```

On macOS the same define adds `gpu.simulate_failed_command_buffers`, because Metal reports a failed frame only when the CPU next waits for it, and `tests/gpu` uses it to check that a capture of such a frame reports the loss.

### On macOS

The same commands run on macOS on Apple silicon. Build Odin from source on macOS with the Xcode command line tools and LLVM:

```
git clone https://github.com/odin-lang/Odin && cd Odin
git config filter.lfs.process "" && git config filter.lfs.smudge "" && git config filter.lfs.required false
git checkout -f <the commit the Windows build uses> && git clean -fdx
LLVM_CONFIG=/opt/homebrew/opt/llvm@22/bin/llvm-config ./build_odin.sh release
sh vendor/kb_text_shape/src/build_unix.sh && sh vendor/stb/src/build_stb.sh
```

- The repository keeps some prebuilt libraries in Git LFS. Without `git-lfs` a clone stops at its checkout, so the filter is turned off. The library of `kb_text_shape` is then a pointer file, which is why both vendor scripts run.
- `git clean -fdx` after the checkout matters when an earlier checkout of another commit failed halfway. Files left behind by an interrupted checkout make `core:os` fail to compile.
- Put the `Odin` folder on `PATH`, then build the task runner once and run it. Odin does not create the `build/` folder, and on a fresh clone the linker fails without it.

```
mkdir -p build
odin build tools/task -collection:odgx=. -out:build/task
build/task check
build/task test
```

- `build/task shaders` needs Xcode's Metal toolchain (`xcrun -f metal` must print a path). Building the library from the same source produces identical bytes, so its hash does not change.
- `build/task examples` writes each example to `build/` with no extension. A scripted run that nobody should see is `ODGX_HIDDEN=1 ODGX_SCRIPT=<file> build/hello`, with `ODGX_SCALE=1` for a capture at 100 percent.

### On Linux

`tools/linux/` holds the Nix setup for Linux. `shell.nix` provides clang, LLVM 22, SDL3, Xvfb, weston, setxkbmap, and Mesa configured from the store so programs find llvmpipe on NixOS. `build-odin.sh` builds Odin at the commit this tree uses along with the `stb` and `kb_text_shape` static libraries, which the Odin release does not ship for Linux. The shell adds `ODGX_ODIN_DIR` (or `~/odin`) to `PATH`.

```
nix-shell tools/linux/shell.nix --run 'bash tools/linux/build-odin.sh ~/odin'
nix-shell tools/linux/shell.nix
odin run tools/task -collection:odgx=. -out:build/task -- check
bash tools/linux/headless.sh x11 odin run tools/task -collection:odgx=. -out:build/task -- test
bash tools/linux/headless.sh wayland odin run tools/task -collection:odgx=. -out:build/task -- test platform host
```

- `headless.sh x11|wayland <command>` runs the command under an isolated headless display server (Xvfb or headless weston). `tests/platform` and `tests/host` open windows and need one. The other packages need no display server because the GPU tests draw through a headless EGL context.
- `ODGX_XKB_LAYOUT=de` gives the X11 server a German layout, and `tests/platform` checks that keys match that layout. The test suite includes expectations for `us`, `de`, `fr`, and `ru`.
- `SDL_VIDEO_X11_SCALING_FACTOR=1.5` runs X11 windows at 150 percent.
- A scripted run works as on Windows. `tools/linux/scripts/` holds the scripts the port was checked with:

```
odin build examples/hello -collection:odgx=. -debug -out:build/hello
ODGX_HIDDEN=1 ODGX_SCRIPT=tools/linux/scripts/hello.txt bash tools/linux/headless.sh wayland build/hello
```

- The OpenGL goldens live in `golden/gl/` and are written on Linux with `-- goldens`. They come from Mesa's llvmpipe, so a golden that changes on another Mesa version is worth a look before it is rewritten.
- `shell.nix` pins nixpkgs to one revision, so that every machine gets the same Mesa, SDL, and LLVM, and the goldens come from one known llvmpipe. To move the pin, run `nix-prefetch-url --unpack https://github.com/NixOS/nixpkgs/archive/<revision>.tar.gz`, put the revision and the hash it prints into `shell.nix`, and run `test gpu text_render`. Compare every golden that then fails with its `golden/d3d11/` counterpart through `compare`, look at both, and only then rewrite it with `-- goldens`.
- The device-loss tests run on Linux with the same define, the host's under a display server.

## Test behavior

- Put the tests of a package in `tests/<package>/`. A test calls the package the way an application does and compares the result with a literal expected value.
- Drive controls through `uitest` to check public signals, application state, and keyboard focus. The gallery tests drive the application's build procedure and check its proof using the same input API. [Control tests](tests/ui) · [Gallery tests](examples/gallery_test/headless_test.odin)
- Add no procedure to a package only so that a test can call it.
- A change to rendering needs a picture as evidence: a golden PNG under `tests/gpu/golden/<backend>/` or `tests/text_render/golden/<backend>/`, or a capture under `build/captures/`.
- A build that compiles proves nothing about behavior. Run the program or the test, and report what it printed or drew.
- A test that opens a window keeps it hidden and sends input only to that window. Windows tests use `SendMessageW` or `PostMessageW`, macOS tests use the window's `sendEvent` with a synthetic `NSEvent`, and Linux tests push events into SDL's queue under `tools/linux/headless.sh`. No test injects input into the session, activates a window, or reads or writes the system clipboard, because a person may be working on the same desktop.
- AppKit runs only on the main thread, and `core:testing` runs every test on a thread of its own. So a macOS test that opens a window runs its own test program again with a variable set, and an `@(init)` procedure does the work on the main thread there and prints what it saw. [The platform probe](tests/platform/appkit_darwin.odin) · [The host probe](tests/host/two_windows_darwin.odin)
- The one exception is a test that needs the compositor to draw its window, such as the resize test in `tests/gpu`. It shows the window cloaked, off the taskbar, and without activating it, so nobody at the desk sees it.
- A pacing test asserts the rule of the state its display is in. A monitor that sleeps sends no refresh, so such a test first asks whether its display refreshes.
- To drive a whole program, set `ODGX_SCRIPT` to a script file. The host then injects the events itself. `host/script.odin` lists the commands. A scripted run on a desktop that a person may be using also sets `ODGX_HIDDEN=1`. These variables switch on what the host does for a run:
  - `ODGX_SCRIPT=<file>`: events the host injects into the first open window. The window is shown without taking focus.
  - `ODGX_HIDDEN=1`: windows are never shown, but run and draw as usual.
  - `ODGX_TRACE=1`: one line per frame on stderr with why it ran, its build passes, its CPU time, whether it presented, and the limits it ran into, if any, and then the startup trace.
  - `ODGX_TRACE=startup`: only where the time from process start to the first presented frame went, which device drew that frame, when the windows moved to the hardware device, and how each window presents.
  - `ODGX_CAPTURE=<dir>`: every presented frame of each window, as `<dir>/<window>-<frame>.png`. Writing them slows every presented frame, so a run that measures time sets no `ODGX_CAPTURE`.
  - `ODGX_RECORD=<file>`: the real input the host receives, in the script format.
  - `ODGX_SCALE=<scale>`, on macOS only: every window reports and draws at this scale instead of its display's, so a capture can be taken at 1 or 1.5 on a Retina display. On a hidden run on macOS the program is also an accessory application, with no Dock icon and no menu bar.

## Commit

- Make small commits. Write the message as `type(scope): summary`, for example `feat(odgx/draw): pack an instance into 64 bytes`.
- Do not push, rebase, or amend a commit that someone else made.
