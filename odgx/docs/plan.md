# Plan: Odgx, a GPU UI framework in Odin

Odgx is an immediate-mode core influenced by the RAD Debugger and GPUI. It routes input against the previous frame's layout in paint order before building the next frame. A frame that consumes input gets another build pass before presentation. The workbench implements the original Zed-inspired appearance. The gallery uses the same controls in a print specimen editor. [Component gallery](../examples/gallery)

**Status.** Milestones M0 to M9 are built for Windows, M10 for macOS, and M11 for Linux. The block "Where the work stands" in section 3 says which of their checks pass, which failed, and which wait for a person.

Contents: 1 Decisions. 2 Repository, packages, build. 3 Milestones. 4 Testing and seeing what was rendered. 5 How the design answers the hard questions. 6 Decisions still open.

---

## 1. Decisions

### 1.1 GPU

| OS | API | Presentation | Shaders |
| --- | --- | --- | --- |
| Windows | Direct3D 11, feature level 11_0; WARP for the first frame, and for every frame when there is no hardware device | DXGI flip-sequential model, `B8G8R8A8_UNORM` with no sRGB view, two buffers, `FRAME_LATENCY_WAITABLE_OBJECT`, maximum latency 1, `Present(1, 0)`. A DirectComposition swap chain with stretch scaling and premultiplied alpha; an HWND swap chain where DirectComposition cannot be set up | HLSL 5.0, compiled offline to DXBC, embedded with `#load` |
| macOS | Metal | `CAMetalLayer`, `BGRA8Unorm`, three drawables; a `CVDisplayLink` per window for the refresh signal; `presentsWithTransaction` during live resize | MSL, compiled offline to a `.metallib` on macOS, embedded with `#load` |
| Linux | OpenGL 3.3 core through SDL3's context (EGL on Wayland, GLX on X11), one context shared by every window; offscreen devices make an EGL context of their own with no display, on Mesa's software device for `.Software` | Each surface draws into a framebuffer object, copied into the window's back buffer and swapped. `SDL_GL_SetSwapInterval(-1)` (adaptive), else 1; 0 for a hidden window, whose swaps reach no display | GLSL 330, compiled by the driver at startup |

