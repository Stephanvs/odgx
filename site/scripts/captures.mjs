// Regenerates the product imagery of the landing page from the real examples.
//
//   bun scripts/captures.mjs            every set
//   bun scripts/captures.mjs gallery    one set: gallery, hello, workbench, graph, kits, trace, frames, goldens
//
// It builds the examples in ../odgx, runs each one hidden with a script the host replays
// (ODGX_HIDDEN, ODGX_SCRIPT, ODGX_CAPTURE), and writes what odgx drew to public/captures/ as
// lossless WebP. The frame trace of the hello run goes to pages/_shared/trace.json, the time
// each example takes to build a frame to frames.json, and the distance between the backends'
// golden images to goldens.json.
//
// Needs `odin` and `ffmpeg` on the path. The pixels come from the machine it runs on, so
// the display scale of that machine is the scale of the captures.
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const site = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const lib = resolve(site, "../odgx");
const out = join(site, "public", "captures");
const exe = process.platform === "win32" ? ".exe" : "";
const only = process.argv[2];

function run(command, args, options = {}) {
  const result = spawnSync(command, args, { encoding: "utf8", ...options });
  if (result.error) throw result.error;
  return result;
}

/** Builds a package into ../odgx/build, which git ignores. `source` is relative to ../odgx. */
function buildPackage(source, name) {
  mkdirSync(join(lib, "build"), { recursive: true });
  const target = join(lib, "build", name + exe);
  const result = run("odin", ["build", source, "-collection:odgx=.", `-out:build/${name}${exe}`], { cwd: lib });
  if (result.status !== 0) throw new Error(`odin build ${source} failed:\n${result.stdout}${result.stderr}`);
  return target;
}

const build = (example) => buildPackage(`examples/${example}`, example);

/** Runs one program hidden with a script. Returns the folder of its captures and its trace. */
function drive(program, lines, { trace = false, args = [] } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "odgx-capture-"));
  const script = join(dir, "script.txt");
  writeFileSync(script, lines.join("\n") + "\n");
  const result = run(program, args, {
    cwd: lib,
    timeout: 60_000,
    env: {
      ...process.env,
      ODGX_HIDDEN: "1",
      ODGX_SCRIPT: script,
      ODGX_CAPTURE: dir,
      ...(trace ? { ODGX_TRACE: "1" } : {}),
    },
  });
  if (result.status !== 0) throw new Error(`${program} exited with ${result.status}:\n${result.stderr}`);
  return { dir, stderr: result.stderr };
}

function webp(from, to) {
  mkdirSync(dirname(to), { recursive: true });
  const result = run("ffmpeg", ["-y", "-loglevel", "error", "-i", from, "-lossless", "1", "-compression_level", "6", to]);
  if (result.status !== 0) throw new Error(`ffmpeg failed for ${from}:\n${result.stderr}`);
}

/** Keeps the named captures of a run and drops the per-frame files ODGX_CAPTURE also writes. */
function collect(dir, folder) {
  const names = readdirSync(dir).filter((name) => name.endsWith(".png") && !/^\d+-\d+\.png$/.test(name));
  for (const name of names) webp(join(dir, name), join(out, folder, name.replace(/\.png$/, ".webp")));
  rmSync(dir, { recursive: true, force: true });
  return names.length;
}

/*
 * The gallery: the Type room on its Ink page, printed in reverse in burnt sienna, which is
 * the frame the Examples section shows. Positions are logical pixels in the 920 by 630
 * window.
 */
function gallery() {
  const program = build("gallery");
  const lines = [
    "wait 400",
    "click 112 75", // the Ink tab
    "click 123 354", // Burnt sienna
    "click 43 441", // Reverse print
    "move 640 610",
    "wait 500",
    "capture ink-sans-sienna-1.png",
    "quit",
  ];
  return collect(drive(program, lines).dir, "gallery");
}

/* Hello: the window at each click count, with the pointer on the button and off it. */
const HELLO_BUTTON = [210, 146];
const HELLO_CLICKS = 12;

function hello() {
  const program = build("hello");
  const lines = ["wait 300", "capture rest-0.png", `move ${HELLO_BUTTON.join(" ")}`, "wait 400", "capture hover-0.png"];
  for (let n = 1; n <= HELLO_CLICKS; n += 1) {
    lines.push(`click ${HELLO_BUTTON.join(" ")}`, "wait 400", `capture hover-${n}.png`);
    lines.push("move 10 10", "wait 400", `capture rest-${n}.png`, `move ${HELLO_BUTTON.join(" ")}`, "wait 400");
  }
  lines.push("quit");
  return collect(drive(program, lines).dir, "hello");
}

function workbench() {
  const program = build("workbench");
  const lines = [
    "wait 400",
    "scroll 200 400 0 2000",
    "wait 300",
    "key ctrl-shift-p",
    "wait 2000",
    "capture palette.png",
    "key escape",
    "quit",
  ];
  return collect(drive(program, lines).dir, "workbench");
}

