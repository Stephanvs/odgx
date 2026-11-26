# odgx website

The landing page and the documentation of odgx. It is a [Blume](https://useblume.dev) site, which builds static HTML with Astro and Vite. Run every command below from this folder.

```sh
bun install
bun dev
bun run build
```

`bun dev` serves the site with hot reload at `http://localhost:4321`. `bun run build` writes static HTML to `dist/`, and `bun run preview` serves that folder. Blume needs Node 22.19 or later. Bun installs the packages and Node runs the build.

Two more checks are worth running before a pull request:

```sh
bunx blume validate
bunx blume doctor
```

`validate` reports broken links. `doctor` reports problems in the configuration.

## Layout

| Path | Holds |
| --- | --- |
| `blume.config.ts` | Site title, theme, fonts, navigation, and the repository the edit links point at. |
| `docs/` | The documentation, as MDX. Blume serves it under `/docs`. Each folder has a `meta.ts` that orders its pages. |
| `pages/index.astro` | The landing page. |
| `pages/_home/` | The landing page's design: its stylesheet, its script, the navigation bar, the footer, and the visual of each benefit card. |
| `pages/_shared/` | What sits under the design, and what the not found page uses too: the copy, the code samples, the icons, the captures a visitor can operate, and the motion runtime. |
| `pages/404.astro` | The not found page. |
| `public/captures/` | Frames the odgx examples drew, written by `scripts/captures.mjs`. |
| `scripts/captures.mjs` | Builds the examples, runs them hidden, and saves their frames and a frame trace. |
| `scripts/kits/kits.odin` | A small odgx program that draws one window of settings in four looks, for the styling card of the landing page. |
| `wrangler.jsonc` | Serves `dist/` from Cloudflare as static files. |

## The landing page

The copy lives in `pages/_shared/content.ts`, and nowhere else. A section's words, the FAQ, the page title, and the facts behind each claim are all there.

The code the page shows is not a copy. `pages/_shared/sample.ts` reads `../odgx/examples/hello/hello.odin` and its headless test at build time, so the page shows a program that compiles. The build fails when a procedure or a line the page points at no longer exists.

The screenshots are not mockups. `scripts/captures.mjs` builds the examples in `../odgx`, runs each one hidden with a script the host replays (`ODGX_HIDDEN`, `ODGX_SCRIPT`, `ODGX_CAPTURE`), and saves what odgx drew. The same script records a frame trace of the hello example with `ODGX_TRACE=1`, times how long each example takes to build a frame while it is being used, and measures how far the three backends' golden images are apart. The numbers on the page come from those three files: `pages/_shared/trace.json`, `pages/_shared/frames.json`, and `pages/_shared/goldens.json`. They are measurements of the machine the script ran on, and the page says so.

The styling card works the same way. `scripts/kits/kits.odin` draws the same controls in the look of four design systems, and the capture script saves one frame per look. The card shows the frame of the look a visitor picks, with the style of that look's primary button and its color constants, which the page reads from the Odin file. To add a look, add its colors under a `// Name:` comment, a `name_button` procedure, and a case in `kit_of` and `main`, then add it to `LOOKS` in `scripts/captures.mjs` and to `looks` in `pages/_shared/content.ts`.

The 3D model in the hero is the one drawing on the page that odgx did not make. It shows a window as a stack of rounded rectangles, built with three.js. `pages/_home/hero-layout.ts` lists the rectangles, `pages/_home/HeroModel.astro` draws them flat as an SVG for before the scene loads and for browsers without WebGL, and `pages/_home/hero3d.ts` builds them as slabs. The page imports `hero3d.ts` on demand, so three.js loads after the first paint. The scene renders only while its pose is changing, and the readout under it counts the frames it really drew. Its colors and the strength of its two lights are custom properties on `.model` in `pages/_home/home.css`, one set per theme.

To regenerate everything after a change to the library or the examples:

```sh
bun scripts/captures.mjs
```

Pass a name to run one set: `gallery`, `hello`, `workbench`, `graph`, `kits`, `trace`, `frames`, or `goldens`. The script needs `odin` and `ffmpeg` on the path. The pixels come from the machine it runs on, so its display scale is the scale of the captures.

### Rules the design follows

- One typeface, Geist, with JetBrains Mono for code, data, and labels. No italics.
- Font sizes are steps of Tailwind's type scale. Spacing is one of 2, 4, 8, 12, 16, 24, 32, 40, 48, 64, 80, or 96 pixels.
- Backgrounds are flat. The only gradient is on the hero heading's text.
- The copy keeps hyphens out of its sentences. Commands and code are the exception.
- Motion uses `cubic-bezier(0.22, 1, 0.36, 1)`, animates transforms and opacity, and stops under `prefers-reduced-motion`.
- A benefit card's visual loops a short story only while it is on screen.

## The documentation

The docs are for people who use odgx, not for people who work on it. Decisions and their reasons stay in `../odgx/docs/`.

- In `docs/`, write a link as if the docs were mounted at the root (`/guides/styling`). Blume adds `/docs`.
- In `pages/`, Blume does not rewrite links, so write the full path (`/docs/guides/styling`).
- Every Odin sample in the docs was type checked against the library with `odin check -vet -strict-style`. Check a sample you add or change the same way, from a scratch package under `../odgx/build/`.
- No italics. Use bold or code.

## Deploy

The site is served at `https://odgx.dev`. Cloudflare builds it from this repository: a push to `main` deploys production, and a pull request gets a preview.

`deployment.site` in `blume.config.ts` holds the production address. The canonical links, the sitemap, and the share cards read it, so change it there if the domain changes.

`wrangler.jsonc` describes the site as static assets. The Cloudflare project needs these build settings, under **Settings** > **Build** of the Worker:

| Setting | Value |
| --- | --- |
| Root directory | `site` |
| Build command | `bun run build` |
| Deploy command | `npx wrangler deploy` |
| Preview command | `npx wrangler preview` |

The build reads `../odgx/examples`, so Cloudflare must check out the whole repository and not only this folder.

Two things in this folder exist for the preview command. `wrangler` is a dev dependency, because Cloudflare runs the project's own version and previews need 4.135.0 or later. And `wrangler.jsonc` has an empty `previews` block, which `wrangler preview` asks for.

To deploy by hand, run `bun run build`, then `bunx wrangler deploy`.
