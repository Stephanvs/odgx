# Odgx

A GPU-rendered UI framework written in Odin. It is built for Canopy and does not depend on it, so it can move to its own repository later. Windows comes first, then macOS and Linux.

## Status

Milestones M0 to M9 are built and run on Windows: the Win32 platform layer, the Direct3D 11 backend, text, the UI core and its widgets, the host, the canvas, and recovery from a lost device. Section 3 of [docs/plan.md](docs/plan.md) says which of their checks pass and what is left.

macOS and Linux are not started. Their files in `platform` and `gpu` type-check, and each procedure in them is a stub. A stub stops the program with the message `not yet implemented` and the file and line of the stub.

## Where to start

1. [docs/plan.md](docs/plan.md): the decisions (GPU, windowing, text, frame scheduling), what was rejected and why, the milestones, and how it is tested.
2. [examples/](examples): what application code looks like.
   - [rects](examples/rects/rects.odin): one fixed scene drawn by the GPU backend with no UI and no text: rounded rectangles, borders, shadows, a clip, and a transform.
   - [text](examples/text/text.odin): a type specimen drawn with `text` and `draw` alone, with Chinese and Japanese lines; `--capture` writes it as a PNG.
   - [hello](examples/hello/hello.odin): a window, a label, a button that counts clicks.
   - [workbench](examples/workbench/workbench.odin): editor chrome in the manner of Zed, with a 100,000-row list and a command palette.
   - [graph_view](examples/graph_view/graph_view.odin): pan and zoom over 50,000 nodes and 150,000 edges, loaded on a background thread.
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
widgets ──► ui
```

| Package | What it knows | Used by an application? |
| --- | --- | --- |
| `draw` | Pixels: geometry, units (logical pixels have a type of their own), color, the 64-byte `Instance`, the per-frame `List`, retained layers, the camera | Only by code that draws on a canvas |
| `text` | Fonts, shaping, the glyph cache, the atlas, rasterizers | Only to shape text off the main thread |
| `ui` | Boxes, layout, input routing, focus, paint, and controls. `button_root` provides button behavior for caller-defined content. | Yes |
| `widgets` | The styled button, including its label, optional icon, and themed states | Yes |
| `platform` | OS windows, events, wake, the display's refresh signal, clipboard, IME, DPI, title-bar hit tests | No |
| `gpu` | Turning a `draw.List` into pixels on Direct3D 11, Metal, or OpenGL, and on the CPU as the reference those three are compared with | No |
| `host` | When frames run, wiring, recovery from a lost GPU device | `init`, `open_window`, `run`, `waker`, `window_of`, `destroy` |
| `uitest` | Driving frames with synthetic input | In tests |

### Choose a button

Use `widgets.button` for the stock appearance. The [hello example](examples/hello/hello.odin) uses a filled button that reports activation through `.clicked`. Existing callers can keep using `ui.button` with the same stock styles.

Use `ui.button_root` for custom content and styling. Supply its accessible name, a signal, and the root style. Inside the scope, labels and icons can use the button's hover, press, and keyboard-focus colors. The [workbench command button](examples/workbench/workbench.odin) uses this API for a square icon button. The button handles pointer and keyboard activation in both examples.

## From an OS event to pixels

1. `platform.pump` turns an OS message into a `ui.Event`, tagged with its window.
2. `host.tick` queues the event for that window and decides which windows are due a frame.
3. `ui.frame(cx, input, build, user)` runs one frame and returns a `Frame_Result`:
   - `route` resolves hover, presses, clicks, scroll targets, and action targets against the previous frame's hit boxes, in paint order.
   - The application's build procedure describes the window: containers such as `ui.div` open boxes, and `ui.interact`, `ui.action`, and the widgets report what routing decided.
   - `layout` turns styles into rectangles. `collect` records the new hit boxes and focus order.
   - `paint` emits `draw.Instance` values into a `draw.List`, asking `text` for glyphs.
4. `gpu.surface_resize` matches the swap chain to the frame's size. Then `gpu.upload`, `gpu.retained_sync`, and `gpu.render` put the list on screen.
5. `platform.window_publish` hands the OS the cursor, the IME caret, and the title-bar hit regions for its next question.

## Commands

Run these from this folder. They need Odin dev-2026-11 or later. On Windows they also need the MSVC C++ build tools, which Odin links with.

To build every example into `build/` with `-debug`, then run one:

```
odin run tools/task -collection:odgx=. -- examples
build/hello.exe
```

The task prints one line per example and writes the compiler output to a file under `build/`.

To build and run one example in a single step, pass `-out:` with a path under `build/`, because `odin run` otherwise writes the executable to this folder:

```
odin run examples/hello -collection:odgx=. -out:build/hello.exe
```

`-collection:odgx=.` names this folder `odgx`, which is what lets a file write `import "odgx:ui"`.

[CONTRIBUTING.md](CONTRIBUTING.md) lists the commands that type-check, test, and compare captures, and the environment variables that trace, capture, and script a running program.
