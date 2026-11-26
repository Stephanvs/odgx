/*
 * The copy and the facts of the landing page. The words live here and nowhere else, so the
 * page's markup holds no sentences of its own.
 *
 * Text in backticks is code. `segments` splits a string on them for the page to mark up.
 * The copy keeps hyphens out of its sentences. Commands and code are the exception.
 *
 * A sentence stays only if it states a mechanism, a fact, or a number about odgx. One that
 * could sit unchanged on another project's page says nothing here.
 */
import frameData from "./frames.json";
import goldenData from "./goldens.json";
import traceData from "./trace.json";

export const REPO = "https://github.com/Stephanvs/odgx";
export const SOURCE = `${REPO}/blob/main/odgx`;

export const links = {
  quickstart: "/docs/getting-started/quickstart",
  installation: "/docs/getting-started/installation",
  examples: "/docs/getting-started/examples",
  docs: "/docs",
  frames: "/docs/concepts/frames",
  state: "/docs/concepts/state-and-identity",
  styling: "/docs/guides/styling",
  controls: "/docs/guides/controls",
  lists: "/docs/guides/lists",
  canvas: "/docs/guides/canvas",
  testing: "/docs/guides/testing",
  platforms: "/docs/reference/platforms",
  repo: REPO,
  canopy: "https://canopy.party",
};

export const seo = {
  title: "odgx: blazing fast native UI for Odin",
  description:
    "Odgx is a GPU rendered UI framework for native apps in Odin. Write one build procedure and ship UI that renders at 240 frames a second.",
};

/** The links of the page's own navigation bar, in reading order. */
export const nav = [
  { label: "Docs", href: links.docs },
  { label: "Why odgx", href: "/#why" },
  { label: "How it works", href: "/#how" },
  { label: "Examples", href: "/#examples" },
  { label: "FAQ", href: "/#faq" },
];

export const install = "git submodule add git@github.com:Stephanvs/odgx.git vendor/odgx";
export const run = "odin run src -collection:odgx=vendor/odgx/odgx";

/* ------------------------------------------------------------------ the recorded trace */

export interface TraceFrame {
  n: number;
  /** Milliseconds since the host started. */
  at: number;
  /** The reason the host gave for the frame: First, Input, Animation, Device, and so on. */
  why: string;
  passes: number;
  /** Milliseconds of CPU time the frame took. */
  cpu: number;
  /** False when the frame's pixels matched the last one, so nothing was presented. */
  presented: boolean;
}

/**
 * What the host did during one scripted session with examples/hello, recorded with
 * ODGX_TRACE=1 by scripts/captures.mjs. The pointer reaches the button, clicks it, rests,
 * clicks again, and leaves.
 */
export const trace = traceData as {
  example: string;
  durationMs: number;
  events: { at: number; op: string }[];
  frames: TraceFrame[];
};

function traceFacts() {
  const frames = trace.frames;
  let longest = { from: 0, to: 0 };
  for (let index = 1; index < frames.length; index += 1) {
    const gap = frames[index].at - frames[index - 1].at;
    if (gap > longest.to - longest.from) longest = { from: frames[index - 1].at, to: frames[index].at };
  }
  const last = frames[frames.length - 1].at;
  const tail = trace.durationMs - last;
  // The cost of an ordinary frame: the first frame and a device change load fonts and buffers.
  const ordinary = frames.filter((frame) => frame.why === "Input" || frame.why === "Animation");
  const cpu = ordinary.reduce((sum, frame) => sum + frame.cpu, 0) / ordinary.length;
  return {
    frames: frames.length,
    presented: frames.filter((frame) => frame.presented).length,
    seconds: (trace.durationMs / 1000).toFixed(1),
    /** The longest stretch with no frame at all between two inputs, in seconds. */
    idleSeconds: ((longest.to - longest.from) / 1000).toFixed(1),
    /** The idle time after the last frame until the session ended, in seconds. */
    tailSeconds: (tail / 1000).toFixed(1),
    cpuMs: cpu.toFixed(2),
  };
}

export const traceFacts_ = traceFacts();

/* ----------------------------------------------------------------- the measured goldens */

/**
 * The scene tests/gpu checks every backend against, as each backend drew it, and how far
 * each pair of pictures is apart. Measured by scripts/captures.mjs from the checked in
 * goldens. `maxDifference` is in levels of 255, for the worst channel of the worst pixel.
 */