function graph() {
  const program = build("graph_view");
  const lines = [
    "wait 3500",
    "capture loaded.png",
    "quit",
  ];
  return collect(drive(program, lines).dir, "graph");
}

/*
 * The kits: one window of settings in the look of four design systems. The program is
 * scripts/kits/kits.odin, which belongs to the site and not to the library. It draws the
 * same controls for every look, and the page shows the frame of the look a visitor picks.
 */
const LOOKS = ["paper", "midnight", "brutalist", "soft"];

function kits() {
  const program = buildPackage("../site/scripts/kits", "site-kits");
  let count = 0;
  for (const look of LOOKS) {
    const lines = ["wait 500", `capture ${look}.png`, "quit"];
    count += collect(drive(program, lines, { args: [look] }).dir, "kits");
  }
  return count;
}

/*
 * The trace: what the host did during one short session with hello. The pointer reaches the
 * button, clicks it, rests for a second and a half, clicks again, leaves, and rests for two
 * seconds. Each frame the host ran is one entry, with the reason it gave.
 */
function trace() {
  const program = build("hello");
  const lines = [
    "wait 300",
    `move ${HELLO_BUTTON.join(" ")}`,
    "wait 400",
    `click ${HELLO_BUTTON.join(" ")}`,
    "wait 1500",
    `click ${HELLO_BUTTON.join(" ")}`,
    "move 10 10",
    "wait 2000",
    "quit",
  ];
  const { dir, stderr } = drive(program, lines, { trace: true });
  rmSync(dir, { recursive: true, force: true });
  const frames = [];
  const events = [];
  let end = 0;
  for (const line of stderr.split(/\r?\n/)) {
    const frame = line.match(/frame window=\d+ n=(\d+) at=([\d.]+)ms why=(\S+) passes=(\d+) cpu=([\d.]+)ms present=(\S+)/);
    if (frame) {
      frames.push({
        n: Number(frame[1]),
        at: Number(frame[2]),
        why: frame[3],
        passes: Number(frame[4]),
        cpu: Number(frame[5]),
        presented: frame[6] !== "no",
      });
      continue;
    }
    const event = line.match(/script at=([\d.]+)ms (\w+)(?: (.*))?$/);
    if (event) {
      end = Number(event[1]);
      if (event[2] !== "wait" && event[2] !== "quit") events.push({ at: Number(event[1]), op: event[2] });
    }
  }
  if (frames.length === 0) throw new Error("the trace holds no frames");
  const target = join(site, "pages", "_shared", "trace.json");
  mkdirSync(dirname(target), { recursive: true });
  writeFileSync(target, JSON.stringify({ example: "hello", durationMs: end, events, frames }, null, 1) + "\n");
  return frames.length;
}

/*
 * The frame times: how long the host takes to build one frame of each example while someone
 * uses it. Each example runs a short scripted session under ODGX_TRACE=1, and the frames it
 * ran for input and for animation are measured. The first frames of a run are left out,
 * because they load fonts, create buffers, and wait for the hardware device.
 *
 * The time is the trace's `cpu`: from the start of a frame until its draw list is built,
 * which covers routing, the build procedure, layout, and paint. The display's refresh
 * interval is read from the same trace, as the usual gap between two animation frames.
 */
const TRACE_LINE = /frame window=\d+ n=(\d+) at=([\d.]+)ms why=(\S+) passes=(\d+) cpu=([\d.]+)ms present=(\S+)/;

function traced(stderr) {
  const frames = [];
  for (const line of stderr.split(/\r?\n/)) {
    const match = line.match(TRACE_LINE);
    if (!match) continue;
    frames.push({
      n: Number(match[1]),
      at: Number(match[2]),
      why: match[3],
      passes: Number(match[4]),
      cpu: Number(match[5]),
      presented: match[6] !== "no",
    });
  }
  return frames;
}

function repeat(count, make) {
  return Array.from({ length: count }, (_, index) => make(index)).flat();
}

const SESSIONS = [
  {
    key: "hello",
    example: "hello",
    name: "Hello",
    doing: "a click on its button and the fade that follows",
    from: 300,
    lines: [
      "wait 300",
      `move ${HELLO_BUTTON.join(" ")}`,
      "wait 400",
      `click ${HELLO_BUTTON.join(" ")}`,
      "wait 600",
      `click ${HELLO_BUTTON.join(" ")}`,
      "move 10 10",
      "wait 600",
      "quit",
    ],
  },
  {
    key: "workbench",
    example: "workbench",
    name: "Workbench",
    doing: "scrolling its list of 100,000 rows",
    from: 500,
    lines: [
      "wait 500",
      ...repeat(12, () => ["scroll 200 400 0 600", "wait 120"]),
      "key ctrl-shift-p",
      "wait 600",
      "key escape",
      "wait 300",
      "quit",
    ],
  },
  {
    key: "graph",
    example: "graph_view",
    name: "Graph view",
    doing: "panning and zooming 50,000 nodes",
    // The loader thread streams the graph in for about three seconds first.
    from: 3600,
    lines: [
      "wait 3500",
      ...repeat(6, () => ["scroll 700 450 0 -120", "wait 150"]),
      "down 700 450",
      ...repeat(10, (index) => [`move ${680 - index * 20} ${440 - index * 10}`, "wait 40"]),
      "up 500 350",
      "wait 300",
      ...repeat(6, () => ["scroll 600 400 0 120", "wait 150"]),
      "quit",
    ],
  },
];

