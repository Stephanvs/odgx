# Odgx

A GPU-rendered UI framework written in Odin. Applications own control values, styles, and child content. The UI core handles input, layout, focus, and semantic roles. It can run the same application build procedure in a native window or in a headless test.

## Run the component gallery

On Windows, from `odgx/`, with Odin dev-2026-11 or later and the MSVC C++ build tools installed, run these commands in PowerShell.

```powershell
New-Item -ItemType Directory -Force build | Out-Null
odin run examples/gallery -collection:odgx=. -out:build/gallery.exe
```

On macOS on Apple silicon, build Odin as [CONTRIBUTING.md](CONTRIBUTING.md) describes, then run these commands from `odgx/` in a terminal.

```sh
mkdir -p build
odin run examples/gallery -collection:odgx=. -out:build/gallery
```

The Type room gallery is a print specimen editor. Use its Type, Ink, and Glyphs tabs to edit the title, change the ink and paper, and mark glyphs as reviewed. Its press mark, a PNG, prints in the chosen ink. The gallery supplies its own typography, colors, and control faces. The workbench uses the same controls for an editor with a different appearance. [Gallery source](examples/gallery) · [Gallery interaction tests](examples/gallery_test/headless_test.odin) · [Workbench](examples/workbench)

## Run it on Linux

Odgx runs on Linux through SDL3, on Wayland or X11, and draws with OpenGL 3.3. On NixOS the shell in `tools/linux/` gives everything else: clang, SDL3, Mesa, Xvfb, and weston. Build Odin once inside it, then run the gallery from `odgx/`.

```sh
nix-shell tools/linux/shell.nix --run 'bash tools/linux/build-odin.sh ~/odin'
nix-shell tools/linux/shell.nix --run 'odin run examples/gallery -collection:odgx=. -out:build/gallery'
```

On another distribution, install SDL3 and Mesa from its packages, put an Odin of dev-2026-11 or later on the path, and run `vendor/stb/src/build_stb.sh` and `vendor/kb_text_shape/src/build_unix.sh` of that Odin once. [CONTRIBUTING.md](CONTRIBUTING.md) says how to test on a machine with no display.

## Build a control

Pass a typed application state to `host.open_window`. In the window's build procedure, give each control a name, style its root, and build its children inside the scope. Here a toggle updates the application's boolean before the two labels are built.

```odin
import "odgx:ui"

Proof :: struct {show_marks: bool}

build :: proc(cx: ^ui.Context, proof: ^Proof) {
	ink := ui.Color{27, 55, 44, 255}
	signal: ui.Signal
	if ui.toggle(cx, "Proof marks", &proof.show_marks, &signal, {
		h = ui.px(36), pad = ui.pad_xy(10, 0), gap = 8, align = .Center,
		bg = {249, 247, 237, 255}, border_w = 1, focused = {border = ink},
	}) {
		mark := "On" if proof.show_marks else "Off"
		ui.label(cx, mark, {font = .Ui_Semibold, text_size = 14, text_color = ink})
		ui.label(cx, "Proof marks", {text_size = 16, text_color = ink})
	}
}
```

Controls such as `ui.button` and `ui.tab` report activation through `signal.clicked`. Use a stable `id` for controls built in a loop. `ui.Style` supplies size, per-edge padding and margins, gaps, borders, corner radii, shadows, opacity, text alignment, underline and strikethrough, and interaction colors. `ui.styled_label` paints byte ranges of one label in their own colors, backgrounds, and rules, and makes tagged ranges links. A child's margin stays outside its paint and hit rectangle. Applications supply field decorations through `ui.Field_Paint`, overlay placement through `ui.Float`, and the thumbs of scroll views and virtual lists through `ui.Scrollbar`.

