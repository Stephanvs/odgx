# Rationale

## Problem

Canopy needs a GPU-drawn UI framework in Odin: Zed-like editor chrome around a graph of 50,000 nodes and 150,000 edges, Windows first, then macOS and Linux, and separable from the application so it can be published on its own.

Three things make the shape non-obvious.

- **Odin has no closures, methods, traits, or destructors.** GPUI's API leans on all four: a click handler is a closure written at the element, state lives behind entity handles, and subscriptions end when a value is dropped. None of that carries over as written.
- **The RAD Debugger's mechanism does carry over,** but its implementation has accidents this product should not inherit. Hover is first-caller-wins, which forces tooltip and menu roots to be built first. Any input runs four extra frames. The animation clock is `1/refresh`. Every new box counts as animating. The box table is fixed with unbounded chains. Text is rasterized one codepoint at a time with no shaping or fallback. The "current state" is a thread-local. The application walks the tree to draw it.
- **The product has hard edges.** The graph cannot go through the widget tree. The core must run with no window and no GPU. Nothing may render while idle. Rendering must continue inside the Windows modal resize loop. And Odin ships Direct3D 11, Metal, Win32, AppKit, kb_text_shape, and stb_truetype, but no DirectWrite, Wayland, FreeType, or HarfBuzz bindings.

## Usage (caller's view)

The spec is in `examples/`. The shape every program has:

```odin
main :: proc() {
	h: host.Host
	if err := host.init(&h, {app_name = "hello"}); err != nil { return }
	defer host.destroy(&h)
	state: Hello
	host.open_window(&h, {title = "Hello", size = {420, 260}}, &state, build)
	host.run(&h) // owns the loop; calls `build` only when this window needs a frame
}

build :: proc(cx: ^ui.Context, state: ^Hello) {
	th := ui.theme(cx)
	if ui.v_flex(cx, {w = ui.grow(), h = ui.grow(), align = .Center, justify = .Center, bg = th.colors.background}) {
		if ui.button(cx, fmt.tprintf("Clicked %d times", state.clicks), kind = .Filled).clicked {
			state.clicks += 1
		}
	}
}
```

- Containers are `if` scopes that close themselves (`@(deferred_in_out)`).
- A widget returns what happened to it. An interactive container reads its signal with `ui.interact(cx)` right after opening.
- Hover and pressed looks are data: `hover = {bg = th.colors.ghost_element_hover}`.
- Identity comes from the call site. Loops pass `id`.
- Any enum value is an action: `ui.action(cx, Cmd.Toggle_Palette)`.
- A list builds only the rows in `state.visible`.
- The graph records two retained layers and some labels into a `ui.canvas`, under a camera transform.
- Tests drive the same `ui.frame` through `uitest`.

## Shape

**Data first.**

- *Per-frame `Box` records,* index-linked, in an arena. Two `Frame`s alternate: `prev` is the last frame built, and `curr` is being built.
- *A `State_Table`* of visual leftovers keyed by a 64-bit `Id`: fades, tooltip timers, caret blink, the last rect. Open-addressed, at most half full, with a dense live list so eviction costs O(live).
- *`Routed`,* computed before the build from `prev`'s `Routing_Snapshot`: its `Hitbox`, `Focus_Stop`, `Dispatch_Node`, and `Handler` lists, which are the only part of the previous frame that routing is given. Every signal and action query reads it.
- *`draw.Instance`,* one 64-byte record for every primitive, in a paint-ordered `draw.List` that crosses to the GPU.
- *`text.Shaped_Run`* in em units, independent of size. *`Glyph_Key`* quantizes size and phase. Atlas pages keep CPU copies.

**Load-bearing decisions.**