function median(values) {
  const sorted = [...values].sort((a, b) => a - b);
  return sorted[Math.floor(sorted.length / 2)];
}

function frames() {
  const examples = [];
  let refreshMs = 0;
  for (const session of SESSIONS) {
    const { dir, stderr } = drive(build(session.example), session.lines, { trace: true });
    rmSync(dir, { recursive: true, force: true });
    const all = traced(stderr);
    const used = all.filter((frame) => frame.at >= session.from && /Input|Animation/.test(frame.why));
    if (used.length === 0) throw new Error(`${session.example} ran no frame for input or animation`);
    const times = used.map((frame) => frame.cpu).sort((a, b) => a - b);
    examples.push({
      key: session.key,
      name: session.name,
      doing: session.doing,
      frames: times.length,
      medianMs: median(times),
      slowestMs: times[times.length - 1],
    });
    if (session.key === "hello") {
      // Two animation frames in a row are one refresh of the display apart.
      const gaps = [];
      for (let index = 1; index < all.length; index += 1) {
        const gap = all[index].at - all[index - 1].at;
        if (all[index].why === "Animation" && all[index - 1].why === "Animation" && gap < 40) gaps.push(gap);
      }
      if (gaps.length === 0) throw new Error("hello ran no two animation frames in a row");
      refreshMs = Number(median(gaps).toFixed(2));
    }
  }
  writeFileSync(
    join(site, "pages", "_shared", "frames.json"),
    JSON.stringify({ measure: "ODGX_TRACE=1, cpu per frame", refreshMs, examples }, null, 1) + "\n",
  );
  return examples.reduce((sum, example) => sum + example.frames, 0);
}

/*
 * The goldens: the scene tests/gpu checks every backend against, as each backend drew it.
 * They are copied as they are checked in, and measured: for each pair of backends, the
 * largest difference of any channel of any pixel, and how many pixels differ at all.
 */
const BACKENDS = { d3d11: "Direct3D 11", metal: "Metal", gl: "OpenGL 3.3" };

function pixels(path) {
  const result = spawnSync("ffmpeg", ["-loglevel", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgba", "-"], {
    maxBuffer: 64 * 1024 * 1024,
  });
  if (result.status !== 0) throw new Error(`ffmpeg could not read ${path}`);
  return result.stdout;
}

function goldens() {
  const keys = Object.keys(BACKENDS);
  const data = {};
  for (const key of keys) {
    const source = join(lib, "tests", "gpu", "golden", key, "rects.png");
    webp(source, join(out, "golden", `rects-${key}.webp`));
    data[key] = pixels(source);
  }
  const pairs = [];
  for (let a = 0; a < keys.length; a += 1) {
    for (let b = a + 1; b < keys.length; b += 1) {
      const left = data[keys[a]];
      const right = data[keys[b]];
      let max = 0;
      let differing = 0;
      for (let at = 0; at < left.length; at += 4) {
        let worst = 0;
        for (let channel = 0; channel < 4; channel += 1) worst = Math.max(worst, Math.abs(left[at + channel] - right[at + channel]));
        if (worst > 0) differing += 1;
        max = Math.max(max, worst);
      }
      pairs.push({ a: keys[a], b: keys[b], maxDifference: max, differingPixels: differing, pixels: left.length / 4 });
    }
  }
  writeFileSync(
    join(site, "pages", "_shared", "goldens.json"),
    JSON.stringify({ scene: "tests/gpu/golden/<backend>/rects.png", width: 480, height: 320, backends: BACKENDS, pairs }, null, 1) + "\n",
  );
  return keys.length;
}

const sets = { gallery, hello, workbench, graph, kits, trace, frames, goldens };
for (const [name, make] of Object.entries(sets)) {
  if (only && only !== name) continue;
  const count = make();
  console.log(`${name}: ${count} ${name === "trace" || name === "frames" ? "frames" : "captures"}`);
}
if (only && !sets[only]) {
  console.error(`unknown set "${only}". Sets: ${Object.keys(sets).join(", ")}`);
  process.exit(1);
}
if (!existsSync(out)) console.error("nothing was written");
