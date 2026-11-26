/*
 * The motion runtime of the landing page. Each function wires one behavior to
 * data attributes under a root and returns a cleanup, so a page can mount on
 * `astro:page-load` and tear down on `astro:before-swap`.
 *
 * Nothing here listens to scroll without a requestAnimationFrame throttle, and everything
 * that moves is a transform or an opacity set from CSS. The curves live in the stylesheets.
 */

export type Cleanup = () => void;

const noop: Cleanup = () => {};

export const prefersReducedMotion = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

/** Runs every cleanup in the list. */
export function all(...cleanups: Cleanup[]): Cleanup {
  return () => {
    for (const cleanup of cleanups) cleanup();
  };
}

/**
 * Scroll reveals. An element with `data-reveal` gets `data-in` the first time a tenth of it
 * is on screen, and keeps it. The stylesheet hides such an element only under a root that
 * carries `data-motion`, which `mount` sets, so the page reads in full without JavaScript.
 */
export function reveals(root: ParentNode): Cleanup {
  const targets = [...root.querySelectorAll<HTMLElement>("[data-reveal]")];
  if (targets.length === 0) return noop;
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        (entry.target as HTMLElement).dataset.in = "";
        observer.unobserve(entry.target);
      }
    },
    { threshold: 0.1, rootMargin: "0px 0px -8% 0px" },
  );
  for (const target of targets) observer.observe(target);
  return () => observer.disconnect();
}

/**
 * Scenes are the sections whose cards load in and then act. An element with `data-scene`
 * gets `data-in` once, when 30% of it is on screen, and carries `data-live` for as long as
 * any of it is on screen. `onLive` hears each change, so a story can pause off screen.
 */
export function scenes(root: ParentNode, onLive?: (scene: HTMLElement, live: boolean) => void): Cleanup {
  const targets = [...root.querySelectorAll<HTMLElement>("[data-scene]")];
  if (targets.length === 0) return noop;
  const intro = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        (entry.target as HTMLElement).dataset.in = "";
        intro.unobserve(entry.target);
      }
    },
    // A scene taller than the viewport can never show 30% of itself, so the bar drops for it.
    { threshold: [0.12, 0.3] },
  );
  const live = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      const scene = entry.target as HTMLElement;
      scene.toggleAttribute("data-live", entry.isIntersecting);
      onLive?.(scene, entry.isIntersecting);
    }
  });
  for (const target of targets) {
    intro.observe(target);
    live.observe(target);
  }
  return () => {
    intro.disconnect();
    live.disconnect();
  };
}

/**
 * A clock for one story. `draw(t, dt)` runs on every animation frame while the element is on
 * screen and the tab is visible. `t` counts only that time, in seconds, so a story resumes
 * where it paused. With reduced motion the clock never starts and the markup's own resting
 * state stays on screen.
 */
export function clock(element: Element, draw: (t: number, dt: number) => void): Cleanup {
  if (prefersReducedMotion()) return noop;
  let frame = 0;
  let last = 0;
  let t = 0;
  let visible = false;
  const tick = (now: number) => {
    const dt = Math.min(0.1, (now - last) / 1000);
    last = now;
    t += dt;
    draw(t, dt);
    frame = requestAnimationFrame(tick);
  };
  const start = () => {
    if (frame !== 0 || !visible || document.hidden) return;
    last = performance.now();
    frame = requestAnimationFrame(tick);
  };
  const stop = () => {
    cancelAnimationFrame(frame);
    frame = 0;
  };
  const observer = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    if (visible) start();
    else stop();
  });
  const onVisibility = () => (document.hidden ? stop() : start());
  observer.observe(element);
  document.addEventListener("visibilitychange", onVisibility);
  return () => {
    stop();
    observer.disconnect();
    document.removeEventListener("visibilitychange", onVisibility);
  };
}

/**
 * The tagline reveal. Inside `data-tagline`, each `data-word` gets `data-on` in reading
 * order as the block travels up the viewport: the first word when the block's top passes a
 * line 85% down, the last when its bottom passes a line 45% down. A word that is on stays
 * on. One scroll listener, throttled to an animation frame, serves every block and removes
 * itself when all words are on.
 */
