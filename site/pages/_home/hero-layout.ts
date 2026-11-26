/*
 * The window the hero pulls apart: an abstract application window as a list of rounded
 * rectangles, grouped in the layers a UI is painted in. The page draws it twice from this
 * one list. HeroModel.astro draws it flat as an SVG, for before the 3D scene loads and for
 * browsers without WebGL. hero3d.ts builds the same slabs in three.js.
 *
 * Units are the window's own: 400 wide, 280 tall, x to the right and y down.
 */

/** What a slab is, which decides its color. The stylesheet holds one color per tone and theme. */
export type Tone = "base" | "panel" | "raised" | "control" | "text" | "dim" | "accent" | "onaccent";

export interface Slab {
  x: number;
  y: number;
  w: number;
  h: number;
  /** Corner radius. */
  r: number;
  /** The paint layer, from 0 at the back. The layers separate when the window is pulled apart. */
  layer: number;
  /** The order inside a layer, for slabs that sit on one another. */
  order: number;
  tone: Tone;
}

export const WINDOW = { width: 400, height: 280 };

/** The layers, back to front. */
export const LAYERS = ["window", "panels", "controls", "content", "overlay"] as const;

const slab = (layer: number, tone: Tone, x: number, y: number, w: number, h: number, r: number, order = 0): Slab => ({
  x,
  y,
  w,
  h,
  r,
  layer,
  order,
  tone,
});

const rows = [0, 1, 2, 3, 4, 5];
const SELECTED_ROW = 1;
const rowText = [46, 58, 38, 52, 44, 34];

export const slabs: Slab[] = [
  // 0: the window itself.
  slab(0, "base", 0, 0, 400, 280, 14),

  // 1: the panels: a title bar, a sidebar, and the content area.
  slab(1, "panel", 8, 8, 384, 30, 8),
  slab(1, "panel", 8, 46, 108, 226, 8),
  slab(1, "panel", 124, 46, 268, 226, 8),

  // 2: the controls.
  slab(2, "control", 150, 15, 100, 16, 8),
  slab(2, "control", 340, 17, 12, 12, 6),
  slab(2, "control", 358, 17, 12, 12, 6),
  slab(2, "control", 376, 17, 12, 12, 6),
  ...rows.map((row) => slab(2, row === SELECTED_ROW ? "accent" : "control", 16, 56 + row * 26, 92, 20, 5)),
  slab(2, "raised", 134, 56, 248, 96, 8),
  slab(2, "control", 134, 162, 78, 24, 6),
  slab(2, "accent", 216, 162, 78, 24, 6),
  slab(2, "control", 298, 162, 84, 24, 6),
  slab(2, "control", 134, 202, 160, 6, 3),
  slab(2, "control", 346, 196, 36, 18, 9),
  slab(2, "control", 250, 238, 60, 24, 6),
  slab(2, "accent", 316, 238, 66, 24, 6),

  // 3: what the controls hold: the text, as bars, and the marks.
  ...rows.map((row) => slab(3, row === SELECTED_ROW ? "onaccent" : "dim", 24, 63 + row * 26, rowText[row], 6, 3)),
  slab(3, "text", 146, 68, 92, 8, 4),
  slab(3, "dim", 146, 88, 204, 5, 2.5),
  slab(3, "dim", 146, 100, 176, 5, 2.5),
  slab(3, "dim", 146, 112, 128, 5, 2.5),
  slab(3, "control", 346, 68, 24, 24, 6),
  slab(3, "dim", 154, 171, 38, 6, 3),
  slab(3, "onaccent", 236, 171, 38, 6, 3),
  slab(3, "dim", 322, 171, 36, 6, 3),
  slab(3, "accent", 134, 202, 92, 6, 3),
  slab(3, "text", 219, 198, 14, 14, 7),
  slab(3, "text", 366, 199, 12, 12, 6),
  slab(3, "dim", 264, 247, 32, 6, 3),
  slab(3, "onaccent", 331, 247, 36, 6, 3),

  // 4: an overlay: a menu over the content.
  slab(4, "raised", 236, 92, 124, 88, 8, 0),
  slab(4, "control", 242, 98, 112, 24, 5, 1),
  slab(4, "text", 250, 107, 58, 6, 3, 2),
  slab(4, "dim", 250, 133, 72, 6, 3, 2),
  slab(4, "dim", 250, 157, 46, 6, 3, 2),
];
