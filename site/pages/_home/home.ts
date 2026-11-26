/*
 * The script of the landing page. The shared runtime does the reveals, the
 * navigation, the tagline, and the two operable captures. This file adds what only this
 * design has: the two frame readouts and the story each benefit card acts out.
 *
 * A story runs on the shared clock, so it pauses off screen and never starts under reduced
 * motion. Each one leaves the resting design in the markup, acts, and returns to it.
 */
import { helloDemo, kitDemo } from "../_shared/captures";
import { clock, copies, easeInOut, mount, navigation, reveals, scenes, taglines, value } from "../_shared/motion";
import type { Cleanup } from "../_shared/motion";
import { ROWS, symbol } from "./visuals/symbols";

const noop: Cleanup = () => {};
const count = new Intl.NumberFormat("en-US");
const four = (n: number | string) => String(n).padStart(4, "0");

/** Seconds a story waits after its card comes on screen, so the card has landed first. */
const START = 1.4;

function write(element: Element | null | undefined, text: string) {
  if (element && element.textContent !== text) element.textContent = text;
}

/* ------------------------------------------------------------------ the frame readouts */

/**
 * The 3D model in the hero, and the readout under it. three.js loads on demand, after the
 * page has painted. The readout counts the frames the model really drew and names the
 * reason for the last one, then says the loop is idle.
 */
function heroModel(root: HTMLElement): Cleanup {
  const model = root.querySelector<HTMLElement>("[data-model]");
  const box = root.querySelector<HTMLElement>("[data-hero-live]");
  const out = root.querySelector<HTMLElement>("[data-hero-readout]");
  if (!model) return noop;
  let stop: (() => void) | null = null;
  let gone = false;
  void import("./hero3d").then(({ mountHero3d }) => {
    if (gone) return;
    stop = mountHero3d(model, ({ frames, why, live }) => {
      box?.toggleAttribute("data-live", live);
      if (out) out.textContent = live ? `frame ${String(frames).padStart(4, "0")} · why=${why}` : `idle · ${frames} frames so far`;
    });
  });
  return () => {
    gone = true;
    stop?.();
    box?.removeAttribute("data-live");
  };
}

/** Beside the hello window: one line per frame the visitor caused, newest last. */
function helloLog(root: HTMLElement): Cleanup {
  const list = root.querySelector<HTMLElement>("[data-hello-log]");
  const state = root.querySelector<HTMLElement>("[data-hello-state]");
  if (!list) return noop;
  let frames = 0;
  let clicks = 0;
  let timer = 0;
  const onFrame = (event: Event) => {
    const detail = (event as CustomEvent<{ count: number; hover: boolean; why: string }>).detail;
    frames += 1;
    let what = detail.hover ? "pointer on the button" : "pointer off the button";
    if (detail.why === "Input") what = detail.count < clicks ? "started again" : `click, state.clicks = ${detail.count}`;
    clicks = detail.count;
    const item = document.createElement("li");
    for (const text of [`frame ${four(frames)}`, "why=Input", what]) {
      const part = document.createElement("span");
      part.textContent = text;
      item.append(part);
    }
    list.querySelector("[data-hello-empty]")?.remove();
    list.append(item);
    while (list.children.length > 4) list.firstElementChild?.remove();
    if (state) {
      state.dataset.live = "";
      write(state.querySelector("[data-hello-state-text]"), "building a frame");
      clearTimeout(timer);
      timer = window.setTimeout(() => {
        delete state.dataset.live;
        write(state.querySelector("[data-hello-state-text]"), "idle, no frames");
      }, 1200);
    }
  };
  root.addEventListener("hello:frame", onFrame);
  return () => {
    root.removeEventListener("hello:frame", onFrame);
    clearTimeout(timer);
  };
}

/* ------------------------------------------------------------------------- the stories */