1. *Route before build.* A pure `route(prev, ...)` resolves hover stacks (paint order, topmost first, stopping at `Block`), presses, clicks, scroll targets, focus moves, and action targets once per frame. A container's signal exists when it opens, and build order never decides who wins. Overlays are layers in that same paint order, so tooltips, menus, and modals need no special case (per model-the-domain).
2. *Settle pass.* A frame that consumed input, saw its hover change under the new layout, or found a size assumption wrong is built once more, with no events, before it is shown. This replaces RAD's four-frame burst with one consistent frame. It asks build procedures to be repeatable; `ui.settling(cx)` marks the second pass for the rare work that is not.
3. *The application owns every value it could read or write:* `Text_Field`, `List_State`, `Popup`, the camera. Widgets borrow them by pointer for one call. The core never keeps a pointer across frames, so the OS's synchronous questions (IME, title-bar hit tests) are answered from a published `Window_Out` copy that holds no pointers (per separate-before-serializing-shared-state).
4. *Interaction looks are `Paint_Delta`.* The type has no layout fields, so a hover can never move a box. That is what makes it safe to resolve hover after layout (per encode-lessons-in-structure).
5. *Identity* comes from the call site (`#caller_location`) or an explicit `id`, never from label text.
6. *Actions bubble statically.* `ui.action` declares a handler for the next frame's routing and reports this frame's delivery. The innermost handler on the focus path wins: GPUI's bubbling, without listeners.
7. *The framework owns the loop.* Frames never nest: window actions are applied after the frame, and the platform calls up only from `pump`. The modal resize loop renders through the same `tick`.
8. *The graph never enters the box tree.* It is two retained GPU layers under one transform, plus distance-field labels for the visible nodes. A pan changes one transform. A continuous zoom never rasterizes a new glyph.

**Boundaries.** `ui` defines its own ports: `ui.Event` in, `ui.Window_Out` and `ui.Window_Action` out. `platform` writes them, and `gpu` reads `draw.List`. No OS or GPU type reaches the application, and `ui` imports neither `platform` nor `gpu` (per boundary-discipline).

**Interface depth.** An application learns about 50 procedures, most of them widgets. Behind them sit layout, routing, keymap matching, focus scopes, IME, text shaping and fallback, atlas eviction, device-loss recovery, DPI, the resize loop, vsync pacing, and present-skipping. An application calls six procedures of `host`. `gpu` and `platform` each expose whole-frame or whole-window operations, not buffers and pipelines, so each per-OS backend hides its API completely.

**Deliberately not done.** No retained widget objects. No text-style inheritance. No rotation in `Xform`. No subpixel (ClearType) text. No compute-tile painter. No bundled icon set. No image widget yet. No accessibility adapter yet, though the role, name, focus, and action data it needs is already there each frame.

## Synthesis decision

Three candidate designs were produced independently, from three starting points: the RAD Debugger's mechanism (A), GPUI's mechanism carried into Odin (B), and no assigned stance (C). A fourth model judged them against a rubric.

**Base: candidate A,** the immediate-mode core. It is the shape the request names (RAD for how the system works, GPUI for the API vocabulary). Its application-facing surface is the smallest of the three. Its core is the only one that imports neither the platform nor the GPU package. And it keeps the reaction to a click on the line that builds the widget, which is the property GPUI gets from closures and Odin cannot give any other way.

**The judge disagreed.** It ranked B first, then A, then C (24, 21, and 11 points of 30), and recommended B as the base for its explicit rules about frame commits, snapshots, and GPU resource lifetimes. That preference is recorded here because it is a real fork, and it is listed first among the open decisions in `plan.md`. The reasons A stayed the base:

- B's rigor serves a retained model whose call sites cost more in Odin: every interaction needs a separate handler procedure, a registration call, and a tag to say which row it was; trees are written children first; every element needs an explicit key.
- B drops immediate mode, which is the mechanism the request asks for.
- B's core imports the platform and GPU port packages, so it is not standalone.
- By the judge's own findings B still lacks hover animation state, an atlas allocator, and a way to bound its label index.

**The judge's findings against A were right, and are fixed in this version:**

- Input is routed against the most recent frame *built*, which inside a burst of queued events is not the frame on screen. The documents now say so, and say why that is wanted (type-ahead).
- A glyph that found the atlas full was skipped with no frame scheduled to draw it. It is now deferred and the frame asks for another; a frame whose text can never fit draws what fits and asks for no other frame.
- The frame hash included upload rectangles. It now covers only what determines pixels.
- State eviction could not tell a discarded first pass from the final one. It now takes the pass.
- The shape cache trusted a 64-bit hash alone, and returned pointers into a map. Entries now keep and compare their text, live in the generation's arena, and are valid for one frame.
- Device-loss recovery was unbounded. It is now three attempts, then `host.run` returns an error.
- Limits asserted in every build. Release builds now drop what does not fit and report it.
- The OpenGL clip table would have overflowed the size GL 3.3 guarantees for a uniform block. It is a buffer texture now.
- `Window_Out` held a string and a dynamic array while claiming to be copied. It is plain data now.
- A list's scroll offset was read from application state after the call that lent it. It is copied into the box at build time.
- The graph example had a type error, leaked labels when a batch was dropped, and did non-input work in a build that can run twice.
- The image story was promised and not designed. It is now listed as not in the first version.

