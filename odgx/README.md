# Trellis

A GPU-rendered UI framework written in Odin. It is built for Canopy and does not depend on it, so it can move to its own repository later. Windows comes first, then macOS and Linux.

"Trellis" is a working name: the frame a canopy grows on.

## Status

This is a design draft. Nothing is implemented: every procedure body is `unimplemented()`.

The types, the signatures, and the calls the examples make do agree with each other. The whole tree passes `odin check` for Windows, macOS, and Linux targets (the first command under [Commands](#commands)). Nothing has been linked or run.

## Where to start

1. [docs/plan.md](docs/plan.md): the decisions (GPU, windowing, text, frame scheduling), what was rejected and why, the milestones, and how it will be tested.
2. [examples/](examples): what application code looks like.
   - [hello](examples/hello/hello.odin): a window, a label, a button that counts clicks.
   - [workbench](examples/workbench/workbench.odin): editor chrome in the manner of Zed, with a 100,000-row list and a command palette.
   - [graph_view](examples/graph_view/graph_view.odin): pan and zoom over 50,000 nodes and 150,000 edges, loaded on a background thread.
   - [workbench_test](examples/workbench_test/headless_test.odin): the workbench driven by synthetic input, with no window and no GPU.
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
| `draw` | Pixels: geometry, color, the 64-byte `Instance`, the per-frame `List`, retained layers, the camera | Only by code that draws on a canvas |
| `text` | Fonts, shaping, the glyph cache, the atlas, rasterizers | Only to shape text off the main thread |
| `ui` | Boxes, identity, layout, input routing, focus, actions, paint, theme, widgets | Yes: everything a build procedure calls |
| `platform` | OS windows, events, wake, clipboard, IME, DPI, title-bar hit tests | No |
| `gpu` | Turning a `draw.List` into pixels on Direct3D 11, Metal, or OpenGL | No |
| `host` | When frames run, wiring, recovery from a lost GPU device | `init`, `open_window`, `run`, `waker` |
| `uitest` | Driving frames with synthetic input | In tests |

## From an OS event to pixels

1. `platform.pump` turns an OS message into a `ui.Event`, tagged with its window.
2. `host.tick` queues the event for that window and decides which windows are due a frame.
3. `ui.frame(cx, input, build, user)` runs one frame and returns a `Frame_Result`:
   - `route` resolves hover, presses, clicks, scroll targets, and action targets against the previous frame's hit boxes, in paint order.
   - The application's build procedure describes the window: containers such as `ui.div` open boxes, and `ui.interact`, `ui.action`, and the widgets report what routing decided.
   - `layout` turns styles into rectangles. `collect` records the new hit boxes and focus order.
   - `paint` emits `draw.Instance` values into a `draw.List`, asking `text` for glyphs.
4. `gpu.upload`, `gpu.retained_sync`, and `gpu.render` put the list on screen.
5. `platform.window_publish` hands the OS the cursor, the IME caret, and the title-bar hit regions for its next question.

## Commands

Run these from this folder, with Odin dev-2026-11 or later.

Type-check every package and example in one pass:

```
odin check draw text ui platform gpu host uitest examples/hello examples/workbench examples/graph_view examples/workbench_test -workspace -no-entry-point -collection:trellis=. -vet -strict-style
```

- `-collection:trellis=.` names this folder `trellis`, which is what lets a file write `import "trellis:ui"`.
- `-workspace` checks the listed packages together. `-no-entry-point` accepts the packages that have no `main`.
- `-vet -strict-style` turns on the extra checks (unused imports and variables, shadowing, style).
- Add `-target:darwin_arm64` or `-target:linux_amd64` to check the code another OS would compile. This works from any machine, because checking does not link.

To check one package, name only that one: `odin check ui -no-entry-point -collection:trellis=. -vet -strict-style`.

The next two build an executable, so they wait for an implementation behind the stubs. On Windows they also need the MSVC C++ build tools, which Odin links with; `odin check` needs only Odin.

```
odin test examples/workbench_test -collection:trellis=.
odin run examples/hello -collection:trellis=. -debug
```

The plan lists the rest, including the task runner under `tools/build` that the first milestone adds.