export function taglines(root: ParentNode): Cleanup {
  const blocks = [...root.querySelectorAll<HTMLElement>("[data-tagline]")].map((block) => ({
    block,
    words: [...block.querySelectorAll<HTMLElement>("[data-word]")],
    lit: 0,
  }));
  if (blocks.length === 0) return noop;
  let frame = 0;
  let done = false;
  const update = () => {
    frame = 0;
    const from = innerHeight * 0.85;
    const to = innerHeight * 0.45;
    let pending = false;
    for (const entry of blocks) {
      if (entry.lit < entry.words.length) {
        const rect = entry.block.getBoundingClientRect();
        const progress = Math.min(1, Math.max(0, (from - rect.top) / (from - to + rect.height)));
        const count = Math.round(progress * entry.words.length);
        for (let index = entry.lit; index < count; index += 1) entry.words[index].dataset.on = "";
        entry.lit = Math.max(entry.lit, count);
      }
      if (entry.lit < entry.words.length) pending = true;
    }
    if (!pending) stop();
  };
  const onScroll = () => {
    if (frame === 0) frame = requestAnimationFrame(update);
  };
  const stop = () => {
    if (done) return;
    done = true;
    cancelAnimationFrame(frame);
    removeEventListener("scroll", onScroll);
    removeEventListener("resize", onScroll);
  };
  addEventListener("scroll", onScroll, { passive: true });
  addEventListener("resize", onScroll, { passive: true });
  update();
  return stop;
}

/**
 * The page's own navigation bar.
 *
 *   [data-nav]            the bar. Gets `data-open` while the menu is open and `data-scrolled`
 *                         once the page has left the top.
 *   [data-nav-toggle]     the menu button. Its `aria-expanded` follows the menu.
 *   [data-nav-panel]      the full height menu. It is `inert` while closed.
 *   [data-nav-link]       a link to a section of this page. The one whose section is on
 *                         screen gets `aria-current="true"`.
 *   [data-home-search]    opens the site search, which lives in Blume's hidden header.
 *
 * The open menu closes on Escape, on a link, and when the window grows past the breakpoint
 * the stylesheet hides the toggle at.
 */
export function navigation(root: ParentNode): Cleanup {
  const nav = root.querySelector<HTMLElement>("[data-nav]");
  if (!nav) return noop;
  const toggle = nav.querySelector<HTMLButtonElement>("[data-nav-toggle]");
  const panel = root.querySelector<HTMLElement>("[data-nav-panel]");
  const controller = new AbortController();
  const { signal } = controller;

  const setOpen = (open: boolean) => {
    nav.toggleAttribute("data-open", open);
    panel?.toggleAttribute("data-open", open);
    panel?.toggleAttribute("inert", !open);
    toggle?.setAttribute("aria-expanded", String(open));
    document.documentElement.toggleAttribute("data-home-menu", open);
  };
  setOpen(false);

  toggle?.addEventListener("click", () => setOpen(!nav.hasAttribute("data-open")), { signal });
  panel?.addEventListener(
    "click",
    (event) => {
      if ((event.target as Element).closest("a")) setOpen(false);
    },
    { signal },
  );
  document.addEventListener(
    "keydown",
    (event) => {
      if (event.key !== "Escape" || !nav.hasAttribute("data-open")) return;
      setOpen(false);
      toggle?.focus();
    },
    { signal },
  );
  addEventListener(
    "resize",
    () => {
      // The toggle is hidden on wide screens, and a menu nobody can close must not stay open.
      if (toggle && toggle.offsetParent === null) setOpen(false);
    },
    { signal, passive: true },
  );

  for (const button of root.querySelectorAll<HTMLElement>("[data-home-search]")) {
    button.addEventListener(
      "click",
      () => {
        setOpen(false);
        document.querySelector<HTMLElement>("[data-blume-search-open]")?.click();
      },
      { signal },
    );
  }

  // Whether the page has left the top, without a scroll listener: a marker at the top of the
  // document leaves the viewport.
  const marker = document.createElement("div");
  marker.setAttribute("aria-hidden", "true");
  marker.style.cssText = "position:absolute;top:0;left:0;width:1px;height:24px;pointer-events:none;visibility:hidden";
  document.body.prepend(marker);
  const top = new IntersectionObserver(([entry]) => nav.toggleAttribute("data-scrolled", !entry.isIntersecting));
  top.observe(marker);

  // The link of the section that crosses the middle of the viewport is the current one.
  const sectionLinks = new Map<Element, HTMLElement[]>();
  for (const link of root.querySelectorAll<HTMLAnchorElement>("[data-nav-link]")) {
    const id = link.hash.slice(1);
    const section = id ? document.getElementById(id) : null;
    if (!section) continue;
    sectionLinks.set(section, [...(sectionLinks.get(section) ?? []), link]);
  }
  const spy = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        for (const link of sectionLinks.get(entry.target) ?? []) {
          if (entry.isIntersecting) link.setAttribute("aria-current", "true");
          else link.removeAttribute("aria-current");
        }
      }
    },
    { rootMargin: "-45% 0px -55% 0px" },
  );
  for (const section of sectionLinks.keys()) spy.observe(section);

  return () => {
    controller.abort();
    top.disconnect();
    spy.disconnect();
    marker.remove();
    setOpen(false);
  };
}