Pass `host.Desc.theme` for the window clear color, fallback text, icon and border colors, base text and icon sizes, and fade and caret timing. The host uses zero-initialized settings when the application omits the theme. Each frame also records names, roles, focus, and control state such as checked, expanded, and selected. Headless tests can query these through `uitest.find`. A native accessibility adapter is on the roadmap. [Theme settings](ui/theme.odin) · [UI interaction tests](tests/ui) · [Roadmap](docs/plan.md)

## Available controls

| Task | Public procedures |
| --- | --- |
| Run an action or edit one line of text | `button`, `text_field` |
| Toggle a value or reveal a panel | `checkbox`, `toggle`, `disclosure` |
| Choose one value | `radio_group` and `radio_option`, `listbox` and `option`, or `select` and `select_listbox` with `option` children |
| Adjust or display a numeric value | `slider`, `progress` (determinate or indeterminate) |
| Browse rows or switch documents | `uniform_list` and `list_item`, `tab_bar`, `tab`, and `tab_close` |
| Scroll content that does not fit | `scroll_view`, with `scroll_into_view` and `scroll_to_end` |
| Move a value toward a target, or repeat | `tween` with a `Tween` of your own, and `cycle` |
| Drag one box onto another | `drag_source` and `drop_target`, with `dragging`, `drag_ended`, and `drag_preview` |
| Open an overlay | `context_menu` and `menu_item`, `modal`, `tooltip` |
| Compose a window | `div`, `h_flex`, `v_flex`, `label`, `icon`, `divider`, `spacer`, `canvas`, `title_bar`, and `caption_region` |
| Color, highlight, or link parts of a label | `styled_label` |
| Show a picture | `picture` in a layout, `draw_picture` on a canvas, after `text.picture_pixels_from_png` and `text.picture_create` |
| Ask the OS for a file or folder | `dialog_open`, then `dialog_answer` in a later frame |

A file or folder dialog never blocks a frame. `ui.dialog_open` asks for one, and the window keeps drawing while it is open. `ui.dialog_answer` returns the chosen paths, or that the person cancelled, in the frame the answer arrives. One dialog is open at a time, of any window, and a second request is answered `Busy` at once. On Windows the dialog runs on the window's own thread between frames, and the frames of every window go on inside its loop, as they do during a live resize. A headless test answers a request with `uitest.dialog_choose` or `uitest.dialog_cancel`, and a script with `dialog <path>` or `dialog-cancel`. Both make a relative path absolute against the working directory, as the OS's dialog would give it, and remove `.` and `..` without asking the file system whether the path exists. [Example](examples/open_folder/open_folder.odin)

## Status

Milestones M0 to M9 are built and run on Windows: the Win32 platform layer, the Direct3D 11 backend, text, the UI core and its widgets, the host, the canvas, and recovery from a lost device. File and folder dialogs work on Windows through `IFileOpenDialog`, and only there. M10 is built on macOS: an AppKit platform layer and a Metal backend, whose captures match the Direct3D ones within 2 per channel. Section 3 of [docs/plan.md](docs/plan.md) says which of their checks pass, what is left, and which checks wait for a person at a Mac.

Linux runs too (milestone M11): the SDL3 platform and the OpenGL 3.3 backend pass every test package, the OpenGL goldens, and the comparison with the reference renderer under a virtual X11 server and a headless Wayland compositor. The checks that need a person at a Linux desktop wait, and section 3 of the plan lists them.

## Where to start