export const goldens = goldenData as {
  scene: string;
  width: number;
  height: number;
  backends: Record<"d3d11" | "metal" | "gl", string>;
  pairs: { a: string; b: string; maxDifference: number; differingPixels: number; pixels: number }[];
};

export const goldenImages = (["d3d11", "metal", "gl"] as const).map((key) => ({
  key,
  name: goldens.backends[key],
  src: `/captures/golden/rects-${key}.webp`,
  width: goldens.width,
  height: goldens.height,
  alt: `The test scene of rounded rectangles, borders, and shadows as ${goldens.backends[key]} drew it.`,
}));

/* ---------------------------------------------------------------------------- the hero */

/*
 * The slowest of the examples' median frames decides what the page may say about speed. The
 * hero promises 240 frames a second, and one frame of that is 4.17 ms. The build fails when
 * a new measurement no longer leaves room for it, so the promise cannot outlive the numbers.
 */
const FPS = 240;
const slowestMedian = Math.max(...frameData.examples.map((example) => example.medianMs));
if (slowestMedian >= 1000 / FPS) {
  throw new Error(
    `The hero promises ${FPS} fps, and frames.json now holds a median frame of ${slowestMedian} ms. Change the copy in content.ts or measure again.`,
  );
}
const medianFrame = slowestMedian < 1 ? "under a millisecond" : `about ${slowestMedian.toFixed(1)} milliseconds`;

export const hero = {
  eyebrow: "UI framework for Odin",
  platforms: ["Windows", "macOS", "Linux"],
  /** One entry per line. The break sits where the thought breaks. */
  title: ["Ship blazing fast UI"],
  lede: "Rendered as fast as your display runs, fully on the GPU. Odgx is a UI framework for Odin inspired by GPUI.",
  cta: { label: "Build your first window", href: links.quickstart },
  /** Risk reversal, shown beside the call to action. */
  note: "No package manager and no build step. Odgx is one git submodule and one compiler flag.",
  /** Three reasons to pick odgx, under the hero: its speed, how it is to write, and where it comes from. */
  pillars: [
    {
      label: "Speed",
      title: `A frame in ${medianFrame}`,
      body: `That is the median frame while the workbench example scrolls a list of 100,000 rows. A ${FPS} Hz display allows four milliseconds.`,
    },
    {
      label: "Developer experience",
      title: "One procedure, no callbacks",
      body: "Your window is one procedure, and a click is an `if` on the next line. There are no widget objects to keep in sync.",
    },
    {
      label: "API",
      title: "Familiar vocabulary, in Odin",
      body: "You compose a window from `div`, `h_flex`, and `v_flex`, as on the web. Actions bubble along the focus path.",
    },
  ],
  /** Shown under the 3D model of the hero. The model is a drawing of the idea, not a frame odgx drew. */
  visualNote: "A window is a stack of rounded rectangles. Move the pointer to pull it apart, or press it flat. Like odgx, it draws only when something changes.",
  /** What a screen reader hears for the model, which is a button. */
  modelLabel: "A window drawn as a stack of rounded rectangles, pulled apart into its layers. Press to flatten it into one frame.",
};

/* --------------------------------------------------------------- problem and solution */

/**
 * How long each example takes to build one frame while it is being used, and how often the
 * display of the machine that measured it refreshes. Recorded by scripts/captures.mjs with
 * ODGX_TRACE=1. A time is the trace's `cpu`: from the start of a frame until its draw list
 * is built, which covers routing, the build procedure, layout, and paint.
 */
export const frameTimes = frameData as {
  measure: string;
  /** The usual gap between two animation frames, which is one refresh of the display. */
  refreshMs: number;
  examples: { key: string; name: string; doing: string; frames: number; medianMs: number; slowestMs: number }[];
};

/** Milliseconds as the page prints them: two decimals below ten, as the trace gives them. */
export const ms = (value: number) => value.toFixed(2);

const refresh = frameTimes.refreshMs.toFixed(1);
/** Refreshes a second, to the nearest ten, since the gap is measured and not exact. */
const refreshesPerSecond = Math.round(1000 / frameTimes.refreshMs / 10) * 10;