**The backend interface is whole frames** (`gpu/gpu.odin`): `device_create` (or `device_create_start`, `device_create_ready`, and `device_create_finish`, which create the device on a thread of its own), `surface_create`, `surface_presentation`, `surface_resize`, `surface_move` (which takes a window's surface to another device with no gap in what the window shows), `upload` (atlas pixels), `retained_sync` (dirty ranges of retained layers), `render` (draw and present), `capture`, and, for tests, `capture_list` and `reference_render`. A backend never exposes buffers, pipelines, or handles. Each backend file hides its API entirely (the Direct3D 11 files are about 750 lines), and the host's frame is four calls: `surface_resize`, `upload`, `retained_sync`, and `render`.

**Instance format** (`draw/draw.odin`). One 64-byte `draw.Instance` serves every primitive:
- `rect`, `data` (radii or atlas UVs), `color`, `color2`, and `param`;
- `clip` and `xform` indices into per-frame tables;
- an atlas `page`, which is a texture-array slice;
- a `kind` (Rect, Shadow, Glyph, Glyph_Sdf, Image, Line) and `flags` (border sides, pixel snap).

The three indices are 16 bits each, and each has a type of its own (`Clip_Index`, `Xform_Index`, `Page_Index`), so passing one where another belongs does not compile.

**Units.** A `draw.List` holds target pixels, or world units under a transform. Layout, input, and styles are in logical pixels, which have their own type (`draw.Logical`; `ui.Rect` is a rectangle of them). The compiler refuses a logical value where target pixels are expected. `draw.to_target` is the one conversion, and paint calls it with the window's scale, so a forgotten scale does not compile.

Clips and transforms are indices and atlas pages are array slices, so nothing splits a batch: a frame is one instanced draw per run of immediate instances plus one per retained layer, and paint order is instance order. This is Blick's "fixed 64-byte resolved commands" idea, drawn with instancing instead of compute tiles.

- Immediate instances: one dynamic structured buffer of 16 MiB by default (262,144 instances), filled with `WRITE_DISCARD` each frame.
- Clip and transform tables: structured buffers (D3D11, Metal) or buffer textures read with `texelFetch` (GL 3.3). A uniform block would not do: GL 3.3 guarantees only 16 KiB per block.
- Atlases: an R8 array of 2048² pages (at most 8) and an RGBA8 array of 1024² pages (at most 2).
- Retained layers: one default-usage buffer each, rewritten by dirty range.

**Shader strategy.** One hand-written file per backend, each about 300 lines, with identical structure and function names:
- Rounded-box signed distance with per-corner radii and a border.
- Levien's closed-form blurred rounded box for shadows.
- Coverage glyphs with DirectWrite-style contrast and gamma correction (the Windows Terminal curve Zed uses).
- Distance-field glyphs that stay sharp through `fwidth`.
- RGBA sprites, and capsule lines.

Output is premultiplied, with blend `ONE, INV_SRC_ALPHA`, into a UNORM target. Blending in sRGB space, as browsers and Zed do, makes theme colors and translucent overlays look the way their hex values were chosen. Axis-aligned quads are clamped to their clip in the vertex shader, so clipping costs no discard. Drift between the three files is caught twice: by golden-image tests per backend, and by comparing each backend's capture with a CPU reference renderer that implements the same contract in Odin (section 4).

- DXBC is produced by `tools/task shaders`, which calls `D3DCompile` through `vendor:directx/d3d_compiler`. The blobs are checked in, and a check fails when `ui.hlsl` changes without them, so a normal build needs no Windows SDK and startup compiles nothing.
- On macOS, `tools/task shaders` builds `ui.metallib` from `ui.metal` with `xcrun metal`, with safe math and no fused multiply-add, and records both in `ui_metal.hash`. The library is checked in, and `check` verifies the records of both backends on every OS.
- Metal leaves to the GPU what Direct3D 11 fixes: the subpixel grid the rasterizer snaps corners to, how a pixel's uv is interpolated, and the precision of bilinear weights. A distance-field edge near one texel per pixel moved by up to 8 of 255 against the reference renderer. So `ui.metal` applies Direct3D's rules itself: corners on a grid of 1/256 pixel, uv from the plane through the corners evaluated from the target's origin, and four texel reads with weights truncated to 8 bits in place of a sampler. Metal then draws what WARP draws.
- GLSL compiles at startup; drivers cache it.

**Vsync and idle.**
- Idle: nothing is drawn and nothing is presented.
- Animating: the loop waits on the window's refresh signal (`platform.window_refresh`) together with input, inside one `MsgWaitForMultipleObjects`. On Windows a thread per window waits for the vertical blank of the display the window is on (`D3DKMTWaitForVerticalBlankEvent`) and signals an event when the wait succeeded. An animation frame runs only when the window's own display has refreshed for the window's own request, so a wake for another window gives it no frame. Input during the wait wakes the loop at once and runs a frame without a refresh. Then `Present(1, 0)`.
- On Linux SDL3 reports no vertical blank. `window_refresh` is answered at the next tick of a clock that runs at the display mode's rate from platform init. A window that swaps with vsync has already waited for its display in the swap, so the next tick is the next refresh within the clock's drift. The clock is not evidence of a refresh, and a display that sends none still ticks.
- A failed wait is no refresh. A display that sends none, as while its monitor sleeps, still animates: the host's timeout (`host.REFRESH_TIMEOUT_NS`, 50 ms) starts each frame, a little under 20 frames a second.
- The swap chain's frame-latency waitable does not pace frames. It signals only after a present, at the compositor's rate, which follows the fastest display and not the window's.
- Several windows have one refresh signal each, and their frames render in sequence on the one immediate context.
- When a frame hashes equal to the last presented frame, it is neither submitted nor presented. This is Blick's whole-painter skip.

**Rejected, why, and the cost of being wrong.**
- *wgpu-native everywhere.* It would be one backend. But Odin ships its library only for Windows x64; it adds a dependency of 10 MB or more; WGSL is translated when pipelines are created, which costs startup time; and it gives less control over waitable swap chains, DirectComposition, and live-resize presentation. If this is wrong, the cost is low: the interface is whole frames, so a wgpu backend can replace all three later without touching `ui`, `text`, or `draw`.
- *Direct3D 12 or Vulkan on Windows.* Three to five times the code for no gain in 2D, and slower to bring up. Cost if wrong: one more backend file.
- *OpenGL on Windows.* No flip model or DirectComposition, driver variance, and resize artifacts.
- *SDL3 GPU.* It needs shaders cross-compiled to SPIR-V, DXIL, and MSL; it runs Direct3D 12 underneath on Windows; and it gives no control of composition or waitables.
- *A Blick-style compute tile painter.* It saves power when tiny regions change, but it needs compute paths on three APIs, binning on every frame, and a fixed tile capacity. For an editor, "no frames while idle", a caret that stops blinking after 10 s, and the whole-frame skip capture most of that saving. Cost if wrong: a backend rewrite per OS; `draw.List` already carries resolved, fixed-size commands.
- *One shader source cross-compiled* (DXC to SPIR-V to SPIRV-Cross). That is a toolchain to own for 300 lines of math. Cost if wrong: add the translation step; the shader contract does not change.

### 1.2 Windowing and input

| OS | Layer | What it provides |
| --- | --- | --- |
| Windows | Odgx's own Win32 layer on `core:sys/windows`, plus small bindings Odin lacks: `imm32` (6 functions), the display's vertical-blank wait (`gdi32`, 4 functions), and, in `gpu`, DirectComposition (3 interfaces) | Custom frame (`WM_NCCALCSIZE`). `WM_NCHITTEST` answered from the published hit regions, including `HTMAXBUTTON` for Windows 11 snap layouts. Per-monitor-v2 DPI and `WM_DPICHANGED`. IME through `WM_IME_*` and `ImmSetCompositionWindow` / `ImmSetCandidateWindow`. A wake event plus `MsgWaitForMultipleObjects`, with a high-resolution waitable timer for its timeout. A `USER_TIMER_MINIMUM` timer during size and move loops. Dark-mode attribute. Window cloaking until the first frame. |
| macOS | Its own AppKit layer on `vendor:darwin` | `NSWindow` with a full-size content view and transparent title bar, traffic lights inset into the app's bar. An `NSView` subclass backed by `CAMetalLayer` that implements `NSTextInputClient` from the published IME state. A `CFRunLoopSource` for wake. Live-resize redraws. |
| Linux | SDL3 (system library, `vendor:sdl3`) behind the same interface | Wayland and X11, fractional scaling, text-input-v3 and XIM, xkb, clipboard, `SDL_SetWindowHitTest` answered from the published hit regions, an OpenGL context, `SDL_PushEvent` for wake. |

The interface (`platform/platform.odin`):
- `pump` turns OS messages into `ui.Event` values. Positions become logical pixels here. A key press arrives as one event that names the key by the active layout's legend and carries the text the press types, so the router never has to guess whether a press is typing (section 5, question 7).
- `window_publish` stores a copy of `ui.Window_Out`: cursor, IME caret, and hit regions. The OS's synchronous questions (`WM_NCHITTEST`, `firstRectForCharacterRange`) are answered from that copy and never call into the UI.
- `window_act` performs the `ui.Window_Action` values that minimize, maximize, and close a window. The host performs the clipboard actions, `Dialog_Open`, and `Open_Window`.
- `dialog_open` asks for the OS's file or folder dialog for a window and returns at once. On Windows the next `pump` shows `IFileOpenDialog` on the window's own thread, between frames, and returns once the dialog has ended, with a `ui.Dialog_Event` for the window. While the dialog is open, its own loop dispatches the windows' messages, and the owner's modal timer, the one live resize uses, calls `Desc.on_modal_tick`, so frames, wakes, and animation go on. A platform has one dialog at a time: a request from any window while one is asked for or open is answered `Busy`, and one under `Desc.hidden` is answered `Failed`. `window_close` of the owner, `dialog_close`, and `destroy`, called from a frame inside the dialog, close it through `IFileDialog.Close` and the `WM_CLOSE` of its close button and mark what they wanted. Each tick tries the close again until `Show` has returned, since a dialog that has no window yet can miss it, and a closed owner keeps its timer for those ticks, hidden, and sends the application nothing. The same `pump` destroys the window or frees the platform once `Show` has returned. Nothing waits. The host calls `dialog_close` when it quits. COM enters a single-threaded apartment at the first request and leaves it in `destroy`, and a thread that is already in another apartment gets `Failed` and a line on stderr. The host never calls `dialog_open` in a hidden run or in a run whose `ODGX_SCRIPT` names a script, even a script of comments only: the request waits for the script's `dialog` or `dialog-cancel` command. That command, like `uitest.dialog_choose`, makes a relative path absolute against the working directory, so every answer carries absolute paths. Both clean the path of `.` and `..` by the running system's rules and never ask the file system, so a path that does not exist is answered as it is, and a path in another system's form, such as `C:\code` on macOS, is relative there. `uitest.dialog_choose` keeps the first `ui.MAX_DIALOG_PATHS` paths, as the platform does. A test build (`odin test`) replaces `Show` with a loop that a test controls (`platform.Dialog_Stand_In`), so no test can show the dialog.
- `Desc.hidden` keeps every window hidden, whichever call asks to show it, the system's minimize, maximize, and restore commands included. One procedure of the Windows file is the only reader of the field. A maximize or restore changes a hidden window's state without showing it. A minimized hidden window stays minimized, because only showing it would end that state.
- `surface_target` hands the GPU what it renders into.
- `window_refresh` asks for one signal at the first refresh of the window's display after the call, and returns the OS object that carries it. Only evidence of a refresh answers: a wait that failed, a wait begun for an earlier request, or a wait on a display the window has left signals nothing. `window_refreshed` says whether the latest request has been answered, because `pump` does not say which object ended its wait. The host passes the object to `pump` to pace an animation.
- `wake` is contextless and safe from any thread.

The platform calls up into the host only from inside `pump`, through `on_modal_tick`, while the OS holds the thread in a loop of its own.

**Rejected, why, and the cost of being wrong.**
- *SDL3 on Windows and macOS.* Its hit-test zones have no maximize button, so there is no snap-layout flyout over a custom maximize button. Modal resize is handled through event-watch callbacks. It adds a DLL, and native code would still be needed for DirectComposition. Cost if wrong: the Linux SDL3 file already shows the interface fits it.
- *GLFW.* No IME candidate placement, no non-client hit testing, and it blocks during resize on Windows.
- *Native Wayland on Linux now.* Odin has no Wayland binding, and GPUI's Wayland client alone is about 6,000 lines. It is the largest platform cost, for the OS with the fewest early users. Planned after the macOS port, behind the same interface. Cost if wrong (SDL3 hits a limit): replace one file; the interface does not change.

### 1.3 Text

| Part | Decision |
| --- | --- |
| Shaping | `vendor:kb_text_shape` on every OS: GSUB and GPOS, bidi, segmentation for break opportunities, fallback through a stack of faces per logical font. It ships with Odin (Windows `.lib`, macOS `.a`; Linux builds it with the vendor script). Runs are shaped in em units, so one shaping serves every size, scale, and zoom. One shaper on every OS means identical layout on every OS and in every headless test. |
| Rasterization | A `Rasterizer` port (a tagged union). The portable rasterizer is stb_truetype, on every OS and in every test: coverage masks at the exact physical size with four horizontal subpixel phases, and single-channel signed distance fields at 48 px for world-space text. It does not hint, so horizontal stems can straddle two pixel rows at 100% scale, where DirectWrite snaps them. That is the likeliest visible gap against Zed, so it was decided early: at the end of milestone M2 the owner compared the specimen at 100% with the same strings drawn through DirectWrite the way Zed draws them, and judged the portable rasterizer crisp enough. M2b, a DirectWrite rasterizer (glyph-run analysis over the same in-memory font files, so glyph ids and metrics do not change), is therefore not built, and the port stays open for it. Core Text follows the same port on macOS. |
| Fallback | Owned by Odgx. Each logical font (`Ui`, `Ui_Semibold`, `Mono`, `Icons`) is a stack of faces. `Ui` and `Mono` start with the embedded IBM Plex Sans and Lilex, then per-OS system faces memory-mapped at startup (on Windows: Segoe UI, Segoe UI Symbol, Microsoft YaHei, Yu Gothic, Malgun Gothic, Nirmala UI, and the Segoe UI Emoji outlines). `Icons` is empty until the application adds its icon font. Mapping copies nothing. Loading reads a little of every face to check it (its table directory and a few small tables), the shaper reads a face's shaping tables when it is created, and a glyph's outline is read when the glyph is first rasterized. Afterwards the `Font_Set` never changes, which is why threads may share it with no lock. |
| Atlas | Two texture arrays: R8 (coverage and distance fields; up to 8 pages of 2048²) and RGBA8 (color; up to 2 pages of 1024²). Skyline packing with one texel of padding. Every page keeps a CPU copy, so a lost device re-uploads instead of re-rasterizing. Each atlas owns its glyph table, and a page's entries leave the table with its pixels. A glyph that finds no room on a page or in the table is deferred, and the next frame resets the least recently used page that the frame before it did not use. When that frame used every page, the whole atlas is emptied. Eviction never happens mid-frame. |
| Measurement | `shape_cached(string, font)` is a two-generation cache keyed by string hash, length, and font; size is not in the key. An entry keeps its source text and compares it on a hit, so a hash collision cannot return another string's glyphs. Wrapping, measuring, caret positions, and hit testing are pure procedures over a run at a given size. The core shapes during layout, only for boxes that exist this frame, which in a virtualized list means only the visible rows. |

Color emoji, ClearType, and hinting are not in the first renderer. The RGBA atlas and the `Image` kind leave room for color glyphs.

**Rejected, why, and the cost of being wrong.**
- *DirectWrite and Core Text for shaping.* Layout would differ per OS, so tests would too, and it needs a large COM binding. Shaping is not where native quality shows; rasterization is.
- *HarfBuzz and FreeType.* Not bound in Odin; a C build per OS.
- *RAD's approach* (no shaping, rasterizing one codepoint at a time). No ligatures, no complex scripts, no fallback.
- *fontstash.* stb only, one atlas, no shaping.
- *ClearType subpixel text.* It needs dual-source blending and a third atlas format, and it is wrong on transparent or scaled text. Zed's macOS look is grayscale only and proves that is enough. Cost if wrong: one more `Kind` and one page format.
- *MSDF labels.* Sharper corners, but they need msdfgen (a C++ library). Single-channel SDF is enough for labels at 9 px on screen and up; below that, labels are not drawn.
- *DirectWrite, Core Text, and HarfBuzz with FreeType as three native stacks from the start.* That gives the best glyphs on each OS, at the price of a full DirectWrite binding before the first pixel, four C libraries on Linux, and tests that cannot share layout results across machines. The port keeps the part that matters (native rasterization) reachable without paying for the rest.
- Cost of being wrong on rasterization (stb looks soft at 100% on Windows): M2b adds `raster_dwrite_windows.odin`, about 400 lines including the COM binding for `IDWriteFactory`, an in-memory font loader, and `IDWriteGlyphRunAnalysis`. Nothing outside `text` changes, and headless tests keep the portable rasterizer.
- Cost of being wrong on distance-field labels (soft below about 12 px on screen): once a zoom gesture settles, draw the visible labels as coverage glyphs at their exact size, from a small ladder of raster sizes. The canvas API already takes a shaped run and a size; only the glyph mode changes.

### 1.4 Frame scheduling

- **Who owns the loop.** The host. Applications hand each window a build procedure. RAD's app-owned loop already re-enters the frame from `WM_PAINT` during resizes; here that callback is the only entry, so there is one path, not two.
- **When frames run.** A window runs a frame when any of these holds:
  - it has queued events;
  - its waker rang;
  - the last frame asked for one (`Next_Frame.asap`: an animation is moving, `ui.request_frame` was called, or glyph rasterization was deferred), and the window's own display has refreshed for the request the host made at the end of that frame, or `host.REFRESH_TIMEOUT_NS` has passed since it ended (the rule is at the top of `host/schedule.odin`);
  - a timer is due (`Next_Frame.deadline_ns`: caret blink, tooltip delay, chord timeout, or a time the application asked for with `ui.request_frame_at`);
  - it was resized, exposed, or changed DPI.
- **Idle.** With nothing due, `pump` waits with no timeout. A focused text field's caret stops blinking after 10 s without input, so an idle window does not wake twice a second forever.
- **Inside a frame.** Routing takes events up to and including the first discrete one (a button press or release, or a key that resolves to an action). Moves coalesce, scrolls sum, and typed text merges. The build runs once, or twice when the first pass consumed input, the hover changed under the new layout, a widget's size assumption proved wrong, or layout had to correct a scroll offset. Then layout, paint, and the hash.
  - With more events still queued, the host runs the next frame at once and presents only the last frame of the burst (it keeps the presented hash, so a skipped frame is never mistaken for a shown one).
  - **What this asks of a build procedure.** It may run twice in one frame. Input is delivered in the first pass only, so every signal and action handler runs once. Work that is not a reaction to input (draining a channel, stepping a simulation) goes under `if !ui.settling(cx)`, so it also runs once. Everything else a build does is reading application state and describing boxes, which is safe to repeat. `-define:ODGX_MAX_BUILD_PASSES=1` turns the second pass off; the frame is then shown as built, and a follow-up frame is scheduled instead. Debug builds and every `uitest` run check this rule: after a settled pass the frame is built once more and compared, and the first box that differs is reported with its call site (section 4).
- **During the Windows modal resize loop.** `WM_ENTERSIZEMOVE` starts a `USER_TIMER_MINIMUM` timer. `WM_SIZE`, `WM_TIMER`, and `WM_PAINT` call `on_modal_tick`, which runs the host's normal `tick`: the resized window renders at its new size and presents before the message handler returns. Animations and background work keep flowing while the user drags.
  - Frames never nest. `pump` is never called from a frame, and window actions run after the frame. If a tick still arrives while one is running (a build procedure opened a native dialog, which pumps messages), it does no work: it marks the windows due and returns, and the outer loop picks them up. The file dialog of `dialog_open` is not such a case: `pump` shows it between frames.
  - macOS live resize calls the same tick from the view's resize and draw callbacks.
- **Waking from a background thread.** `ui.wake(waker)` sets the window's bit in an atomic mask and calls `platform.wake` (`SetEvent`). It is a doorbell, not a mailbox: the data travels in the application's own channel, and the next frame drains a bounded amount of it.

**Rejected, why, and the cost of being wrong.**
- *An app-owned loop.* It would still have to re-enter during resize: two entry paths, and a nesting hazard.
- *Continuous rendering.* Violates "no frames while idle".
- *A fixed burst of frames after input* (RAD's 4). It renders frames that change nothing, and it still shows half-applied state for one frame. Replaced by the settle pass plus explicit animation and timer scheduling.
- *A separate render thread.* The UI and the renderer would share state; D3D11's immediate context is single-threaded anyway; and a chrome frame costs about 1 ms of CPU. Cost if wrong: low, because `draw.List` is plain data and can be handed to a render thread with double buffering.

---

## 2. Repository, packages, build

### 2.1 Layout

The repository root holds no build configuration. Each project owns its folder and its toolchain files.

```
canopy/                         repository root
├─ web/                         the website (exists)
├─ odgx/                     the UI library; extractable as-is into its own repository
│  ├─ README.md
│  ├─ draw/                     pixels: geometry, color, Instance, List, retained layers, camera
│  ├─ docs/                     this plan and the rationale
│  ├─ text/                     fonts, shaping, glyph cache, atlas, rasterizers
│  │  └─ fonts/                 IBM Plex Sans, Lilex, and their licenses
│  ├─ ui/                       immediate-mode layout, interaction, controls, and paint
│  ├─ platform/                 Win32, AppKit, SDL3 (one file set per OS, by build tag)
│  ├─ gpu/                      D3D11, Metal, GL backends
│  │  └─ shaders/               ui.hlsl (+ ui_vs.dxbc, ui_ps.dxbc, ui.hash), ui.metal (+ ui.metallib, ui_metal.hash), ui.glsl
│  ├─ host/                     the loop and the wiring
│  ├─ uitest/                   the headless harness
│  ├─ examples/                 rects, text, hello, workbench, graph_view, gallery, and their application styles
│  │                            headless tests hello_test, workbench_test, graph_view_test, gallery_test
│  ├─ tests/                    draw, text, text_render, ui, gpu, platform, host
│  │                            (goldens under tests/gpu/golden/<backend>/ and tests/text_render/golden/<backend>/)
│  └─ tools/task/               task.odin: check | test | examples | shaders | goldens | compare
└─ app/                         the Canopy application, not started; uses odgx only through the collection
   ├─ README.md
   ├─ src/                      main, plus domain packages: repo/ (git, tree-sitter), graph/, workbench/
   ├─ vendor/tree-sitter/       C sources and the script that builds the static library
   ├─ tests/
   └─ tools/task/
```

### 2.2 Packages

Packages are named by the knowledge each owns, and they form an acyclic graph. `ui` imports neither `platform` nor `gpu`, which is what makes it headless.

```
host ──► platform ──► ui ──► text ──► draw
  │          └──► gpu ──────────────────┘
  └──► gpu, ui, text, draw              uitest ──► ui, text, draw
```

- **`ui` defines its own ports:** `ui.Event` in, `ui.Window_Out` and `ui.Window_Action` out. `platform` implements them, as in ports and adapters.
- **`draw.List` is the render port.**
- **An application imports `odgx:ui`** for building and `odgx:host` for `main`. Graph code also imports `odgx:draw`, and `odgx:text` if it shapes off the main thread.

### 2.3 Build commands

Run these from `odgx/`, Windows first. Each task prints one line per item and writes the full output to a file under `build/`, so long output does not flood a terminal or an agent's context.

They need Odin dev-2026-11 or later. On Windows they also need the MSVC C++ build tools (the "Desktop development with C++" workload of Visual Studio, or the standalone Build Tools), because Odin links with them.

```
odin run tools/task -collection:odgx=. -- check               type-check every package for all three OS targets
odin run tools/task -collection:odgx=. -- test [name...]      run the test packages; logs go to build/test-<name>.txt
odin run tools/task -collection:odgx=. -- examples            build every example into build/
odin run tools/task -collection:odgx=. -- shaders             only when ui.hlsl changes; rewrites the DXBC and ui.hash
odin check ui -no-entry-point -collection:odgx=. -vet -strict-style     one package by hand
odin build examples/workbench -collection:odgx=. -o:speed -subsystem:windows -out:build/workbench.exe
```

The tool is `tools/task`, not `tools/build`: `odin run` names its executable after the package directory, and on macOS and Linux an executable called `build` would collide with the `build/` output directory.

From `app/`, once it exists:

```
odin build src -collection:odgx=vendor/odgx/odgx -collection:canopy=src -o:speed -subsystem:windows -out:build/canopy.exe
```

`tools/task` is an Odin program, so the same task runner works on every OS with no shell scripts. On macOS Odin is built from source, and its `kb_text_shape` and `stb` libraries with it. Linux additionally runs `vendor/kb_text_shape/src/build_unix.sh` and `vendor/stb/src/build_stb.sh` once (the Odin release does not ship those static libraries for Linux). `tools/linux/` holds a Nix shell with the whole Linux toolchain, a script that builds Odin and those two libraries, and `headless.sh`, which runs a command under Xvfb or a headless weston. [CONTRIBUTING.md](../CONTRIBUTING.md) has the steps for both.

---

## 3. Milestones

Windows first. Each milestone ends in something a person or an agent can run and check.

**Where the work stands on 2026-11-25.**
- Built and running: M0 to M9, on Windows. Every test package passes, the device-loss tests pass with `-define:ODGX_SIMULATE_DEVICE_LOSS=true`, and every example builds. `hello`, `workbench`, and `graph_view` run in hidden windows driven by `ODGX_SCRIPT`. In an optimized build the workbench scrolls its 100,000 rows at a median of 0.34 ms of CPU per frame, and `graph_view` loads 50,000 nodes and 150,000 edges while it is panned and zoomed. The text specimen agrees with the reference render at all four scales. A program presents its first frame from the software device and moves to the hardware device when that is ready: in optimized builds on the development machine `hello` presents first at 44 to 46 ms and `workbench` at 59 to 73 ms, and the move is done about 230 ms after process start. One first run of a freshly built `hello` took 154 ms.
- M8 on the hardware device is measured but not yet met. The frame that showed the first names took about 7.5 ms. Of that, 6.4 to 7.1 ms went to rasterizing 15 distance-field glyphs with stb_truetype, and the merges took about 0.25 ms per batch of 2,000 nodes. One glyph takes 0.03 to 1.5 ms, 0.39 ms on average over the 94 printable ASCII characters of Lilex. `graph_view` now makes those glyphs before a name needs them, with `text.prepare_sdf_glyphs`, in the frames that run anyway while its loader streams: none in the window's first frame, four in each frame before the first batch arrives, and two in each frame after it. Under the pan and zoom script it has made all of them by frame 43. A frame that draws a glyph not made yet still makes it in that frame, so nothing that is visible is held back. `tests/text` and `tests/ui` check both cases by counting rasterizations.
  - Two series of runs measured it on 2026-11-25, both on the development machine while a person used it for other programs. Each ran a diagnostic build that starts on the hardware device (`wait_for_hardware`), panned and zoomed by script while the loader streams, alternated with the same build of 7b2c5b3. In the ten runs of the worker who made the change, the worst frame of each run took 3.29, 5.81, 3.11, 3.07, 3.06, 2.97, 3.01, 3.18, 2.99, and 3.45 ms (median 3.09), against 7.59, 7.70, 12.09, 11.33, 16.49, 7.96, 12.34, 7.79, 8.27, and 7.65 ms before (median 8.12). The run of 5.81 ms loaded slowly throughout, with presents of up to 32 ms, and its worst frame was frame 30, which made two glyphs. Base runs of the same set show spikes as large in frames that do almost nothing, such as 16.49 ms in frame 117. The machine ran a flight simulator and other builds at the time. In the five runs of a reviewer at the same head, the worst frames took 10.84, 2.89, 6.25, 6.09, and 8.93 ms (median 6.25), against 7.81, 7.70, 8.04, 10.97, and 9.62 ms at the base (median 8.04). In the runs where the machine was least loaded, the frame that first shows names took 2.8 to 3.5 ms with the change and about 7.6 to 8.3 ms without it. Four of the reviewer's five runs still had a frame over 4 ms, so M8 is not met on the hardware device until a run on a machine that nobody else is using shows every frame under 4 ms.
  - How long the whole graph takes to show did not grow. In five idle runs of each build, alternated, the `at=` of the frame that merged the last batch had a median of 537.0 ms before and 494.5 ms after. That number counts from `host.init` and stops where that frame starts, before its build and its present. An idle `graph_view` runs no frame after that one: the trace of those runs shows none in the 4.5 s that follow.
  - Known limit: a start with no input runs one frame that makes glyphs before the first batch arrives, so the frame that shows names still makes the rest of theirs, 11 glyphs in a traced run. That frame took 5.92 to 6.33 ms in five idle runs, against 7.66 to 11.02 ms before. Such a start also leaves about 41 of the 94 glyphs unmade when the load ends, because the example asks for no frame to make them. Each is made by the first frame that draws it.
- Built and running on macOS on 2026-11-25: M10, on a MacBook Air with an M2 and macOS 27.2.1, driven over SSH with every window hidden. `check` and every test package pass there, the simulated device-loss tests included. `tests/gpu` and `tests/text_render` match their goldens under `golden/metal/`, and the Metal captures agree with `gpu.reference_render` within 1 per channel. The Metal goldens differ from the Direct3D 11 goldens by at most 2. Every example builds, and `rects`, `text`, `hello`, `workbench`, `graph_view`, and `gallery` run hidden under `ODGX_SCRIPT` or `--capture`. A capture of `rects` in a hidden window at `ODGX_SCALE=1.5` differs from the same capture on Windows by at most 2 per channel. Captures of `hello` before and after a scripted click differ by at most 1 from what WARP draws for the same frames through `uitest` at the Mac window's size and scale. Two windows animate on their own, and the host recovers from a simulated lost device. In a debug build `rects` presents its first frame 70 ms after process start, and `hello` moves its window to the hardware device 352 ms after it.
- Built and running on Linux on 2026-11-25: M11, on a NixOS machine with 8 cores and no graphical session, under Mesa 26.1.8's llvmpipe, with Xvfb for X11 and weston 15 with its headless backend for Wayland. Every test package passes there, `tests/gpu` and `tests/host` also with `-define:ODGX_SIMULATE_DEVICE_LOSS=true`, and every example builds. The OpenGL goldens under `golden/gl/` pass, each within 2 per channel of its `golden/d3d11/` counterpart, and every capture of `tests/gpu` and `tests/text_render` agrees with the reference render within 2. `hello`, `workbench`, and `graph_view` run hidden under `ODGX_SCRIPT` on both servers, and `rects`, which reads no script, runs hidden with its own `--capture`. The X11 and Wayland captures of each are identical. `rects` at 100 percent is identical to the Direct3D golden of its scene, and at 150 percent within 1 of the Windows window. `hello` after `tools/linux/scripts/hello.txt` is identical, at 100 and 150 percent, to Windows' WARP render of the same frame through `uitest`. Two windows animate at once, each paced at the 60 Hz of the virtual display, and a simulated loss recovers with the same frame as before. Key names follow the us, de, fr, and ru layouts.
- M11 after review, on 2026-11-25. A reviewer on another model reproduced five faults of the port, and each is fixed with a test that failed before its fix. An offscreen capture between two frames of a window broke the window's context, an abandoned refresh request made every pump return at once, a pump dropped the event after its limit, an RGBA upload whose stride held no whole number of texels read the wrong rows, and a failed first surface left a half-made device that a retry accepted. Three smaller faults are fixed too: work given to a device before its first surface failed, a failed swap reached nobody, and the startup traces said the device was made on another thread. The shell now pins nixpkgs, and gives the same Mesa as before.
- M11 after a second review, on 2026-11-25. A second reviewer reproduced six faults on X11 and Wayland, and each is fixed, five with a test that failed before its fix. A wheel step or a click that waited in SDL's queue took the modifiers of the moment the pump drained it, and now takes those of its place in the queue. A pinch went to the window under the mouse, and now goes to the window it names. A refresh asked for during a pump's wait did not end that wait, and now does at the refresh. A debug build did not see a failed OpenGL call, because the debug wrappers of `vendor:OpenGL` clear the error, and the backend now calls the entry points under them. A first surface whose framebuffer failed left the device bound, and now leaves it as it was. The sixth was a test of the refresh signal that passed with the signal out of every wait; it now fails then, and the limit below says how one pump on Linux spends signals. The whole Linux gate now passes with `-debug` as well.
- Not met:
  - M8 on the hardware device until the run above is made. Two cases are known to miss it even then: a start with no input, above, and the software device, below.
  - M8 on the software device. A load on a busy machine finishes before the hardware device is there, about 310 ms after start, so its frames are drawn by WARP. Each frame that writes to the atlas or to a retained layer first waits for WARP to finish drawing the previous frame, 28 to 50 ms once the layers hold the graph. An event query measured that wait. A frame that writes nothing waits as long in `present=` instead. In five runs of an optimized `graph_view` with its default software-first start, panned and zoomed by script while the loader streams, alternated with the same build of 7b2c5b3, the worst frames took 52.53, 51.45, 52.68, 51.97, and 54.46 ms, against 53.90, 51.19, 54.60, 51.85, and 53.33 ms before, every one of them drawn by the software device while the graph streamed in. A frame that makes glyphs ahead writes to the atlas, so on the software device it waits too: each run had 6 or 7 frames over 10 ms, against 5 or 6 before. Whether M8's limit must hold there is item 10 of section 6. These runs were taken on 2026-11-25 with other programs running on the same machine.
  - M10: a Japanese input method has not been seen to work. The text input client passes the table of steps in `tests/platform`, which makes the calls an input method makes and publishes frames between them, and a real input method needs a person (check 1 below).
  - M10: animation paced by a Mac display's refresh has not been seen. The test Mac's display slept throughout, no display link can be made then, and the host's 50 ms timeout paced every animation, as it should.
  - M11: "Examples run on Wayland (GNOME)" was checked under a headless weston only. A person checks GNOME with the Linux steps below.
- Checks that only a person can make, not made yet:
  - M7: a visible window starts, and nothing flashes when it moves to the hardware device, about 0.2 s after it appears. The tests watch a cloaked window only.
  - M5: a Japanese input method shows its composition underlined and its candidate window at the caret; `@` types on a German layout while a `ctrl-alt-q` binding exists; `ctrl-z` undoes on a Russian layout. Tests reach the input-method code only through synthetic window messages.
  - M5 and M6: copy and paste through the system clipboard. No test reads or writes it. `tests/platform/clipboard` is a program a person runs to check it.
  - M6: resting the pointer on the maximize button shows the Windows 11 snap layouts. A test checks only that the button answers `HTMAXBUTTON`.
  - M7: text stays sharp after a window is dragged from a 100 percent to a 150 percent monitor, and a continuous resize shows no black or stale edges.
  - M9: a real device loss. Recovery is tested with simulated losses only, because a driver reset would hit every program on the machine.
  - The Windows folder dialog, which no test shows because it would appear on the desktop. One step: from `app/`, run `odin run tools/task -collection:canopy=src -collection:odgx=vendor/odgx/odgx -out:build/task.exe -- build`, start `build/canopy.exe --sample 2000`, press Ctrl+O, and check that the graph stays drawn when the dialog is dragged over it, that choosing this repository's folder loads it, that Ctrl+O and Cancel leave the graph as it was, and that with the dialog open again `taskkill /im canopy.exe` from another terminal ends the program at once and takes the dialog with it. The tests run the same path with a loop in place of `Show`. `tests/platform/dialog_desktop`, which the task runner does not run, runs the real dialog on a desktop of its own that nobody sees, and checks that its loop runs the modal timer and that a close of the owner, `dialog_close`, and `destroy` from a frame end it. So this step checks what neither can: that the dialog draws over a window that keeps drawing, that a chosen folder comes back as its path, and that `taskkill` reaches it. To rerun that program from `odgx/`: `odin build tests/platform/dialog_desktop -collection:odgx=. -out:build/dialog_desktop.exe`, then `build/dialog_desktop.exe`, which prints PASS or FAIL.
- Decided by the owner on 2026-11-18: text from the portable rasterizer is crisp enough at 100 percent, so M2b is not built. The comparison was the specimen next to the same strings drawn through DirectWrite the way Zed draws them, at 100 and at 150 percent. DirectWrite is visibly crisper at 12 and 14 px at 100 percent, and the two are close at 150 percent.
- Decided by the owner on 2026-11-18: the first frame does not wait for the hardware device. It is drawn on the software device (section 6, item 9).

**Checks that only a person at a Mac can make, not made yet.** Build first, from `odgx/`, with Odin on `PATH` as [CONTRIBUTING.md](../CONTRIBUTING.md) describes:

```
mkdir -p build
odin build examples/workbench -collection:odgx=. -out:build/workbench
odin build examples/graph_view -collection:odgx=. -out:build/graph_view
odin build examples/hello -collection:odgx=. -out:build/hello
```

1. A Japanese input method. In System Settings, Keyboard, Text Input, add Japanese Romaji. Run `build/workbench`, click "Filter symbols", and switch the input source to Japanese. Type `kana`: the field shows かな underlined at the caret, and the candidate window sits just below the caret. Press Space to convert and Enter to commit: the field holds the converted text and nothing is underlined. Type `ka` and press Escape: the composition disappears and nothing is inserted. Switch back to ABC afterwards.
2. The traffic lights. Run `build/workbench`. The three lights sit inside the dark title bar, centered on its height, about 12 points from the left edge, left of the workbench's own content. Resting the pointer on them shows their symbols. The yellow light minimizes and the Dock restores the window, the green light zooms, and the red light closes the window and ends the program. A double click on an empty part of the title bar zooms, and dragging it moves the window.
3. A visible live resize. Run `build/graph_view` and wait for the graph to load. Drag the window's bottom right corner in circles for five seconds. The graph follows the edge in every frame, with no black or stale strip at the right or the bottom edge.
4. A drag between displays. With a second display at another scale (a Retina panel and a display at 100 percent), run `ODGX_TRACE=1 build/hello` and drag the window from one display to the other. The label and the button are sharp on both, and the trace prints a frame with `why=Window` when the window arrives. Then rest the pointer on the button: the frames of its fade are one refresh of that display apart (16.7 ms at 60 Hz) in the `at=` column.
5. The clipboard. Run `build/workbench`, press Cmd+Shift+P, type `close`, press Cmd+A and Cmd+C, press Escape, click "Filter symbols", and press Cmd+V: the field holds `close`. Copy a word in another program and paste it into the field the same way.
6. A visible start. Run `build/hello`: the window appears with its Dock icon and takes the focus, without a white or black frame first, and moves to the hardware device about 0.35 s later with no flash.
7. The cursor of a window that is not key. Run `build/workbench`, then click a window of another program so that the workbench is not key. Move the pointer over the "Filter symbols" field: the I-beam shows. Move it onto the other program's window and back: the I-beam shows again.
8. An idle display link. With the display awake, run `build/hello` and note its process id with `pgrep -n hello`. Rest the pointer on the button and take it away, so the fade runs and ends. Then run `top -l 5 -s 1 -pid <id> -stats pid,cpu,idlew`: after the fade, the `IDLEW` column grows by no more than a few per second, where a link that kept firing would add about one per refresh.
9. A held key. Run `build/workbench`, click "Filter symbols", and hold the E key for two seconds: `e` repeats in the field, and no menu of accented letters opens. In another program the same key still opens the menu, unless the system's own setting turns it off. `defaults read -g ApplePressAndHoldEnabled` prints the same before and after the run.

**Checks that only a person at a Linux desktop can make, not made yet.** Each starts from `odgx/` in a checkout on a machine with Nix, after `nix-shell tools/linux/shell.nix --run 'bash tools/linux/build-odin.sh ~/odin'` and `nix-shell tools/linux/shell.nix --run 'odin run tools/task -collection:odgx=. -out:build/task -- examples'`. Run each program inside `nix-shell tools/linux/shell.nix`, and on a machine with a GPU run `unset LIBGL_ALWAYS_SOFTWARE GALLIUM_DRIVER` in that shell first, or every window draws on llvmpipe.
1. GNOME on Wayland. Sign in to a GNOME session on Wayland and run `ODGX_TRACE=startup build/workbench`. The trace names the device, and the window shows the workbench with its own title bar. Drag the title bar: the window moves. Click maximize, then restore, then minimize: each acts once. Drag each edge and corner: the window resizes, and the content follows without black edges. Type in the filter field, and press `ctrl-shift-p` for the palette.
2. GNOME on Xorg. Sign out, choose "GNOME on Xorg" at the sign-in screen, and repeat step 1.
3. Fractional scaling. In GNOME on Wayland run `gsettings set org.gnome.mutter experimental-features "['scale-monitor-framebuffer']"`, sign out and in, set Settings, Displays, Scale to 125 percent, and run `build/workbench` again. Text is as sharp as at 100 percent, and the title bar's buttons answer where they are drawn.
4. A drag between displays of different scale. With two displays at 100 and 150 percent, drag the workbench from one to the other. The text stays sharp on the second display, and `ODGX_TRACE=1` prints a frame for the scale change.
5. An input method. Install and enable IBus with a Japanese engine (Mozc or Anthy) in Settings, Keyboard. In `build/workbench`, click the filter field, switch to Japanese, and type `nihon`. The composition shows underlined in the field, the candidate window opens at the caret, and Enter commits 日本. Switch the layout to German and type `@` with AltGr+Q. Switch to Russian and press `ctrl-z` in the field: it undoes.
6. The clipboard. In `build/workbench`, select a symbol and press `ctrl-c`, then paste into a terminal: the symbol's name arrives. Copy a line in the terminal and paste it into the filter field.
7. Pacing. Run `ODGX_TRACE=1 build/graph_view` and pan with the mouse held down: the trace shows one frame per refresh of the display, not more.

**Known limits.** These hold for the code described above.
- Text that mixes directions in one line is laid out wrong. A right-to-left label is drawn from the left edge of its box. The arrow keys in a `Text_Field` move the caret in byte order, so in right-to-left text the left arrow moves it to the right.
- A `Text_Field` holds one line of at most 512 bytes. Undo steps back one edit at a time, a typed character is usually an edit of its own, and the field keeps eight states, so undo reaches back at most seven edits.
- A `Text_Field` drops CR and LF from pasted text and puts nothing in their place, so `a`, CR LF, `b` pastes as `ab`. It keeps U+0085, U+2028, and U+2029, which take no room and draw nothing.
- Each atlas's glyph table holds 24,576 glyphs (a glyph at one size and one subpixel phase counts once), and its size cannot be set. When one frame needs more than that, or more than the atlas's pages hold, the glyphs that do not fit are not drawn, and nothing reports them. The next frame that runs empties the atlas, and every later frame of a window that keeps running frames rasterizes that text again.
- stb_truetype allocates with the C library's `malloc` and reports no failed allocation. A coverage glyph whose rasterization ran out of memory is cached blank until its page is evicted. stb_truetype does not check its allocations for a distance-field glyph at all.
- A rectangle's border width and corner radii scale with its transform. A node border in a retained layer under a zooming camera grows thicker as the camera zooms in. Lines keep their width in target pixels.
- Every failed Direct3D call in a frame counts as a lost device. The host recreates the device whatever the cause, and when the failure repeats, `host.run` returns `Device_Lost` after three attempts.
- `ui.Waker` holds one word. A ring that arrives after its window closed and a new window took its slot runs one frame of the new window.
- A `ODGX_SCRIPT` drives only the first open window. Its format has no right or middle button, no modifiers on pointer and scroll commands, no pinch, no wait for idle, no resize, and no input-method commands. Commands that fall due in one tick share one frame.
- A scripted click on a caption button runs no window action on Windows, because `ui` leaves caption clicks to the OS. So a script cannot maximize, minimize, or close a window through its title bar.
- A file or folder dialog runs only on Windows. It has no file type filter, no save dialog, and no default file name. A scripted run answers with one path, so a script cannot choose several files. A hidden run with no script leaves a request waiting forever.
- While a file dialog is open, frames run on the ticks of the modal timer, as in live resize. A live resize of another window while the dialog is open also runs a tick from each `WM_SIZE`, and the host's `in_tick` guard keeps those frames from nesting. A timer tick comes every 15.6 ms at the system timer's default resolution, so a wake runs its frame about 15 ms after the ring, and an animation draws at most one frame per tick, about 64 a second, whatever the display's rate. A window whose display sends no refresh waits for the 50 ms refresh timeout, rounded up to a tick: 62 ms apart, measured.
- A hidden window cannot leave the minimized state. A scripted run that minimizes its window under `ODGX_HIDDEN=1` and then queues input never reaches its `quit`, because the queued events wait for a frame that a minimized window does not run.
- With `ODGX_CAPTURE` set, the host writes every presented frame as a PNG inside the loop. In a debug build one 1920 by 1200 PNG takes about 850 ms, so fades and script waits stretch while capturing.
- Every window's frame and system menu are dark, because `Window_Desc` has no choice of light or dark. A wheel line scrolls a fixed 20 logical pixels.
- When DirectComposition cannot be set up, a window gets a swap chain of its own and the host prints a warning. Such a window shows what the OS paints at its edges during a resize. No test forces this fallback.
- Each call of `gpu.capture_list` creates a device with the full default atlas arrays, about 40 MB.
- Without `-define:ODGX_SIMULATE_DEVICE_LOSS=true` the device-loss tests in `tests/host` and `tests/gpu` log that they skipped, and pass. The task runner's `test` does not set the define.
- The move to the hardware device waits for the new swap chain to be ready, for at most 100 ms per window, and the loop is blocked meanwhile. Over fifty moves it took 4 ms on average and 26 ms at most.
- A window that is minimized when the hardware device becomes ready keeps the software device alive until it is restored and presents.
- A program that is closed while the hardware device is still being created waits for that driver call to end before it exits, about 200 ms on the development machine.
- Where DirectComposition cannot be set up, the move to the hardware device is a recovery, and the window can show the brief gap that a recovery shows.
- No test runs on a machine with no hardware device or with two GPUs. A stand-in that makes the creation fail showed that the program stays on the software device and says so once.

On macOS these hold as well:
- Metal has no software device. `Adapter.Software` makes a second device on the same GPU, so the software-first start moves each window from one Metal device to another, and `gpu.capture_list` draws on the GPU, which is what `golden/metal/` records.
- Metal reports no lost device on Apple silicon, where the GPU cannot go away. The backend counts a command buffer that ends in an error as a lost device, and the host recovers from it as from a Direct3D loss. The removal of an external GPU, which Metal reports with `MTLDeviceWasRemovedNotification`, is not watched. Recovery is tested with simulated losses only. A build with `-define:ODGX_SIMULATE_DEVICE_LOSS=true` also gets `gpu.simulate_failed_command_buffers` on macOS, which fails a command buffer at the point where Metal reports a real failure, when the CPU waits for it.
- Before the CPU writes a frame's tables, atlas pages, or retained layers, it waits for the command buffer it committed last. So the CPU and the GPU never work on two frames at once.
- The refresh signal is a `CVDisplayLink` per window. `CAMetalDisplayLink` is not used. With no active display no link can be made, and the host's timeout paces animation. After eight refreshes in a row that answer no request, the link asks to stop, and a run loop source stops it on the main thread while the loop waits. No test runs a real link over SSH, so check 8 above is for a person.
- The program has no menu. Cmd+Q, Cmd+H, and Cmd+W do nothing unless the application binds them. AppKit sends the release of a key pressed with Cmd to nobody, so the platform sends it to the key window itself.
- The text input client publishes no text, so an input method cannot reconvert text that was committed, and `characterIndexForPoint:` answers that no character is under the point.
- The text input client answers from one record per window, which its calls change at once and each frame's published state feeds. It takes a frame's selection only once the frame has handled the last text or composition event the platform sent, as `Ime_State.handled_serial` says. A frame that names another field ends the composition, unless the composition began after the last event the frame handled, and then the composition moves to that field with the UI. A click on the window during a composition commits it where it stands before the click arrives, as in other text fields on a Mac, so the click moves the caret in text with no composition.
- The text input client cannot replace a range of a field's text, because `ui` has no event that does. When an input method asks to replace a range that is neither the composition nor the selection, its text goes in at the selection, so a person would see the new letter next to the one they meant to replace. The accent menu of a held key asks that, so the platform registers `ApplePressAndHoldEnabled` as false for its process at start, and a held key repeats instead of opening the menu. Nothing is written to the system's defaults (check 9 above).
- The text input client knows only the caret's rectangle. `firstRectForCharacterRange:` answers it for any range and gives the caret's own range, the empty range at the end of the selection, as the range it answered for. So the candidate window sits at the caret and not under the clause being converted.
- A click in a region the application published as a close button gives ordinary pointer events, because a Mac window closes through its own traffic lights.
- The double-click interval comes from the system's setting, while the drag threshold and the caret's blink come from the UI's defaults.
- A hidden window keeps its minimized and maximized state itself. Its maximize takes the visible frame of the main display.
- `ODGX_SCALE` sets the scale of every window on macOS only. It exists so that a capture can be taken at a set scale on a Retina display.
- The macOS tests of `platform` and `host` run their own test program again, because AppKit needs the main thread and `core:testing` runs every test on a thread of its own.
- The Metal library is built for macOS 13 and later. It has run only on macOS 27.2.1 on an M2.

On Linux these hold as well:
- The refresh signal is a clock at the display mode's rate, not a vertical blank (section 1.1). A window whose swap does not wait for its display, such as a hidden one, is paced by the clock alone. As on Windows, only a pump given the signal waits on it. Unlike Windows, one pump spends every signal it was given that is due when it ends: on Windows a wait ends for one signal and leaves the others set, so with two windows whose refreshes are both due the next pump returns at once for the second, where on Linux it waits. A host that checks every window after a pump, as `host` does, draws both either way.
- No OpenGL context is current between two calls into the GPU backend: each call makes its context current and releases it, so that an offscreen device and the window's context can take turns on one thread. A frame of the host switches once for its render, once more when it uploads glyphs, and once for each retained layer it writes. The cost of a switch has not been measured on a hardware driver.
- An atlas upload made before a device's first surface is kept in a CPU copy of each page it reaches until that surface binds the device, 4 MB for a page of the default mono atlas, and a retained layer synced before it keeps a CPU copy of its instances.
- Every window draws through the platform's one OpenGL context. A device bound to it by its first window surface refuses an offscreen surface, and a device bound to an offscreen surface refuses a window surface, with `Surface_Failed`.
- The first frame waits for the OpenGL context, because there is no second device to show it with. In debug builds `platform.init`, which creates the context, took 67 to 392 ms under Xvfb and 132 ms under headless weston on the NixOS machine, in three runs.
- A real lost OpenGL context is not detected. The context is created without the robustness extension, so a driver reset reports no loss, and the window may stop drawing until the program restarts. The host's recovery itself works on Linux: a simulated loss recreates the device in the platform's context and draws the same frame.
- The shader filters atlas texels with four fetches and 8-bit weights, and computes each sprite's uv plane itself, as the reference renderer describes both, because GL leaves them to the driver. That costs three more texture fetches per glyph pixel than a sampler would.
- SDL3 reports no double-click time, caret blink rate, drag threshold, or wheel setting, so the defaults of `ui.OS_Settings` apply, and a wheel notch scrolls 60 logical pixels.
- A hidden window takes the size of its emulated maximize from the platform, not from SDL, because SDL may not apply a size to a window that is not mapped on Wayland.
- On a headless Wayland compositor SDL's decoration library prints a GTK warning for every window with system chrome, because the compositor has no seat. It does no harm.
- `tests/gpu` takes about 2.5 minutes on llvmpipe on the 8-core machine.

| # | Builds | Done when |
| --- | --- | --- |
| M0 | Done. Odin and the MSVC C++ build tools are installed. Every package and example type-checks for all three OS targets, and the examples link. `tools/task` runs the checks, the tests, and the example builds. The workbench example embeds the Lucide icon font | `odin run tools/task -collection:odgx=. -- check` exits 0 |
| M1 | `draw`; the D3D11 backend (an HWND swap chain, which since M7 is the fallback when DirectComposition cannot be set up); a minimal Win32 window; the Rect and Shadow kinds; `gpu.capture_list` on WARP; `gpu.reference_render`, the CPU reference renderer, for the same two kinds | `examples/rects` shows rounded rects, borders, and shadows; `odin test tests/gpu` matches `golden/d3d11/rects.png` within ±2 per channel, and the WARP capture and the reference render of the same list agree within the same ±2 |
| M2 | `text`: Font_Set, kb shaping, stb coverage, atlas, uploads, the Glyph kind in the D3D11 shader and in the reference renderer | Captures of `examples/text` at 100, 125, 150, and 200% match goldens and the reference render. Unit tests cover shape-cache keys, line breaking, fallback to a second face, skyline packing, and page eviction. **Decision gate:** the 100% capture goes to the owner next to the same strings in Zed. The strings include a line of Chinese and a line of Japanese at the UI size, because small ideographs are where an unhinted rasterizer shows first. "Crisp enough" skips M2b. The owner answered "crisp enough" on 2026-11-18. The comparison used the same strings drawn through DirectWrite the way Zed draws them, because the monitors of the development machine run at 150%, where Zed does not show its 100% look |
| M2b | Not built, because the gate said "crisp enough". It would be the DirectWrite rasterizer behind the Rasterizer port (`dwrite_bindings_windows.odin`, `raster_dwrite_windows.odin`) | The same captures with `raster = .Native`, accepted by the owner. Goldens for the native rasterizer live beside the portable ones. Headless tests are unchanged |
| M3 | The headless `ui` core: Context, ids, State_Table, div and label, layout, paint; `uitest` with `dump_tree`; the frame's allocation rule (`Context_Desc.checks`) | `odin test tests/ui` covers Fit, Grow, Percent, min and max, wrap before height, truncation, clipping, the duplicate-id assertion, and eviction. hello's `dump_tree` matches a checked-in outline. The tests run with checks on, so layout and paint run under a panic allocator: a heap allocation inside a frame fails the test that caused it |
| M4 | Routing against the previous frame's `Routing_Snapshot`, signals, Paint_Delta with real-time fades, the settle pass and the settle check, `ui.request_frame_at`, button; `host` on Win32 and D3D11 | `hello.odin` runs and counts clicks. A uitest test clicks the button. `ODGX_TRACE` shows zero frames during 10 s idle and one presented frame per click. A uitest test asks for a frame 150 ms ahead, moves the clock, and sees one frame at that time and none before it. A test whose build is deliberately not repeatable fails with an `Unsettled` finding that names the call site |
| M5 | Keymap, contexts, bubbling, focus order and scopes, Tab; `text_field` with edit operations and clipboard; key events that carry their text; on Win32, key names by layout, AltGr, and IME; the `Unnamed_Control` finding | Unit tests: chord parsing, innermost-wins, pending chords with timeout, edit operations. A press with Ctrl and Alt that carries text is typed and fires no `ctrl-alt` binding; the same press without text fires it. A headless typing test, and one that sends an IME composition and its commit with `uitest.send`. Manual: a Japanese IME composition is underlined and its candidate window sits at the caret (capture attached); `@` types on a German layout while a `ctrl-alt-q` binding exists; `ctrl-z` undoes on a Russian layout |
| M6 | Layers, Popup, context_menu, modal (scrim, focus trap and restore), tooltip deadlines, uniform_list, list_item, tabs, title bar with hit regions; a run of scrolls keeps its target | `workbench.odin` runs; `headless_test.odin` passes. Scrolling 100,000 rows stays under 2 ms CPU per frame in the trace. A uitest test scrolls an inner list to its end within one run and the list around it does not move; a scroll after the latch time moves it. Hovering the maximize button shows Windows 11 snap layouts |
| M7 | Per-monitor DPI changes, live resize through the modal tick, the DirectComposition swap chain, animation paced by the refresh of each window's display (`platform.window_refresh`), first frame before show, startup trace; the first frame is drawn on the software device while a worker thread creates the hardware D3D11 device, and every window then moves to the hardware device without a gap in what it shows | Text stays crisp after a drag from a 100% to a 150% monitor (captures of both). A continuous resize shows no black or stale edges (screen recording). A uitest test calls `uitest.resize` with a new size and a new scale, and a list shows its new rows in that same frame. `ODGX_TRACE=startup` reports first present under 150 ms on the development machine |
| M8 | Canvas recording, the retained store and its sync, the Line and Glyph_Sdf kinds in the shader and in the reference renderer, the camera, waker and loader thread, label limits | `graph_view.odin` pans and zooms 50,000 nodes and 150,000 edges at the display rate, under 4 ms CPU per frame, while the loader streams. A uitest test hovers a known node and asserts the application's hovered index |
| M9 | `ui.open_window`, per-window wakers, simulated device loss (`-define:ODGX_SIMULATE_DEVICE_LOSS=true`) | Two windows animate independently. A forced loss recovers within one frame, and a capture after recovery matches the one before. A loss that comes back at each of the three recovery attempts makes `host.run` return `Device_Lost` instead of spinning |
| M10 | Built on 2026-11-25. macOS: the AppKit platform, the Metal backend, `ui.metal`. The Japanese input method waits for a person | Examples run; Metal goldens pass, and Metal captures agree with the reference renderer; Japanese IME works |
| M11 | Built on 2026-11-25. Linux: the SDL3 platform, the GL 3.3 backend, the vendor libraries built, a Nix shell for the toolchain | Examples run on Wayland (GNOME) and X11; goldens pass on llvmpipe, and its captures agree with the reference renderer. Met under Xvfb and a headless weston; GNOME waits for a person |

Canopy's own work (tree-sitter parsing, graph layout) can run alongside from M8. It has not started, and it is not listed here.

**Not scheduled yet.** Each of these fits the design as it stands and waits for a caller that needs it:
- *A drawing helper for large canvases.* The graph example carries about 150 lines of its own spatial grid, picking, and label level-of-detail. Once that code has settled inside Canopy, it can move into an optional package on top of retained layers (a sealed, spatially indexed drawing with hit keys, as one of the rejected designs proposed). Extracting it before it has a second user would be guessing.
- *Styled text runs* (per-range color and weight) for a code preview, and a multi-line editor.
- *Images* (section 5, question 13).
- *An accessibility adapter.* Every frame already carries role, name, rect, focus, and available actions per box. The likely route is AccessKit: a C library with adapters for UI Automation, NSAccessibility, and AT-SPI behind one tree format. An Odin binding for it exists and has not been evaluated.
- *Save dialogs and file type filters* for the file and folder dialogs, which exist on Windows as a request and a later answer. The macOS and Linux ports need `dialog_open` too.
- *A helper for latest-wins background requests,* such as a filter box that searches 100,000 symbols off the main thread: a debounce on `ui.request_frame_at`, one request in flight, stale answers dropped, one wake per answer. It needs only the timer and the waker, so it can be an optional package or stay in the application.
- *Hot reload* of the application as a DLL. The host owns the loop and all application state lives in application memory, so a reload only resets visual leftovers.
- *Native Wayland,* replacing SDL3 on Linux behind the same `platform` interface.
- *A text event that replaces a range* of a field's text. With it the macOS text input client could honor the replacement range an input method sends, which would let the accent menu of a held key stay on and let an input method reconvert text that was committed.

---

## 4. Testing, and seeing what was rendered

- **Pure unit tests, no I/O** (`tests/`):
  - `draw`: instance packing, the list hash, retained dirty ranges, camera math.
  - `text`: cache keys, wrapping, caret and hit positions, packing, eviction, fallback.
  - `ui`: id derivation; the slot table; every layout case; the router (hover stacks, `Block`, press and release and click, drag threshold, scroll chaining and scroll runs, the wheel turned sideways by Shift, the axis a run holds to, outside-press dismissal, typing against bindings with AltGr); keymap matching and bubbling; focus scopes; settle-pass triggers; scheduling outputs, the application's timer included; text-field edit operations.
- **Behavior tests through `uitest`**, like `examples/workbench_test`. They drive real application builds with synthetic input on a clock that moves only when the test moves it, and they assert on application state and on the semantic tree (role, name, text, rect, focus). They run on every OS with identical results, because shaping and rasterizing are the same everywhere and the harness uses only embedded fonts. `uitest.resize` changes the window's size and scale. `uitest.send` queues any event the platform could deliver: an IME composition, an AltGr press, a file drop.
- **Checks built into the frame** (`Context_Desc.checks`: on in debug builds, and always in `uitest`). Each reports a `ui.Finding` with the call site to fix. The host prints a finding once per call site; in `uitest` a finding ends the test.
  - *The settle check.* When a build pass comes out settled, the frame is built once more, and the two trees and what each canvas recorded are compared. A difference is an `Unsettled` finding, except in a frame that reached a limit, where the limit may have cut the two passes at different places. This is the test of the rule that a build procedure be repeatable (section 1.4), which every behavior test now runs for free.
  - *The allocation rule.* Route, layout, and paint run under a panic allocator, so a heap allocation inside a frame stops at the line that made it. The application's own build is exempt.
  - *Unnamed controls.* A box that can be tabbed to and activated but has no name is an `Unnamed_Control` finding: a screen reader, a test, and a script would all have nothing to call it. A scroll view that is a tab stop and has no name is one too.
  - *Unanchored floats.* A box placed by an anchor (`Float_Below`, `Float_Beside`) that is not built in the frame, or that layout reaches after the box, is an `Unanchored_Float` finding. Such a box goes to the window's top left corner, which nothing reported before.
- **Golden images.** `gpu.capture_list` renders a self-contained list (`uitest.last_draw`) on a fresh offscreen device. That is WARP on Windows, llvmpipe on Linux, and Metal on macOS. The pixels are compared with PNGs under `tests/gpu/golden/<backend>/` and `tests/text_render/golden/<backend>/`, allowing ±2 per channel. `odin run tools/task -collection:odgx=. -- goldens` regenerates them on purpose.
- **The reference renderer.** `gpu.reference_render` draws the same self-contained list on the CPU, with the formulas of the shader contract written out in Odin. Tests compare each backend's capture with it, within the same ±2. A golden shows that one backend still draws what it drew before. The reference shows that the three hand-written shaders agree with one description, and which of them is wrong when they do not. It also produces a PNG on a machine with no GPU and no software adapter.
- **How an agent sees what was rendered:**
  1. `uitest.dump_tree`: an indented outline of the frame. Role, name, rect, and state per box, readable without a GPU.
  2. `uitest.dump_draw`: one line per instance.
  3. `gpu.capture_list` or `gpu.reference_render`, and `core:image/png`: a PNG of any headless frame, with a GPU or without one.
  4. The real application with `ODGX_CAPTURE=<dir>`: the host writes every presented frame of each window as `<dir>/<window>-<frame>.png`, read back from the swap chain. While a capture directory is set, by `ODGX_CAPTURE` or `host.Desc.capture_dir`, F12 writes the window's presented frame there instead of reaching the UI. `gpu.capture` returns `No_Frame` until the surface has rendered a frame at its current size, as right after a resize; a script's `capture` and F12 then print the error on stderr and go on.
  5. `ODGX_TRACE=1`: one line per frame on stderr with why it ran (`First`, `Input`, `Window`, `Wake`, `Animation`, `Timer`, `Device`), the number of passes, CPU time, whether it presented, and `over_limit` when the frame ran into a limit, then the startup trace. "No frames while idle" becomes a log an agent can read. `ODGX_TRACE=startup` prints only the startup trace: where the time from process start to the first present went, which device drew that frame, how long each device took to create, when the windows moved to the hardware device, and how each window presents.
  6. `ODGX_SCRIPT=<file>`: the host injects events into the first open window from a script, one command per line (`wait 500`, `move 120 40`, `click 210 146`, `scroll 150 400 0 120`, `type close`, `key ctrl-shift-p`, `capture palette.png`, `dialog C:\code\canopy`, `dialog-cancel`, `quit`). Positions are logical pixels in the window. While a script plays, the host ignores real pointer and key input, keeps the clipboard to itself, and shows the window without taking focus. That is end-to-end automation on the real platform and GPU.
  7. `ODGX_RECORD=<file>`: the host writes the real input it receives in that same script format. A bug seen by hand becomes a script an agent can replay.
  8. `ODGX_HIDDEN=1`: no window is ever shown, but every window still runs frames and draws. With `ODGX_SCRIPT` it drives a real program on a desktop someone is using. It sets `platform.Desc.hidden` (section 1.2). `examples/rects` and `examples/text`, which open their window without the host, read it too.

---

## 5. How the design answers the hard questions

**1. Hit testing and overlays.** Paint order decides, not build order. After layout, `collect` records a hit box for every box with senses, in paint order: layer by layer, then tree order. Routing walks that list from the top, collects every box under the pointer, and stops after the first box with `Block`. A press goes to the first box in that stack with `Click`, a scroll to the first that can still scroll that way, and every box in the stack counts as hovered. A run of scrolls then stays with the box it began on, so a swipe is not handed to the parent the moment a list reaches its end, and content moving under a still pointer cannot take the swipe over. A wheel notch with Shift held is turned sideways before the box is picked, so every OS and every box sees the same scroll. A run over a box that scrolls on both axes holds to the axis it began on, and turns only for a scroll that leads the other way by 1.9 times and 6 px.
- A button inside a clickable row paints after the row, so it takes the click, while the row still shows its hover look.
- A disabled control takes a press and clicks nothing, so no box under it is pressed. It has a hit box even when it senses nothing. Hover and scrolls still reach it and the boxes under it, so its tooltip shows and the list it is in scrolls.
- Overlays are boxes in a higher layer, one above the scope that opened them, with tooltips on top. A context menu blocks the pointer over itself and dismisses on an outside press, which it consumes. A modal is a full-window blocking scrim with the dialog on it. While a modal is open, nothing under it takes a key, a click, or a scroll: the scrim blocks the pointer, a run of scrolls ends where it covers the target, and focus under it counts as focus on the modal. A tooltip has no senses, so it neither takes nor blocks input.
- No overlay is built first, and there is no blacklist rectangle.

**2. Frame latency and idle.** Routing reads the hit boxes, focus order, and action handlers of the most recent frame that was built. That is the frame on screen, so a click lands on what the user saw. Those lists are all routing is given: `collect` copies them into a `Routing_Snapshot`, and `route` receives the snapshot and not the frame, so nothing else of the old frame (a pointer that has since gone stale) can be read by mistake.
- *The one exception is deliberate.* When several discrete events are already queued (a shortcut, then typed characters), each is routed against the result of the one before it, and only the last frame of the burst is shown. That is what makes type-ahead work: the shortcut opens the palette and the characters go into it, even though the palette was never on screen in between.
- What would lag (state the application changed partway through the build, hover after a layout shift, a list sized against last frame's height, a scroll position past the end of content that just shrank) is caught by the settle pass. A frame that consumed input, saw its hover change under the new layout, broke a widget's size assumption, or sent a scroll offset that layout had to correct is rebuilt once, without events, before it is shown. Section 1.4 states what that asks of a build procedure.
- After an input event, exactly one frame is presented, built once or twice. More frames run only while a fade is moving (`Next_Frame.asap`) or a timer is due (`deadline_ns`).
- The UI has settled when the last frame reported neither, no events are queued, and no waker rang. Then the loop blocks in the OS wait with no timeout.
- A frame where nothing changed is normally never run. If one runs (a spurious wake), its hash equals the last presented hash, and the host neither submits nor presents.

**3. Callbacks without closures.**
- A scoped button fills the caller's `ui.Signal`. Its children go inside `if ui.button(cx, "Run", &signal, style) { ... }`. The application handles activation with `if signal.clicked { ... }`.
- *Hover and pressed looks:* data on the style, `hover = {bg = ...}` and `active = {...}`. The framework resolves and fades them after layout, and the type allows color changes only.
- *A virtualized list:* `uniform_list` writes `state.visible`, and the caller loops over those rows. There is no row callback.
- *Custom drawing:* `ui.canvas` records `Canvas_Item` data (rects, lines, shaped runs, retained layers) in canvas or world coordinates, and paint splices it in once the canvas's final rect is known.
- The only procedure values in the API are the per-window build procedure and the waker's contextless ring. The build procedure is typed through `$T`, so applications never cast `rawptr`.

**4. Identity.** A box's `Id` is a hash of its nearest identified ancestor's `Id` and either its explicit `id` (an int, string, or address) or its call site (`#caller_location`: file-path pointer, line, column). Label text never enters it.
- *In a loop,* the box built per iteration passes a stable id (`id = int(sym.id)`).
- *A duplicate in one frame* (only boxes that hold state are checked) asserts in debug builds with both call sites and the parent chain. Release builds salt the second id with its occurrence count and continue, with no report.
- *A box not built for one frame* loses its slot at the end of that frame. That is harmless by construction: slots hold only fades, timers, and the last rect, and everything that matters lives in application state.

**5. State that outlives a frame.**
- `List_State` stores the virtual list's scroll position and selection, and `Scroll_State` a scroll view's position. The tab bar keeps its own scroll offset, in its slot, so it can reveal a newly selected tab.
- Text cursor, selection, IME composition, and undo: `Text_Field`, owned by the application, fixed capacity.
- Open or closed: `Popup`, and application booleans.
- The graph camera: `draw.Camera`, owned by the application.
- A value the application animates: `Tween`, owned by the application like everything else it could read or write. `ui.tween` borrows it for one call and returns its value at the frame clock, so the core keeps nothing of it, and it goes on by the clock while its box is not built. The phase of something that repeats (`ui.cycle`) is read from the frame clock and stored nowhere.
- The fades of hover, press, and focus, the fade of an opening overlay, tooltip timers, caret blink phase, the last rect, and what the last layout did with a scrolled box's offset: the core's `State_Table`, a fixed-capacity open-addressing table allocated once per context. A slot is freed at the end of the first frame its box is not built.

Widgets borrow application state by pointer for one call. The core never keeps a pointer to application memory across frames. Frame memory comes from two arenas that alternate, each freed whole two frames later.

**6. Layout.** Each axis supports `Fit` (the default), `Fixed`, weighted `Grow`, and `Percent`, with minimum and maximum sizes. Containers set direction, gap, padding, alignment, justification, and clipping. A row can wrap onto lines (`dir = .Row_Wrap`, with `line_gap` between the lines), a child can take a place of its own across the flow (`align_self`), and a box can keep an aspect ratio (`aspect`). In-flow children can reserve a margin on each edge outside their painted and interactive rectangles. Layout runs these passes.
1. Widths bottom-up (Fit). A wrapping row measures as one line that holds every child.
2. Widths top-down (Percent, Grow, and shrinking on overflow). A wrapping row has its final width here, so this is where it breaks its children into lines, once their Percent widths are taken, and shares out the space of each line on its own.
3. Text wrap at the final widths.
4. Heights bottom-up. A wrapping row is as tall as its lines.
5. Heights top-down. In a wrapping row a child fills its line, not the row.
6. Positions: flow, line by line in a wrapping row, the scroll offset, floating boxes, and clips. A box that layout scrolls, and every box inside it, is first laid out from its own corner. Layout then measures what the box shows, settles its offset, and places its thumbs, before any rect goes into the window. The boxes outside are placed in one visit.

Each pass is a loop over a pre-order index list, with no recursion.
- *Wrapping text* knows its width before reporting its height.
- *Wrapping rows* keep their lines on the children. The child that starts a line carries a mark (`Box.line_start`), written in pass 2, and a line is the run of siblings up to the next mark. So no pass allocates anything for lines, and a box that does not wrap pays one comparison per pass. A line is as tall as its tallest child, the gap is taken before free space is spread, and `justify`, Grow, and the alignment across the flow work in each line on its own. Only a row wraps: `Direction` has no value for a column that does, because its lines would break by heights, which are known only after every width. A scroll view that wraps scrolls its lines, and does not scroll along them.
- *An aspect ratio* makes one axis follow the other. The height follows the final width, in pass 4, unless it is fixed. Beside a fixed height, a width that fits follows, in pass 1. With any other width beside a fixed height, both are decided and the ratio does nothing. Passes 2 and 5 leave the axis that follows alone, and its own minimum and maximum still bound it.
- *Scrolling content* is a clipped box whose children are offset by the scroll position, which is application state for lists and scroll views. A list clamps its own position, because its extent is virtual. For a `scroll_view` and a tab bar, layout measures what the box shows, keeps the offset inside it in every pass, and moves it to show a box that asked (`scroll_into_view`). The offset layout applied goes back to the application's `Scroll_State` through the box's slot, in the frame's next pass, and only while the application has not written another one. So the frame that is shown is never scrolled past the end. A box that keyboard focus moves to asks the same of the views around it, in the frame the focus moves (question 7).
- *Anchored and floating boxes* (menus, tooltips, modals) are laid out after the base layer, so they anchor to this frame's rects, then flip or clamp to stay inside the window.
- *Pinned boxes* (a badge, a scrim, a resize handle) leave the flow and stay with their parent. `Style.float` holds the placement of every floating box, and `Float_Pin` places one by insets from its parent's rect, in the same layout, in tree order, and inside the parent's clip.

**7. Keyboard.** Focus is an `Id` in the context. Tab follows the previous frame's focus stops in paint order and cycles inside the nearest focus scope. Radio groups, listboxes, and tab strips each contribute one stop. Their navigation keys move between options or tabs. A scroll view contributes a stop only while it holds none, so that the keyboard can reach all of a page that has no control on it, and it then scrolls by the arrow keys, the page keys, Home, and End. When the keyboard moves focus, by Tab or by a request at the priority of keyboard navigation or of modal autofocus while the focus look shows, every scroll view and tab strip around the newly focused box scrolls it into view in that frame's layout. Focus that a press or `take_focus` moved scrolls nothing. After each build pass the core resolves explicit focus or press requests first, followed by keyboard navigation, modal autofocus, and restoration on close. The next pass draws the new focus. A modal traps Tab and takes keys that would otherwise reach a box beneath it. A virtualized field loses focus when its row leaves the built range. The application keymap binds chords to actions, optionally within a named box context. Later bindings win in the same context. The router searches the focused box's contexts from innermost outward and waits for partial chords until a timeout. A press that types goes to a focused text field before any binding.
- *Typing or a shortcut:* the platform attaches the answer to the key event (`Key_Event.text`, the text that press types), and the router does not infer it from the modifiers. On Windows AltGr arrives as Ctrl+Alt, and only the OS knows that AltGr+Q types `@` on a German layout while Ctrl+Alt+Q types nothing on a US one. So `@` is typed, and a `ctrl-alt-q` binding still works where the layout types nothing with it.
- *Which key a binding means:* the key that types that character on the active layout, so `ctrl-z` follows the Z legend on QWERTZ and AZERTY. A layout without Latin letters (Russian, Greek) falls back to the US legend at each position, so shortcuts keep working without switching layouts.
- *Who gets the action:* the innermost box on the focus path that declared a handler (by calling `ui.action` for it) in the previous frame, else the root. That is GPUI's bubbling, decided before the build.
- *Parent and child both handling an action:* the child wins, and build order cannot change that.

**8. Text.**
- Shaping is kb_text_shape on every OS, from `vendor:`.
- Rasterization goes through a port. The portable implementation is stb_truetype: coverage at the exact physical size with four subpixel phases, and SDF for world-space text. The owner judged the 100% capture crisp enough, so no DirectWrite implementation was built (M2b). The port stays open for one, and Core Text uses the same port on macOS.
- Fallback goes through per-logical-font face stacks: embedded faces, then memory-mapped system faces.
- Cached: shaped runs, keyed by (string hash, length, font) and checked against the source text on a hit, size-independent, two generations; and glyphs, keyed by (face, glyph id, size in quarter pixels, subpixel phase, mode), in a fixed table per atlas whose entries leave it with their page's pixels.
- Eviction is a whole page at a time, least recently used, only between frames. A glyph that finds no room on a page or in the table is drawn on the next frame, after the eviction; the frame asks for that next frame itself. When the frame used every page, the next one empties the atlas instead. If one frame's text needs more than the whole atlas, the glyphs that do not fit are skipped, and the frame asks for no other frame for them.
- Atlas uploads are issued on the same GPU command stream as the draws, before them, so a draw already issued never samples pixels uploaded after it.
- *Under continuous zoom,* graph labels are distance-field glyphs at one reference size, so zooming never creates a glyph key. Chrome text never zooms. Labels are skipped below a legible size and capped at 1,500 per frame.
- *Glyphs made ahead.* A distance-field glyph takes up to 1.5 ms to rasterize with stb_truetype, and a frame makes every glyph it draws that is not in the cache. `text.prepare_sdf_glyphs(s, characters, font, count)` makes at most `count` of the glyphs of `characters` that are not in the cache, in order, and returns how many distinct glyphs are still not there and could still be made. A glyph it could not make, too large for a page or with nothing to draw, is not counted again until the atlas resets a page, and a count of zero or less makes nothing and returns 0, so a caller that calls until 0 always ends. An application that draws world-space names calls it once in each frame that runs anyway, such as the frames of a load, until it returns 0, with a count that keeps those frames under budget. It shapes each character alone, so a glyph that a name shapes differently in context, such as a part of a Lilex ligature, is made when the name is drawn. It asks for no frame and takes nothing from the raster budget. A glyph made ahead is packed only where the atlas still keeps a page that holds no glyph, so it never takes the room of a glyph a frame draws, and with one page nothing is made ahead. It does not mark its page as used, so the frames that draw still decide what to evict. When the atlas or its table has no room it stops and returns 0, and keeps what it made before it stopped. A frame that makes a glyph writes to the atlas, and while the software device draws, such a frame waits for it to finish the previous frame (section 3). Canopy, which starts on the software device and has no frames of its own to spare then, had worst frames of 45 to 60 ms with this call instead of 9 ms without it, so it does not make glyphs ahead yet.

**9. The graph canvas.**
- *Nodes and edges* are two retained GPU layers of `draw.Instance` (rounded rects, and lines with a width in screen pixels), built on the loader thread and copied into the store in bounded batches. A frame draws them with one `Cmd_Retained` each under the camera's `Xform`, so panning and zooming are a transform change with no per-node CPU work.
- *Labels* are immediate distance-field glyph instances for visible nodes only. The application finds them with its own spatial grid, which it also uses to hit-test the node under the cursor.
- *The framework provides* the canvas box (input, clip, a place in paint order), retained layers with CPU-copy recovery, the camera math, shaping that runs on any thread, and the waker.
- *The application owns* the graph, its layout, the camera, the spatial index, the loader thread, and level of detail.
- *A stated limit.* Layer coordinates are 32-bit floats, so on-screen error grows with distance from the world origin times zoom. Keeping that product under 2^21 holds the error to a quarter pixel: at 8x zoom that is 262,144 world units from the origin, several times the extent of a 50,000-node graph centered on it. Debug builds assert the bound when a layer is drawn, where the actual zoom is known. A product that outgrows it gets a 64-bit origin per layer; the instance format does not change.

**10. Loop ownership.**
- *Who owns it:* the host. The application supplies a typed build procedure per window.
- *The Windows modal resize loop:* a timer started at `WM_ENTERSIZEMOVE`, plus `WM_SIZE` and `WM_PAINT`, call back into the host's ordinary `tick`, which renders and presents the resized window before returning. Frames cannot nest: pump never runs inside a frame, window actions run after it, and a tick that arrives while one is running only marks the windows due.
- *A background thread* calls `ui.wake(waker)`, which sets the window's bit atomically and signals the platform's wake object. The data goes through the application's channel, drained a bounded amount per frame, with `ui.request_frame` while more is queued.

**11. Context passing.** An explicit `^ui.Context` parameter, named `cx` after GPUI.
- *Not the implicit Odin `context`:* invisible, it vanishes in `proc "c"` callbacks, and any callee can override it.
- *Not a thread-local:* RAD's "select the state first" step is a known way to build into the wrong window.
- *Two windows* are two Contexts, owned by the host's window slots. They share the text system, theme, keymap, and retained store, all main-thread only. Their frames run one after another, never at once.

**12. Shaders.** One hand-written source per backend: HLSL, MSL, and GLSL 330, about 300 lines each, implementing one documented contract (section 1.1). HLSL is compiled offline to DXBC by `tools/task shaders` and embedded with `#load`; the blobs are checked in and verified against the source hash. MSL is compiled to a `.metallib` on macOS builds. GLSL is compiled by the driver at startup. Per-backend golden images keep the three in agreement.

**13. Icons and images.** An icon is a glyph: a `ui.Icon` is one codepoint in the `Icons` font stack, shaped, rasterized, cached, and tinted exactly like text, crisp at every DPI, with no SVG rasterizer.
- *The framework ships no icon set.* Which icons an application uses is part of its look, so the application supplies an icon font (`host.Desc.icon_font`) and names its own codepoints. That also keeps application icons (a function, a git branch) out of the library.
- Window controls, tab-close buttons, chevrons, and check marks use caller-supplied content. The workbench draws its caption glyphs with `ui.canvas`. [Workbench window chrome](../examples/workbench/window_chrome.odin)
- *Images are not in the first version.* The renderer has the pieces (an RGBA atlas and the `Image` instance kind), but there is no call yet to register a picture or place one in a layout. That call is designed when a caller needs it; decoding would go through `core:image/png`.

**14. Errors.**
- *Values the caller handles:*
  - startup: `host.Error`, a `#shared_nil` union of `platform.Error`, `gpu.Error`, `text.Error`, `ui.Error`, and `host.Script_Error` (no display, no adapter, a window or swap chain that fails, out of memory, a `ODGX_SCRIPT` that cannot be read or parsed);
  - `text.Error` from loading fonts (only a corrupt embedded font fails; missing system fallbacks are listed in `Font_Set.missing`), and `Out_Of_Memory` from `text.system_init`, also when an allocation fails while the shaper parses a font;
  - `ui.Keymap_Error` from a chord that does not parse (keymaps may come from user files);
  - `draw.Error` from creating a retained layer;
  - `host.run` returns an error when the GPU device stays lost after three recoveries in a row.
- *Handled inside:*
  - Device lost: the host recreates the device and surfaces and re-uploads from the CPU copies. Attempts are bounded (three in a row, with a growing pause), then `run` returns.
  - Atlas or glyph table full: the glyph is drawn on the next frame, after the least recently used page is evicted, and the frame asks for that frame itself.
  - Raster budget spent: the glyph completes next frame.
  - An occluded window: not rendered.
- *Limits (boxes, depth, slots, instances per frame, draw commands, and the clip and transform tables).* Reaching one usually means a list is not virtualized. Debug builds assert, with a message naming the limit and what raises it. Release builds drop what does not fit, keep running, and report it in `Frame_Result.over_limit` (`Limit.Clips` and `Limit.Transforms` for a full table), so a shipped application degrades instead of stopping. The host's frame trace prints it.
- *Findings, in checking builds:* a build procedure that is not repeatable, a control with no name, and a box placed by an anchor that has no rect. They are reported with a call site in `Frame_Result.findings` and not asserted, because the frame they describe was still built and shown correctly.
- *Assertions, because these are programmer errors:*
  - a duplicate id (debug builds);
  - a nested frame (`ensure`); a nested tick does no work and marks the windows due instead (section 1.4);
  - writing past a retained layer's capacity, or drawing a layer too far from the world origin for the zoom;
  - a canvas drawing procedure outside a canvas;
  - a stale retained handle;
  - an `Xform` with zero scale.

---

## 6. Decisions still open

These are the owner's to make. Each has a default the plan proceeds on until told otherwise.

1. **The mechanism itself.** The plan keeps the RAD Debugger's immediate mode: the application rebuilds the window every frame and reads what happened from return values. The independent reviewer of the three candidate designs preferred the other whole shape, GPUI's retained model carried into Odin (application state in framework-owned entities, `notify` to invalidate, handler procedures registered per element). Its case is stricter ownership and commit rules; its cost in a language without closures is a separate handler procedure, a registration call, and a tag for every interaction. `rationale.md` records both sides. *Default: immediate mode.*
2. **Text at 100% scale.** Decided on 2026-11-18: crisp enough. The portable rasterizer stays, M2b is not built, and the Rasterizer port stays open for DirectWrite. The question was whether the portable rasterizer is crisp enough next to Zed, or whether DirectWrite goes in right after the text milestone.
3. **The library's name.** Decided on 2026-11-19: `odgx`.
4. **Icons.** Decided: Lucide, under the ISC license. The workbench example embeds the font from the `lucide-static` package and names the codepoints it uses. The framework still ships no icons.
5. **The code font.** The library embeds Lilex, as Zed does. The website sets code in JetBrains Mono. *Default: Lilex in the library; the application can put its own face first.*
6. **Hover fades.** The application sets `ui.Theme.metrics.hover_fade_ms`. Zero makes hover changes immediate. The workbench's One Dark palette chooses 60 ms.
7. **Linux.** Is SDL3 acceptable as a system dependency of the published library, or must native Wayland come before the library is extracted? *Default: SDL3.*
8. **The second build pass.** It keeps every shown frame consistent and keeps resizing free of blank strips, and it asks build procedures to be repeatable. Debug builds and tests check that they are. `ODGX_MAX_BUILD_PASSES=1` trades that for one frame of lag after input. *Default: two passes.*
9. **Startup time.** M7 asks for a first present under 150 ms. On the development machine the driver alone takes about 200 ms to create a hardware Direct3D 11 device, so the first present comes at about 220 ms. Decided on 2026-11-18: the first frame does not wait for the hardware device. Creating that device is one call into the driver that takes 181 to 200 ms, and the same call in an otherwise empty process takes as long with any creation flags, so the library cannot shorten it. The library's own startup work is about 47 ms. So a program draws and presents its first frame on the software device, which is ready in about 20 ms, shows its window, and moves every window to the hardware device when that is ready. What a window shows is always a whole frame of one device or the other. `host.Desc.wait_for_hardware` makes a program wait for the hardware device as before, and `adapter = .Software` keeps it on the software device. The options not taken were to accept about 220 ms, and to check first whether an overlay or a driver setting causes the 200 ms.
10. **M8 on the software device.** Does M8's limit of 4 ms of CPU per frame hold only once the hardware device draws? With the default start, `graph_view` streams its graph in while WARP draws, and each frame that writes to the atlas or a retained layer waits 28 to 50 ms for WARP to finish the previous one. The worst frames of five runs took 51.45 to 54.46 ms there, and 2.89 to 10.84 ms on the hardware device in fifteen runs on a machine in use (section 3). The options: count M8 on the hardware device only, which costs nothing and leaves a program's first half second slow when it loads a large graph at once; keep large retained layers off the screen until the hardware device is there, which keeps the fast first present and costs a rule in `host` or `draw` about which layers wait, and a graph that appears about 0.3 s later; or have `graph_view` set `wait_for_hardware`, which costs it the software-first start of item 9 and a first present at about 220 ms. *Default: hardware only.*