/** The recorded trace replays at its own speed. Ticks light as the playhead reaches them. */
function idleStory(root: HTMLElement): Cleanup {
  const viz = root.querySelector<HTMLElement>('[data-story="idle"]');
  if (!viz) return noop;
  const ticks = [...viz.querySelectorAll<HTMLElement>(".idle__tick")].map((element) => ({
    element,
    at: Number(element.dataset.at),
    label: `frame ${four(element.dataset.n ?? 0)} · why=${element.dataset.why} · ${element.dataset.cpu} ms`,
    presented: element.classList.contains("is-presented"),
  }));
  const gaps = [...viz.querySelectorAll<HTMLElement>(".idle__gap")];
  const playhead = viz.querySelector<HTMLElement>("[data-idle-playhead]");
  const live = viz.querySelector<HTMLElement>("[data-idle-live]");
  const readout = viz.querySelector<HTMLElement>("[data-idle-readout]");
  const frames = viz.querySelector<HTMLElement>("[data-idle-frames]");
  const presented = viz.querySelector<HTMLElement>("[data-idle-presented]");
  const session = Number(viz.dataset.duration);
  const LEAD = 0.6;
  const REST = 2.4;
  const loop = LEAD + session / 1000 + REST;
  let phase: "rest" | "lead" | "play" = "rest";
  let next = 0;
  let shown = 0;

  const rest = () => {
    phase = "rest";
    delete viz.dataset.playing;
    for (const tick of ticks) delete tick.element.dataset.off;
    for (const gap of gaps) delete gap.dataset.now;
    if (live) delete live.dataset.live;
    write(readout, "idle");
    write(frames, String(ticks.length));
    write(presented, String(ticks.filter((tick) => tick.presented).length));
  };

  const stop = clock(viz, (t) => {
    const cycle = (t - START) % loop;
    if (t < START) return;
    if (cycle < LEAD) {
      if (phase === "lead") return;
      phase = "lead";
      next = 0;
      shown = 0;
      viz.dataset.playing = "";
      for (const tick of ticks) tick.element.dataset.off = "";
      if (playhead) playhead.style.transform = "translateX(0%)";
      write(frames, "0");
      write(presented, "0");
      return;
    }
    const now = (cycle - LEAD) * 1000;
    if (now > session) {
      if (phase !== "rest") rest();
      return;
    }
    phase = "play";
    while (next < ticks.length && ticks[next].at <= now) {
      delete ticks[next].element.dataset.off;
      if (ticks[next].presented) shown += 1;
      next += 1;
    }
    if (playhead) playhead.style.transform = `translateX(${((now / session) * 100).toFixed(3)}%)`;
    const last = next > 0 ? ticks[next - 1] : undefined;
    const busy = last !== undefined && now - last.at < 150;
    if (live) live.toggleAttribute("data-live", busy);
    write(readout, busy && last ? last.label : "idle");
    write(frames, String(next));
    write(presented, String(shown));
    for (const gap of gaps) {
      const from = Number(gap.dataset.from);
      const to = Number(gap.dataset.to);
      gap.toggleAttribute("data-now", now >= from + 150 && now <= to);
    }
  });
  return () => {
    stop();
    rest();
    if (playhead) playhead.style.transform = "";
  };
}

/** A highlight walks down the test. Each line with a mark sets it as the highlight arrives. */
function testStory(root: HTMLElement): Cleanup {
  const viz = root.querySelector<HTMLElement>('[data-story="test"]');
  if (!viz) return noop;
  const cursor = viz.querySelector<HTMLElement>("[data-test-cursor]");
  const marks = [...viz.querySelectorAll<HTMLElement>("[data-test-mark]")].map((element) => ({
    element,
    row: Number(element.dataset.testMark),
    expect: element.classList.contains("test__mark--expect"),
  }));
  const counter = viz.querySelector<HTMLElement>("[data-test-count]");
  const rows = viz.querySelectorAll(".line").length;
  const total = marks.filter((mark) => mark.expect).length;
  const STEP = 0.32;
  const LEAD = 0.6;
  const REST = 2.6;
  const loop = LEAD + rows * STEP + REST;
  let phase: "rest" | "lead" | "play" = "rest";

  const rest = () => {
    phase = "rest";
    delete viz.dataset.playing;
    for (const mark of marks) delete mark.element.dataset.pending;
    write(counter, String(total));
  };

  const stop = clock(viz, (t) => {
    if (t < START + 0.6) return;
    const cycle = (t - START - 0.6) % loop;
    if (cycle < LEAD) {
      if (phase === "lead") return;
      phase = "lead";
      viz.dataset.playing = "";
      for (const mark of marks) mark.element.dataset.pending = "";
      if (cursor) cursor.style.transform = "translateY(0rem)";
      write(counter, "0");
      return;
    }
    const row = Math.floor((cycle - LEAD) / STEP);
    if (row >= rows) {
      if (phase !== "rest") rest();
      return;
    }
    phase = "play";
    if (cursor) cursor.style.transform = `translateY(${row}rem)`;
    let passed = 0;
    for (const mark of marks) {
      const done = mark.row <= row;
      mark.element.toggleAttribute("data-pending", !done);
      if (done && mark.expect) passed += 1;
    }
    write(counter, String(passed));
  });
  return () => {
    stop();
    rest();
    if (cursor) cursor.style.transform = "";
  };
}

/**
 * Until a visitor picks a look, the card steps through them and comes back to the first. It
 * waits while the pointer or the keyboard is on the card, so nobody loses the code they read.
 */