/**
 * Copy buttons. A `data-copy` button copies its value. For 1.8 seconds it carries
 * `data-copied`, or `data-copy-failed` when the browser refused, and a `data-copy-status`
 * element inside it says so for screen readers and for the error text.
 */
export function copies(root: ParentNode): Cleanup {
  const controller = new AbortController();
  const timers = new Map<HTMLElement, number>();
  for (const button of root.querySelectorAll<HTMLElement>("[data-copy]")) {
    button.addEventListener(
      "click",
      async () => {
        const status = button.querySelector<HTMLElement>("[data-copy-status]");
        let ok = true;
        try {
          await navigator.clipboard.writeText(button.dataset.copy ?? "");
        } catch {
          ok = false;
        }
        button.toggleAttribute("data-copied", ok);
        button.toggleAttribute("data-copy-failed", !ok);
        if (status) status.textContent = ok ? "Copied to the clipboard" : "Copy failed. Select the text and copy it by hand.";
        clearTimeout(timers.get(button));
        timers.set(
          button,
          window.setTimeout(() => {
            button.removeAttribute("data-copied");
            button.removeAttribute("data-copy-failed");
            if (status) status.textContent = "";
          }, 1800),
        );
      },
      { signal: controller.signal },
    );
  }
  return () => {
    controller.abort();
    for (const timer of timers.values()) clearTimeout(timer);
  };
}

/** Marks the root as scripted, which lets the stylesheet hide what the reveals will show. */
export function mount(root: HTMLElement, ...cleanups: Cleanup[]): Cleanup {
  root.dataset.motion = "";
  return all(...cleanups, () => delete root.dataset.motion);
}

/* ------------------------------------------------------------------- easing and tracks */

export const clamp = (value: number, low = 0, high = 1) => Math.min(high, Math.max(low, value));
export const lerp = (from: number, to: number, k: number) => from + (to - from) * k;
/** The curve of wipes, fills, and anything that travels between two rests. */
export const easeInOut = (k: number) => (k < 0.5 ? 4 * k * k * k : 1 - (-2 * k + 2) ** 3 / 2);

type Key = [time: number, value: number | number[]];

/**
 * A keyframe track: `[[time, value], ...]`, eased per segment. Values are numbers or arrays
 * of numbers. Before the first key it holds the first value, after the last the last.
 */
export function track(keys: Key[], t: number, ease: (k: number) => number = easeInOut): number | number[] {
  if (t <= keys[0][0]) return keys[0][1];
  for (let index = 1; index < keys.length; index += 1) {
    const [t0, v0] = keys[index - 1];
    const [t1, v1] = keys[index];
    if (t > t1) continue;
    const k = ease(clamp((t - t0) / (t1 - t0 || 1)));
    if (Array.isArray(v0) && Array.isArray(v1)) return v0.map((value, at) => lerp(value, v1[at], k));
    return lerp(v0 as number, v1 as number, k);
  }
  return keys[keys.length - 1][1];
}

/** `track` for a single number. */
export const value = (keys: Key[], t: number, ease?: (k: number) => number) => track(keys, t, ease) as number;
