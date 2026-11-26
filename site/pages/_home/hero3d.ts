/*
 * The 3D model in the hero: a window as a stack of rounded slabs, one per rectangle a UI
 * paints. It rests pulled apart and turned. The pointer steers it and pulls the layers
 * further apart, and a press flattens it into one frame.
 *
 * Like an odgx window, the scene draws only when something changes. `request` starts the
 * loop, the loop runs until the pose has settled, and then no frame runs until the next
 * input. `onFrame` hears each frame and the moment the loop stops, for the readout.
 *
 * home.ts imports this file on demand, so three.js loads after the page has painted.
 */
import {
  BufferGeometry,
  Color,
  DirectionalLight,
  ExtrudeGeometry,
  Float32BufferAttribute,
  Group,
  HemisphereLight,
  LineBasicMaterial,
  LineSegments,
  Mesh,
  MeshStandardMaterial,
  PCFSoftShadowMap,
  PerspectiveCamera,
  Scene,
  Shape,
  WebGLRenderer,
} from "three";
import { LAYERS, WINDOW, slabs } from "./hero-layout";
import type { Tone } from "./hero-layout";

export type FrameReason = "Intro" | "Pointer" | "Press" | "Theme" | "Resize" | "Key";

export interface FrameReport {
  frames: number;
  why: FrameReason;
  /** False on the report that follows the last frame of a run. */
  live: boolean;
}

/** World units per window unit: the window is 4 wide and 2.8 tall. */
const UNIT = 0.01;
/** The distance between two layers when the window is pulled fully apart. */
const GAP = 0.5;
/** The distance between two layers when it is pressed flat: the slabs still rest on one another. */
const RELIEF = 0.034;
const ORDER_STEP = 0.016;

const THICKNESS: Record<Tone, number> = {
  base: 0.05,
  panel: 0.028,
  raised: 0.028,
  control: 0.022,
  accent: 0.022,
  text: 0.012,
  dim: 0.012,
  onaccent: 0.012,
};

const TONES = Object.keys(THICKNESS) as Tone[];

/** The pose at rest: partly apart, turned and tilted so the depth shows. */
const REST = { apart: 0.62, tilt: 0.34, turn: -0.6 };
const FLAT = { apart: 0, tilt: 0, turn: 0 };

function roundedRect(width: number, height: number, radius: number): Shape {
  const r = Math.min(radius, width / 2, height / 2);
  const x = -width / 2;
  const y = -height / 2;
  const shape = new Shape();
  shape.moveTo(x + r, y);
  shape.lineTo(x + width - r, y);
  shape.absarc(x + width - r, y + r, r, -Math.PI / 2, 0, false);
  shape.lineTo(x + width, y + height - r);
  shape.absarc(x + width - r, y + height - r, r, 0, Math.PI / 2, false);
  shape.lineTo(x + r, y + height);
  shape.absarc(x + r, y + height - r, r, Math.PI / 2, Math.PI, false);
  shape.lineTo(x, y + r);
  shape.absarc(x + r, y + r, r, Math.PI, Math.PI * 1.5, false);
  return shape;
}

/**
 * Builds the scene on the stage's canvas. Returns a cleanup, or null when the browser has
 * no WebGL, in which case the flat drawing in the markup stays.
 */