export const problem = {
  label: "Why odgx",
  title: "Native UI for Odin at the refresh rate of your display",
  body: [
    "Odgx exists so that an Odin program can have a native interface that renders at the full refresh rate of its display. It draws everything in a window on the GPU, and the refresh of the window's display paces each frame.",
    "Its vocabulary is familiar: divs, flex containers, and actions. Its core is immediate mode.",
  ],
  /** The words of the frame time panel. The numbers are in `frameTimes`. */
  budget: {
    tag: "ODGX_TRACE=1",
    title: "Time to build one frame",
    from: "0 ms",
    to: `One refresh of the display, ${refresh} ms`,
    median: "Median frame",
    slowest: "Slowest frame",
    note: `Each bar is the median frame of one scripted session on one desktop, counting the frames it ran for input and animation. That desktop's display refreshes every ${refresh} ms, about ${refreshesPerSecond} times a second.`,
  },
  /** What odgx takes from GPUI, and what it does its own way. */
  inspired: {
    label: "Inspired by GPUI",
    points: ["`div`, `h_flex`, and `v_flex` to compose a window", "Actions that bubble along the focus path", "A whole window drawn on the GPU"],
  },
  own: {
    label: "Done the Odin way",
    points: [
      "You rebuild the window from your state every frame",
      "A control reports what happened on the line that builds it",
      "No callbacks and no retained widget objects",
    ],
  },
};

/* --------------------------------------------------------------------------- benefits */

export interface Benefit {
  key: "idle" | "test" | "style" | "scale" | "backends";
  label: string;
  title: string;
  body: string;
  /** The fact that backs the claim, shown beside it. */
  proof: string;
  href: string;
  cta: string;
}

const t = traceFacts_;

export const benefitsHead = {
  label: "What you get",
  title: "Made for tools people use all day",
  lede: "An editor, a viewer, or a dashboard that requires immediate updates.",
};

export const benefits: Benefit[] = [
  {
    key: "idle",
    label: "Efficiency",
    title: "Optimized to save your battery",
    body: "Odgx draws only when something changes: input arrives, a timer fires, an animation runs, or a thread wakes the window. The rest of the time the app waits and uses no CPU or GPU time, which saves battery on a laptop.",
    proof: `In a recorded ${t.seconds} second session the hello example ran ${t.frames} frames around two clicks, and did nothing in the ${t.idleSeconds} seconds between them.`,
    href: links.frames,
    cta: "How frames are scheduled",
  },
  {
    key: "test",
    label: "Testing",
    title: "Easy to test, because it runs headless",
    body: "The `uitest` package runs your real build procedure headless: no window, no GPU, no OS. Its clock moves only when the test moves it, so the same synthetic input produces the same output every time. Find a control by its role, click it, and check your state.",
    proof: "The hello example's test compares its whole window with an outline checked into the repository.",
    href: links.testing,
    cta: "Testing guide",
  },
  {
    key: "style",
    label: "Styling",
    title: "Bring your own design system",
    body: "Odgx controls come with no look of their own. You pass each one a style struct, so the same button, field, and slider take on whatever your UI kit specifies.",
    proof: "The four looks below are one program with four sets of styles. Odgx drew each frame.",
    href: links.styling,
    cta: "Styling guide",
  },
  {
    key: "scale",
    label: "Scale",
    title: "Scroll 100,000 rows, pan 50,000 nodes",
    body: "A list builds only the rows on screen. A canvas keeps its drawing in retained GPU layers under a camera, so a pan changes one transform.",
    proof: "Both are examples in the repository, the workbench and the graph view. The graph also has 150,000 edges.",
    href: links.lists,
    cta: "Lists guide",
  },
  {
    key: "backends",
    label: "Rendering",
    title: "One picture on three backends",
    body: "Odgx draws with Direct3D 11 on Windows, Metal on macOS, and OpenGL 3.3 on Linux. The tests compare all three with a CPU reference renderer.",
    proof: "On the test scene the OpenGL picture equals the Direct3D one pixel for pixel, and Metal stays within 2 levels of 255.",
    href: links.platforms,
    cta: "Platform status",
  },
];

/**
 * The looks of the styling card. scripts/kits/kits.odin draws one window of settings in each,
 * and scripts/captures.mjs saves the frames. `key` names the capture and the procedure that
 * styles the look's primary button, which sample.ts reads for the page.
 */
