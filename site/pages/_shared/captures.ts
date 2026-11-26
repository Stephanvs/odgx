/*
 * The captures a visitor can operate: the hello window and the looks of the styling card.
 * Neither is a mockup. scripts/captures.mjs ran the programs hidden and saved the frame
 * odgx drew for every state this file can reach, and a click here swaps to that frame.
 *
 * The hello window dispatches an event on each change, so the page can list its frames:
 *   hello:frame      detail { count, hover, why: "Input" | "Hover" }
 */
import type { Cleanup } from "./motion";

const noop: Cleanup = () => {};

const loaded = new Set<string>();

/** Resolves once the image is decoded, so a swap never shows a half loaded frame. */
function load(url: string): Promise<void> {
  if (loaded.has(url)) return Promise.resolve();
  const image = new Image();
  image.src = url;
  return image
    .decode()
    .catch(() => undefined)
    .then(() => {
      loaded.add(url);
    });
}

/* --------------------------------------------------------------------------- hello */

/** The click counts scripts/captures.mjs recorded. The real window counts on. */
export const HELLO_CLICKS = 12;

export const helloFrame = (count: number, hover: boolean) => `/captures/hello/${hover ? "hover" : "rest"}-${count}.webp`;

/**
 * Wires every `data-hello` under the root: an image `data-hello-frame` and a button
 * `data-hello-button` laid over the window's own button. `data-hello-reset` buttons set the
 * count back to zero. At the last recorded count the stage gets `data-hello-end`.
 */
export function helloDemo(root: ParentNode): Cleanup {
  const stages = [...root.querySelectorAll<HTMLElement>("[data-hello]")];
  if (stages.length === 0) return noop;
  const controller = new AbortController();
  const { signal } = controller;

  for (const stage of stages) {
    const frame = stage.querySelector<HTMLImageElement>("[data-hello-frame]");
    const button = stage.querySelector<HTMLButtonElement>("[data-hello-button]");
    const status = stage.querySelector<HTMLElement>("[data-hello-status]");
    if (!frame || !button) continue;
    let count = 0;
    let hover = false;
    let request = 0;

    const show = async (why: "Input" | "Hover") => {
      const mine = (request += 1);
      const url = helloFrame(count, hover);
      await load(url);
      if (mine !== request) return;
      frame.src = url;
      stage.dataset.count = String(count);
      stage.toggleAttribute("data-hello-end", count >= HELLO_CLICKS);
      stage.dispatchEvent(new CustomEvent("hello:frame", { bubbles: true, detail: { count, hover, why } }));
    };
    const setHover = (next: boolean) => {
      if (hover === next) return;
      hover = next;
      void show("Hover");
      if (hover) void load(helloFrame(Math.min(count + 1, HELLO_CLICKS), true));
    };

    button.addEventListener("pointerenter", () => setHover(true), { signal });
    button.addEventListener("pointerleave", () => setHover(false), { signal });
    button.addEventListener("focus", () => setHover(true), { signal });
    button.addEventListener("blur", () => setHover(false), { signal });
    button.addEventListener(
      "click",
      () => {
        if (count >= HELLO_CLICKS) return;
        count += 1;
        hover = true;
        if (status) status.textContent = `Clicked ${count} times`;
        void show("Input");
        void load(helloFrame(Math.min(count + 1, HELLO_CLICKS), true));
      },
      { signal },
    );
    for (const reset of stage.querySelectorAll<HTMLElement>("[data-hello-reset]")) {
      reset.addEventListener(
        "click",
        () => {
          count = 0;
          if (status) status.textContent = "Clicked 0 times";
          void show("Input");
        },
        { signal },
      );
    }
    loaded.add(helloFrame(0, false));
  }
  return () => controller.abort();
}

/* ---------------------------------------------------------------------------- kits */

export const kitFrame = (look: string) => `/captures/kits/${look}.webp`;

/**
 * Wires every `data-kits` under the root: an image `data-kits-frame`, one button per look
 * with `data-kit="<look>"`, and any number of elements with `data-kit-show="<look>"`, which
 * are shown only for their look. A pick swaps the frame scripts/captures.mjs saved for that
 * look. The stage carries `data-look`, and `data-touched` once a visitor has picked.
 *
 * `pick` on the returned controls does the same from code, for a story that cycles the looks
 * until a visitor takes over.
 */
export function kitDemo(root: ParentNode): { stop: Cleanup; pick: (stage: HTMLElement, look: string) => void } {
  const controller = new AbortController();
  const { signal } = controller;
  const requests = new WeakMap<HTMLElement, number>();

  const pick = (stage: HTMLElement, look: string) => {
    if (stage.dataset.look === look) return;
    stage.dataset.look = look;
    for (const button of stage.querySelectorAll<HTMLElement>("[data-kit]")) {
      button.setAttribute("aria-pressed", String(button.dataset.kit === look));
    }
    for (const part of stage.querySelectorAll<HTMLElement>("[data-kit-show]")) {
      part.hidden = part.dataset.kitShow !== look;
    }
    const frame = stage.querySelector<HTMLImageElement>("[data-kits-frame]");
    if (!frame) return;
    const mine = (requests.get(stage) ?? 0) + 1;
    requests.set(stage, mine);
    const url = kitFrame(look);
    void load(url).then(() => {
      if (requests.get(stage) !== mine) return;
      frame.src = url;
      const alt = stage.querySelector<HTMLElement>(`[data-kit="${look}"]`)?.dataset.kitAlt;
      if (alt) frame.alt = alt;
    });
  };

  for (const stage of root.querySelectorAll<HTMLElement>("[data-kits]")) {
    stage.addEventListener(
      "click",
      (event) => {
        const button = (event.target as Element).closest<HTMLElement>("[data-kit]");
        if (!button || !stage.contains(button)) return;
        stage.toggleAttribute("data-touched", true);
        pick(stage, button.dataset.kit ?? "");
      },
      { signal },
    );
    // The frames are small, so all of them load as soon as the pointer or the keyboard arrives.
    const warm = () => {
      for (const button of stage.querySelectorAll<HTMLElement>("[data-kit]")) void load(kitFrame(button.dataset.kit ?? ""));
    };
    stage.addEventListener("pointerenter", warm, { signal, once: true });
    stage.addEventListener("focusin", warm, { signal, once: true });
  }
  return { stop: () => controller.abort(), pick };
}