export function mountHero3d(model: HTMLElement, onFrame: (report: FrameReport) => void): (() => void) | null {
  const stage = model.querySelector<HTMLElement>("[data-model-stage]");
  const canvas = model.querySelector<HTMLCanvasElement>("[data-model-canvas]");
  if (!stage || !canvas) return null;

  let renderer: WebGLRenderer;
  try {
    renderer = new WebGLRenderer({ canvas, antialias: true, alpha: true });
  } catch {
    return null;
  }
  renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
  renderer.setClearColor(0x000000, 0);
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = PCFSoftShadowMap;

  const scene = new Scene();
  const camera = new PerspectiveCamera(24, 4 / 3, 0.1, 60);

  /* ------------------------------------------------------------------------ the slabs */
  const materials = Object.fromEntries(
    TONES.map((tone) => [tone, new MeshStandardMaterial({ roughness: tone === "accent" ? 0.55 : 0.86, metalness: 0 })]),
  ) as Record<Tone, MeshStandardMaterial>;
  const lineMaterial = new LineBasicMaterial({ transparent: true, opacity: 0 });

  /** Turns with the pointer. */
  const pivot = new Group();
  /** Holds the layers, and slides back as they separate so the stack stays centered. */
  const stack = new Group();
  pivot.add(stack);
  scene.add(pivot);

  const layers = LAYERS.map(() => new Group());
  for (const layer of layers) stack.add(layer);
  const geometries: BufferGeometry[] = [];
  for (const item of slabs) {
    const depth = THICKNESS[item.tone];
    const geometry = new ExtrudeGeometry(roundedRect(item.w * UNIT, item.h * UNIT, item.r * UNIT), {
      depth,
      bevelEnabled: true,
      bevelThickness: 0.004,
      bevelSize: 0.004,
      bevelSegments: 2,
      curveSegments: 10,
    });
    geometries.push(geometry);
    const mesh = new Mesh(geometry, materials[item.tone]);
    mesh.position.set((item.x + item.w / 2 - WINDOW.width / 2) * UNIT, (WINDOW.height / 2 - item.y - item.h / 2) * UNIT, item.order * ORDER_STEP);
    mesh.castShadow = true;
    mesh.receiveShadow = true;
    layers[item.layer].add(mesh);
  }

  // Four lines join the corners of the back layer to the front one, as in an exploded drawing.
  const corners = [
    [-1, -1],
    [1, -1],
    [1, 1],
    [-1, 1],
  ].map(([sx, sy]) => [(sx * (WINDOW.width - 20) * UNIT) / 2, (sy * (WINDOW.height - 20) * UNIT) / 2]);
  const guideGeometry = new BufferGeometry();
  const guidePositions = new Float32BufferAttribute(new Float32Array(corners.length * 6), 3);
  guideGeometry.setAttribute("position", guidePositions);
  const guides = new LineSegments(guideGeometry, lineMaterial);
  stack.add(guides);

  /* ------------------------------------------------------------------------ the light */
  const sky = new HemisphereLight(0xffffff, 0xffffff, 1);
  const sun = new DirectionalLight(0xffffff, 1);
  sun.position.set(-3.4, 4.6, 7);
  sun.castShadow = true;
  sun.shadow.mapSize.set(2048, 2048);
  sun.shadow.camera.left = -4.2;
  sun.shadow.camera.right = 4.2;
  sun.shadow.camera.top = 4.2;
  sun.shadow.camera.bottom = -4.2;
  sun.shadow.camera.near = 1;
  sun.shadow.camera.far = 24;
  sun.shadow.bias = -0.0006;
  sun.shadow.normalBias = 0.012;
  sun.shadow.radius = 5;
  scene.add(sky, sun);

  /* ----------------------------------------------------------------------- the colors */
  const paint = () => {
    const style = getComputedStyle(model);
    const read = (name: string) => style.getPropertyValue(name).trim();
    for (const tone of TONES) materials[tone].color = new Color(read(`--m-${tone}`) || "#888888");
    lineMaterial.color = new Color(read("--m-line") || "#888888");
    sky.intensity = Number(read("--m-sky")) || 2;
    sun.intensity = Number(read("--m-sun")) || 2;
    sky.groundColor = new Color(read("--m-ground") || "#808080");
  };
  paint();

  /* ------------------------------------------------------------------------- the pose */
  const pose = { ...FLAT };
  const target = { ...FLAT };
  const pointer = { x: 0, y: 0, inside: false };
  let flat = false;
  const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;

  const aim = () => {
    if (flat) {
      Object.assign(target, FLAT);
      return;
    }
    target.apart = pointer.inside ? 1 : REST.apart;
    target.turn = REST.turn + (pointer.inside ? pointer.x * 0.3 : 0);
    target.tilt = REST.tilt + (pointer.inside ? pointer.y * 0.16 : 0);
  };

  const apply = () => {
    const step = RELIEF + GAP * pose.apart;
    layers.forEach((layer, index) => {
      layer.position.z = index * step;
    });
    const depth = (layers.length - 1) * step;
    stack.position.z = -depth / 2;
    pivot.rotation.set(pose.tilt, pose.turn, 0);
    corners.forEach(([x, y], index) => {
      guidePositions.setXYZ(index * 2, x, y, THICKNESS.base);
      guidePositions.setXYZ(index * 2 + 1, x, y, depth);
    });
    guidePositions.needsUpdate = true;
    lineMaterial.opacity = Math.min(1, pose.apart * 1.4) * 0.55;
  };

  /* ------------------------------------------------------------------------- the loop */
  let frame = 0;
  let last = 0;
  let frames = 0;
  let why: FrameReason = "Intro";
  let visible = true;
  let disposed = false;

  const draw = () => {
    apply();
    renderer.render(scene, camera);
    frames += 1;
  };

  const tick = (now: number) => {
    const dt = Math.min(0.05, (now - last) / 1000);
    last = now;
    const k = 1 - Math.exp(-dt * 6.5);
    let moving = false;
    for (const key of ["apart", "tilt", "turn"] as const) {
      const distance = target[key] - pose[key];
      if (Math.abs(distance) > 0.0006) {
        pose[key] += distance * k;
        moving = true;
      } else {
        pose[key] = target[key];
      }
    }
    draw();
    onFrame({ frames, why, live: moving });
    frame = moving ? requestAnimationFrame(tick) : 0;
  };

  const request = (reason: FrameReason) => {
    if (disposed) return;
    why = reason;
    aim();
    if (reduced) {
      // No motion: the pose jumps to where it is going, and one frame shows it.
      Object.assign(pose, target);
      draw();
      onFrame({ frames, why, live: false });
      return;
    }
    if (frame !== 0 || !visible || document.hidden) return;
    last = performance.now();
    frame = requestAnimationFrame(tick);
  };

  /* ------------------------------------------------------------------------ the frame */
  const fit = () => {
    const width = stage.clientWidth;
    const height = stage.clientHeight;
    if (width === 0 || height === 0) return;
    renderer.setSize(width, height, false);
    camera.aspect = width / height;
    // Far enough that the window fits when it is pulled fully apart and turned.
    const radius = 2.16;
    const vertical = (camera.fov * Math.PI) / 360;
    const horizontal = Math.atan(Math.tan(vertical) * camera.aspect);
    camera.position.set(0, 0, radius / Math.sin(Math.min(vertical, horizontal)));
    camera.lookAt(0, 0, 0);
    camera.updateProjectionMatrix();
  };
  fit();

  const controller = new AbortController();
  const { signal } = controller;

  stage.addEventListener(
    "pointermove",
    (event) => {
      const box = stage.getBoundingClientRect();
      pointer.x = ((event.clientX - box.left) / box.width) * 2 - 1;
      pointer.y = ((event.clientY - box.top) / box.height) * 2 - 1;
      pointer.inside = true;
      request("Pointer");
    },
    { signal },
  );
  stage.addEventListener(
    "pointerleave",
    () => {
      pointer.inside = false;
      request("Pointer");
    },
    { signal },
  );
  stage.addEventListener(
    "click",
    (event) => {
      flat = !flat;
      stage.setAttribute("aria-pressed", String(flat));
      // A click that came from the keyboard has no pointer position to steer by.
      request(event.detail === 0 ? "Key" : "Press");
    },
    { signal },
  );

  const resize = new ResizeObserver(() => {
    fit();
    request("Resize");
  });
  resize.observe(stage);

  const watch = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    if (visible) request(why);
  });
  watch.observe(stage);

  const theme = new MutationObserver(() => {
    paint();
    request("Theme");
  });
  theme.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });

  // The first frame is the flat window, which is what the markup already shows. Then it opens.
  draw();
  model.dataset.ready = "";
  request("Intro");

  return () => {
    disposed = true;
    cancelAnimationFrame(frame);
    controller.abort();
    resize.disconnect();
    watch.disconnect();
    theme.disconnect();
    for (const geometry of geometries) geometry.dispose();
    guideGeometry.dispose();
    for (const tone of TONES) materials[tone].dispose();
    lineMaterial.dispose();
    renderer.dispose();
    delete model.dataset.ready;
  };
}