export const looks = {
  label: "Look",
  /** `{name}` is replaced with the name of the look. */
  alt: "A settings window with a text field, a radio group, a toggle, a slider, and two buttons, drawn by odgx in the {name} look.",
  codeNote: "The style of the Save changes button and the colors of this look, as the program declares them.",
  items: [
    { key: "paper", name: "Paper", note: "Square corners and thin rules, as in the Type room example." },
    { key: "midnight", name: "Midnight", note: "Dark panels with a blue accent, as in a code editor." },
    { key: "brutalist", name: "Brutalist", note: "Thick black lines, one loud color, and hard shadows." },
    { key: "soft", name: "Soft", note: "Round shapes, no lines, and a tinted shadow." },
  ],
} as const;

/* ----------------------------------------------------------------------- tagline reveal */

export const tagline = {
  label: "What odgx does",
  lines: ["You keep your state in your own structs.", "Each frame rebuilds the window from it.", "Odgx draws only when something changes."],
};

/* ------------------------------------------------------------------------ how it works */

export const howHead = {
  label: "How it works",
  title: "From an empty folder to a window in three steps",
};

export const steps = [
  {
    key: "add",
    title: "Add odgx to your project",
    body: "Odgx is a git submodule. One compiler flag names the collection, and your files import `odgx:ui` and `odgx:host`.",
    command: install,
  },
  {
    key: "build",
    title: "Write a build procedure",
    body: "A container is an `if` scope that closes itself. A control writes a signal you pass by pointer, and you react on the next line.",
  },
  {
    key: "run",
    title: "Open a window and run",
    body: "The host runs the loop. It calls your build procedure only when the window needs a frame.",
    command: run,
  },
] as const;

/* ------------------------------------------------------------------------------- proof */

export const examplesHead = {
  label: "Examples",
  title: "Three programs from the repository",
  lede: "Each screenshot on this page is a frame odgx drew. The examples ran hidden, replayed a script, and wrote their own captures.",
};

export const examples = [
  {
    key: "gallery",
    name: "Type room",
    kind: "Component gallery",
    body: "A print specimen editor with tabs, a text field, a slider, a select, radio options, a menu, and a modal. It supplies its own typography, colors, and control faces.",
    stat: "One build procedure for the window and its tests",
    image: { src: "/captures/gallery/ink-sans-sienna-1.webp", width: 1380, height: 945 },
    alt: "The Type room example: a print specimen editor with a paper and ink panel beside a large type proof.",
    href: `${SOURCE}/examples/gallery`,
  },
  {
    key: "workbench",
    name: "Workbench",
    kind: "Editor chrome",
    body: "Editor chrome with a custom title bar, tabs, a command palette, and a symbol list that holds 100,000 rows.",
    stat: "100,000 rows in one list",
    image: { src: "/captures/workbench/palette.webp", width: 1920, height: 1200 },
    alt: "The workbench example: a dark editor window with a symbol list on the left and an open command palette.",
    href: `${SOURCE}/examples/workbench/workbench.odin`,
  },
  {
    key: "graph",
    name: "Graph view",
    kind: "Canvas",
    body: "Pan and zoom over a graph that a background thread streams in. The example draws the nodes and edges as two retained GPU layers, outside the widget tree.",
    stat: "50,000 nodes and 150,000 edges",
    image: { src: "/captures/graph/loaded.webp", width: 2100, height: 1350 },
    alt: "The graph view example: a grid of labeled nodes joined by thin edges on a dark canvas.",
    href: `${SOURCE}/examples/graph_view/graph_view.odin`,
  },
];

export const origin = {
  label: "Where it comes from",
  title: "Built for Canopy",
  body: "Odgx was written for Canopy, a native app that draws a whole codebase as one graph. Canopy needs editor chrome around 50,000 nodes, and no rendering while it waits. Canopy uses odgx as a git submodule, the same way your project would.",
  cta: { label: "See Canopy", href: links.canopy },
};

/* --------------------------------------------------------------------------------- FAQ */

export interface Faq {
  q: string;
  a: string;
  more?: { label: string; href: string };
}