1. [docs/plan.md](docs/plan.md): the decisions (GPU, windowing, text, frame scheduling), what was rejected and why, the milestones, and how it is tested.
2. [examples/](examples): what application code looks like.
   - [rects](examples/rects/rects.odin): one fixed scene drawn by the GPU backend with no UI and no text: rounded rectangles, borders, shadows, a clip, and a transform.
   - [text](examples/text/text.odin): a type specimen drawn with `text` and `draw` alone, with Chinese and Japanese lines; `--capture` writes it as a PNG.
   - [hello](examples/hello/hello.odin): a window, a label, a button that counts clicks.
   - [workbench](examples/workbench/workbench.odin): editor chrome in the manner of Zed, with a 100,000-row list, tabs that reorder by dragging, and a command palette.
   - [graph_view](examples/graph_view/graph_view.odin): pan and zoom over 50,000 nodes and 150,000 edges, loaded on a background thread.
   - [open_folder](examples/open_folder/open_folder.odin): asks the OS for a folder and shows the answer.
   - [hello_test](examples/hello_test/headless_test.odin): hello driven by synthetic input, with its outline compared with a checked-in one.
   - [workbench_test](examples/workbench_test/headless_test.odin): the workbench driven by synthetic input, with no window and no GPU.
   - [graph_view_test](examples/graph_view_test/headless_test.odin): the graph view driven by synthetic input while its real loader thread streams the graph.
3. The packages below, starting with [ui/context.odin](ui/context.odin).
4. [docs/rationale.md](docs/rationale.md): why this shape, what it trades away, and the questions still open.

## Packages

Arrows point at what a package imports. There are no cycles. `ui` imports neither `platform` nor `gpu`, so it runs without a window or a GPU.

```
host ──► platform ──► ui ──► text ──► draw
  │          │                         ▲
  │          └──► gpu ─────────────────┘
  └──► gpu, ui, text, draw
uitest ──► ui, text, draw
```

| Package | What it knows | Used by an application? |
| --- | --- | --- |
| `draw` | Pixels: geometry, units (logical pixels have a type of their own), color, the 64-byte `Instance`, the per-frame `List`, retained layers, the camera | Only by code that draws on a canvas |
| `text` | Fonts, shaping, the glyph cache, the atlas, rasterizers, pictures | To register pictures, and to shape text off the main thread |
| `ui` | Boxes, layout, input routing, focus, paint, and controls. `button` provides button behavior for caller-defined content. | Yes |
| `platform` | OS windows, events, wake, the display's refresh signal, clipboard, file and folder dialogs, IME, DPI, title-bar hit tests | No |
| `gpu` | Rendering a `draw.List` with Direct3D 11 on Windows, Metal on macOS, and OpenGL 3.3 on Linux, and a CPU reference renderer for comparisons | No |
| `host` | When frames run, wiring, recovery from a lost GPU device | `init`, `open_window`, `run`, `waker`, `window_of`, `destroy` |
| `uitest` | Driving frames with synthetic input | In tests |

## From an OS event to pixels

1. `platform.pump` turns an OS message into a `ui.Event`, tagged with its window.
2. `host.tick` queues the event for that window and decides which windows are due a frame.
3. `ui.frame(cx, input, build, user)` runs one frame and returns a `Frame_Result`:
   - `route` resolves hover, presses, clicks, scroll targets, the drop target of a drag, and action targets against the previous frame's hit boxes, in paint order.
   - The application's build procedure describes the window: containers such as `ui.div` open boxes, and `ui.interact`, `ui.action`, and the widgets report what routing decided.
   - `layout` turns styles into rectangles. `collect` records the new hit boxes and focus order.
   - `paint` emits `draw.Instance` values into a `draw.List`, asking `text` for glyphs.
4. `gpu.surface_resize` matches the swap chain to the frame's size. Then `gpu.upload`, `gpu.retained_sync`, and `gpu.render` put the list on screen.
5. `platform.window_publish` hands the OS the cursor, the IME caret, and the title-bar hit regions for its next question.

## Commands

Run the UI and gallery tests from this folder.

```
odin run tools/task -collection:odgx=. -out:build/task.exe -- test -debug ui gallery_test
```

The task prints one line per package and writes detailed output under `build/`.

`-collection:odgx=.` names this folder `odgx`, which is what lets a file write `import "odgx:ui"`.

[CONTRIBUTING.md](CONTRIBUTING.md) lists the commands that type-check, test, and compare captures, and the environment variables that trace, capture, and script a running program.