**Adapted from B.**

- A stated, asserted precision limit for 32-bit layer coordinates, with a 64-bit origin per layer as the upgrade path (B pages its geometry around 64-bit origins).
- Native rasterization on Windows treated as the expected outcome: the decision moves from the last milestone to a capture gate right after the text milestone.
- Recording real input in the same script format the tests replay.
- A sealed, spatially indexed drawing with hit keys as the eventual home of the graph example's grid and picking code, extracted once Canopy has proven it.

**From C.** C arrived independently at four of A's choices: skipping the present when a frame hashes the same, timers instead of animation frames for the caret and tooltips, fades that start settled so a new widget schedules nothing, and hit records taken in paint order. That agreement is the reason to trust them. Nothing further was taken.

**Added during synthesis.**

- The framework ships no icon set: the application supplies its icon font, and the few glyphs the framework's own widgets need are drawn from lines. A's sketch embedded an icon font and named application icons (a function, a git branch) in the library.
- Signals carry modifier keys and a pinch delta, because a touchpad pinch is Ctrl+scroll on Windows and a separate gesture on macOS.
- A style with a hover or pressed look makes its box sense hover, so a look cannot silently fail.
- The contract for the second build pass is written down, and `ui.settling` exists to honor it.

**Rejected.**

- From B: entities, `notify`, and listener registration as the application model; bottom-up element construction; a job system inside the UI library; three native text stacks before the first pixel; Vulkan on Linux; one shader source cross-compiled through two tools.
- From C: graph node and edge types inside the core; a fixed widget kit with no caller styling; text owned by the framework and lost when its widget skips a frame; relayout of the last frame during a resize without calling the application (a growing list cannot acquire its new rows that way); hand-written Wayland as the first Linux target.

**Taken from Rune, after the synthesis.** Rune is Anomaly's GPU UI framework in Rust (github.com/anomalyco/rune, read at commit `1505f92` of its `dev` branch on 2026-11-18; nothing of it was built or run, so its numbers below are its own). It makes the opposite bet: a retained, keyed tree rebuilt from view functions and diffed, with spring animation at the center. Its own plan calls immediate mode "fine for tools, wrong for feel", and Canopy is a tool, so the shape here did not change. Where Rune is ahead is in checking itself and in input handling, and these came across:

- *A CPU reference renderer for the shader contract* (`gpu.reference_render`). Rune's found a glyph sampling error of up to 83 levels out of 255. Here it is the check on an accepted risk: three shader files written by hand.
- *A check that a settled build is a fixed point* (`ui.Unsettled`), after Rune's debug check on handlers that promise not to change the view. Nothing tested the repeatable-build rule before, and the workbench example already leans on state that one pass writes and the next one reads.
- *An application timer* (`ui.request_frame_at`), after Rune's `wake_after` and `wake_at`. A debounce otherwise needs a thread or a stream of frames.
- *Key events that carry their text,* key names that follow the layout with a US fallback, and the AltGr rule: a press with Ctrl and Alt that types a character is typing.
- *A run of scrolls keeps its target,* with Chromium's latching numbers as Rune uses them (500 ms, 10 px).
- *Harness support* for resizing and for raw events such as an IME composition. Script lines that name a control by role and name were taken as well, but are not built: a script line names a position.
- *Dialogs as a request and a later answer,* and AccessKit for accessibility. Both are noted under "Not scheduled yet" in `plan.md`.

Rune's rule that anything with modes is one sum type whose variants carry only valid data is behind five type changes in the sketch:

1. `Float`, `Match`, and `Popup` became tagged unions. A placement, a match, or an open popup now carries exactly the fields that are valid for it.
2. Clip, transform, and atlas-page indices each got a type of their own, and a canvas's transform index is a different type from the list's.
3. Logical pixels got a type (`draw.Logical`) that target pixels do not accept. Only the logical side is a new type: instance constructors are shared by target pixels and world units, so a second new type there would add casts and no check.
4. `sprite_instance` takes only the three kinds that sample an atlas.
5. `route` receives a `Routing_Snapshot` and not the previous `Frame`, so the pointers a frame leaves behind (a shaped run, a state slot) cannot be reached from routing. Scroll chaining used to read the slot; the scrolling widget now states where its content can still move (`Scroll_Room`).