/* Each answer adds something the sections above do not say. */
export const faqs: Faq[] = [
  {
    q: "Is odgx ready to build on?",
    a: "Every milestone so far is built and runs on Windows: the platform layer, the Direct3D 11 backend, text, the UI core, the controls, the host, and the canvas. The macOS and Linux ports are built and pass their automated checks. Some checks on those two still wait for a person at the machine, and file and folder dialogs work on Windows only.",
    more: { label: "See the platform status", href: links.platforms },
  },
  {
    q: "Is it immediate mode or retained mode?",
    a: "You rebuild the window from your state on every frame, as in immediate mode. Two things differ from the usual immediate mode library. Odgx routes input before the build, so build order never decides which control wins. And it builds a frame that consumed input once more before showing it, so you never see a half updated frame.",
    more: { label: "Read how a frame runs", href: links.frames },
  },
  {
    q: "Which platforms and GPUs does it support?",
    a: "Windows with Win32 and Direct3D 11. macOS on Apple silicon with AppKit and Metal. Linux with SDL3 on Wayland or X11, and OpenGL 3.3.",
  },
  {
    q: "What do I need to build it?",
    a: "Odin `dev-2026-11` or later. On Windows you also need the MSVC C++ build tools. On Linux you need SDL3 and Mesa from your distribution.",
    more: { label: "Installation", href: links.installation },
  },
  {
    q: "Does it come with a widget theme?",
    a: "No. Odgx provides the behavior of a control: its input, focus, keyboard handling, and role. Your application supplies sizes, colors, and child content. There is no bundled icon set either, so you bring your own icon font.",
    more: { label: "Styling guide", href: links.styling },
  },
  {
    q: "Can I draw my own content?",
    a: "Yes. `ui.canvas` gives you a region of the window to draw in. You record instances and retained layers yourself, under a camera your application owns. The graph view draws its nodes and edges this way, outside the widget tree.",
    more: { label: "Canvas guide", href: links.canvas },
  },
  {
    q: "Does it handle text input in other languages?",
    a: "Odgx shapes text before drawing it, and the text example sets Chinese and Japanese lines. A text field takes the composition of an input method. The tests exercise that with synthetic messages, and a check with a real input method still waits for a person. Odgx does not yet lay out a line that mixes text directions correctly.",
  },
  {
    q: "What about accessibility?",
    a: "Every frame records the name, role, focus, and state of each control, and a test can query them. A native accessibility adapter that hands this to the OS is on the roadmap and is not built yet.",
  },
  {
    q: "What is left out on purpose?",
    a: "Retained widget objects, text style inheritance, rotation in transforms, and subpixel text. There is no image widget yet.",
  },
  {
    q: "What is the license?",
    a: "MIT. You can use odgx in open source and closed source programs, and change it, as long as the license text stays with it.",
  },
];

export const faqHead = {
  label: "FAQ",
  title: "Questions before you start",
};

export const faqSchema = {
  "@context": "https://schema.org",
  "@type": "FAQPage",
  mainEntity: faqs.map((faq) => ({
    "@type": "Question",
    name: faq.q,
    acceptedAnswer: { "@type": "Answer", text: faq.a.replaceAll("`", "") },
  })),
};

/* --------------------------------------------------------------------------- final CTA */

export const final = {
  label: "Get started",
  /** `{lines}` is replaced with the line count of the hello example. */
  title: "The hello example opens a window in {lines} lines of Odin",
  lede: "The quickstart builds a program like it from an empty folder and explains each part.",
  cta: hero.cta,
  note: hero.note,
};

export const footer = {
  line: "A GPU rendered UI framework for Odin.",
  groups: [
    {
      title: "Learn",
      links: [
        { label: "Quickstart", href: links.quickstart },
        { label: "Installation", href: links.installation },
        { label: "Examples", href: links.examples },
      ],
    },
    {
      title: "Guides",
      links: [
        { label: "Styling", href: links.styling },
        { label: "Controls", href: links.controls },
        { label: "Testing", href: links.testing },
      ],
    },
    {
      title: "Project",
      links: [
        { label: "Source on GitHub", href: links.repo },
        { label: "Platform status", href: links.platforms },
        { label: "Canopy", href: links.canopy },
      ],
    },
  ],
};

/* ------------------------------------------------------------------------------ helpers */

/** Splits text on backticks: every other part is code. */
export function segments(text: string): { code: boolean; part: string }[] {
  return text
    .split("`")
    .map((part, index) => ({ code: index % 2 === 1, part }))
    .filter((segment) => segment.part !== "");
}

/** 1 becomes "01". */
export const two = (index: number) => String(index + 1).padStart(2, "0");