function kitsStory(root: HTMLElement): Cleanup {
  const demo = kitDemo(root);
  const stage = root.querySelector<HTMLElement>('[data-story="kits"]');
  if (!stage) return demo.stop;
  const order = [...stage.querySelectorAll<HTMLElement>("[data-kit]")].map((button) => button.dataset.kit ?? "");
  const hold = 2.6;
  let elapsed = 0;
  const stop = clock(stage, (t, dt) => {
    if (t < START + 1.2 || stage.hasAttribute("data-touched")) return;
    if (stage.matches(":hover") || stage.contains(document.activeElement)) return;
    elapsed += dt;
    demo.pick(stage, order[Math.floor(elapsed / hold) % order.length]);
  });
  return () => {
    stop();
    demo.stop();
  };
}

/** The list scrolls from its first row to its last and back. Only the rows in view ever hold text. */
function scaleStory(root: HTMLElement): Cleanup {
  const viz = root.querySelector<HTMLElement>('[data-story="scale"]');
  if (!viz) return noop;
  const sheet = viz.querySelector<HTMLElement>("[data-scale-rows]");
  const rows = [...viz.querySelectorAll<HTMLElement>("[data-scale-row]")].map((element) => ({
    element,
    name: element.querySelector<HTMLElement>("[data-scale-name]"),
    path: element.querySelector<HTMLElement>("[data-scale-path]"),
  }));
  const thumb = viz.querySelector<HTMLElement>("[data-scale-thumb]");
  const first = viz.querySelector<HTMLElement>("[data-scale-first]");
  // The last element is the partly shown row under the view, so one fewer row fits in full.
  const last = ROWS - (rows.length - 1);
  const keys: [number, number][] = [
    [0, 0],
    [0.8, 0],
    [4.2, last],
    [5.2, last],
    [7, 0],
    [8.4, 0],
  ];
  const loop = 8.4;
  let filled = -1;

  const fill = (from: number) => {
    if (from === filled) return;
    filled = from;
    rows.forEach((row, offset) => {
      const index = from + offset;
      const inside = index < ROWS;
      row.element.style.visibility = inside ? "" : "hidden";
      if (!inside) return;
      const entry = symbol(index);
      row.element.dataset.kind = String(entry.kind);
      write(row.name, entry.name);
      write(row.path, entry.path);
    });
    write(first, count.format(from + 1));
  };

  const stop = clock(viz, (t) => {
    if (t < START + 0.3) return;
    const y = value(keys, (t - START - 0.3) % loop, easeInOut);
    const from = Math.floor(y);
    fill(from);
    if (sheet) sheet.style.transform = `translateY(${(-(y - from) * 1.5).toFixed(4)}rem)`;
    if (thumb) thumb.style.transform = `translateY(${((y / last) * 100).toFixed(3)}%)`;
  });
  return () => {
    stop();
    fill(0);
    if (sheet) sheet.style.transform = "";
    if (thumb) thumb.style.transform = "";
  };
}

/** A line crosses the two pictures being compared with the reference, and the results return. */
function backendsStory(root: HTMLElement): Cleanup {
  const viz = root.querySelector<HTMLElement>('[data-story="backends"]');
  if (!viz) return noop;
  const scans = [...viz.querySelectorAll<HTMLElement>("[data-backends-scan]")];
  const results = [...viz.querySelectorAll<HTMLElement>("[data-backends-diff]")];
  const counter = viz.querySelector<HTMLElement>("[data-backends-count]");
  const pixels = Number(viz.dataset.pixels);
  const LEAD = 0.5;
  const SCAN = 2.6;
  const REST = 3.4;
  const loop = LEAD + SCAN + REST;
  let phase: "rest" | "lead" | "play" = "rest";

  const rest = () => {
    phase = "rest";
    delete viz.dataset.playing;
    for (const result of results) delete result.dataset.pending;
    write(counter, count.format(pixels));
  };

  const stop = clock(viz, (t) => {
    if (t < START + 0.9) return;
    const cycle = (t - START - 0.9) % loop;
    if (cycle < LEAD) {
      if (phase === "lead") return;
      phase = "lead";
      viz.dataset.playing = "";
      for (const result of results) result.dataset.pending = "";
      for (const scan of scans) scan.style.transform = "translateX(0%)";
      write(counter, "0");
      return;
    }
    if (cycle > LEAD + SCAN) {
      if (phase !== "rest") rest();
      return;
    }
    phase = "play";
    const progress = easeInOut((cycle - LEAD) / SCAN);
    for (const scan of scans) scan.style.transform = `translateX(${(progress * 100).toFixed(3)}%)`;
    write(counter, count.format(Math.round(progress * pixels)));
  });
  return () => {
    stop();
    rest();
    for (const scan of scans) scan.style.transform = "";
  };
}

/* ------------------------------------------------------------------------------ mount */

export function mountHome(root: HTMLElement): Cleanup {
  return mount(
    root,
    navigation(root),
    copies(root),
    reveals(root),
    scenes(root),
    taglines(root),
    helloDemo(root),
    heroModel(root),
    helloLog(root),
    idleStory(root),
    testStory(root),
    kitsStory(root),
    scaleStory(root),
    backendsStory(root),
  );
}