Rune's notes also bear on three decisions already made here. In November 2026 it made its own unhinted rasterizer the default on Windows, in place of DirectWrite, and kept hinted outlines for CJK faces up to 24 pixels per em. That supports the portable rasterizer for Latin text and is why the text gate now includes Chinese and Japanese strings. It estimated that a native Vulkan or Direct3D 12 backend would save under 1.1% of a 120 Hz frame over wgpu, measured on software drivers, which supports keeping wgpu as the fallback named in section 1.1 of the plan. And precompiling its Metal shader cut its renderer start from 232 ms to 85 ms on a cold cache.

Not taken: springs, presence and layout animation; the layer cache and `memo`; Taffy; visual effects; hot patching. Each serves a product built around animation and would put retained state into the core.

**Checked.** The whole tree passes `odin check` with `-vet -strict-style`, for Windows, macOS, and Linux targets. The compiler found three things to fix. A struct field named after an imported package (`text: text.System`) hides the package from the fields after it, so those fields became `text_system` and `platform_layer`. One variable shadowed another in the graph example. The workbench example embedded an icon font that does not exist yet, so the embed became optional. The three examples also compile to object code for Linux and macOS. Since then the MSVC C++ build tools were installed, the examples link on Windows, and the workbench example embeds the Lucide icon font.

## Tradeoffs accepted

- We accept a second build pass on input frames, and the rule that a build procedure be repeatable, in exchange for shown frames that are never half-updated, resizes without blank strips, and no frame bursts.
- We accept one more build pass on settled frames in debug builds and in tests, in exchange for that rule being checked on every frame instead of trusted.
- We accept that loops must pass `id` (enforced by duplicate asserts), and that helper procedures should forward `loc`, in exchange for identity that ignores label text and costs one hash.
- We accept the application owning scroll, selection, text, and open state (a few more fields in its structs) in exchange for no hidden retained state and no pointers held across frames.
- We accept fixed capacities (`Text_Field` at 512 bytes, retained layers sized at creation, an atlas page limit, box and slot limits) in exchange for zero growth during frames.
- We accept unhinted stb_truetype glyphs until the capture at the end of the text milestone, in exchange for one deterministic text path for every OS and every test.
- We accept SDL3 as the Linux platform layer in exchange for not writing Wayland bindings before there are Linux users.
- We accept three hand-written shaders of about 300 lines each in exchange for no shader toolchain and no compiler at startup.
- We accept sRGB-space blending, which is not physically linear, in exchange for theme colors and translucent overlays matching Zed and the browser.
- We accept that the application writes its own spatial index and background-job plumbing for now, in exchange for a UI library that knows nothing about graphs or parsing.
- We accept that inside a burst of queued events an event is routed against a frame that was built and not shown, in exchange for type-ahead that lands where the user meant it.

## Alternatives considered

- **GPUI-style retained views and entities** (render procedures, `notify`, listener lists of procedure plus user pointer). It hides invalidation tracking and gives strict rules for when a frame commits. Without closures it exposes a handler procedure, a registration, and a typed user pointer at every interaction, and it moves application state behind entity handles. Its surface is larger and its call sites are noisier, for invalidation that a loop which never runs while idle does not need. This is candidate B, and the judge's first choice.
- **RAD as built:** lazy per-box signals during the build, a thread-local state, and the application drawing the tree. Its interface is smaller in count, but its rules leak to callers (build overlays first, ask a parent's signal after its children). Idle frames come in bursts, and drawing is duplicated in every application.
- **Declarative two-phase (Clay-style):** declare, lay out, and query `clicked(id)` next frame. Simple inside, but every interaction lags a frame and every widget needs a named id. Callers carry more and the core hides less.

## Open questions and risks

The questions for the owner are in section 6 of `plan.md`. The risks:

- The macOS and Linux files are stubs. They type-check, but a type checker says nothing about behavior.
- Hand-written COM bindings for DirectComposition, imm32, and possibly DirectWrite.
- kb_text_shape's maturity, and building its Linux library.
- Single-channel distance-field label quality below about 12 px on screen.
- Applications with expensive builds pay for the second pass.
- The graph example picks against the application's current data, not a snapshot of the frame that was shown. If a relayout replaces the graph between a frame and a click, the click lands on the new layout.
- macOS input methods that ask for the surrounding text (reconversion) get no answer: the published IME state carries ranges and a caret rectangle, not the field's text.

## Next implementation step

Milestones M0 to M9 are built for Windows. Section 3 of `plan.md` lists the checks they did not meet, the checks that wait for a person, and the known limits. M10 (macOS) and M11 (Linux) come next in the plan, and each needs a machine of its system to run on.
