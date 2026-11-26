/*
 * The code the landing page shows. It is read from the real examples in ../odgx at build
 * time, so the page cannot drift from a program that compiles. A build fails when a
 * procedure the page shows no longer exists.
 */
import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";

/** Blume runs Astro from a generated folder, so the library is found by walking up. */
function findLibrary(): string {
  let dir = process.cwd();
  for (let depth = 0; depth < 6; depth += 1) {
    if (existsSync(join(dir, "odgx", "examples", "hello", "hello.odin"))) return join(dir, "odgx");
    dir = dirname(dir);
  }
  throw new Error("The landing page reads odgx/examples/hello/hello.odin, and no folder above the site holds it.");
}

const library = findLibrary();

function read(path: string): string {
  return readFileSync(join(library, path), "utf8").replaceAll("\r\n", "\n");
}

/** Drops whole line comments. The examples explain themselves at length, and the page has its own copy. */
function withoutComments(code: string): string {
  return code
    .split("\n")
    .filter((line) => !line.trimStart().startsWith("//"))
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

/** A top level declaration, from the line that names it to its closing brace. */
function declaration(source: string, name: string, path: string): string {
  const lines = source.split("\n");
  const start = lines.findIndex((line) => line.startsWith(`${name} ::`));
  if (start === -1) throw new Error(`${path} no longer declares ${name}, which the landing page shows.`);
  const end = lines.findIndex((line, index) => index > start && line === "}");
  if (end === -1) throw new Error(`${path}: the declaration of ${name} has no closing brace on its own line.`);
  // An attribute such as @(test) belongs to the declaration below it.
  const from = start > 0 && lines[start - 1].startsWith("@(") ? start - 1 : start;
  return withoutComments(lines.slice(from, end + 1).join("\n"));
}

const HELLO = "examples/hello/hello.odin";
const HELLO_TEST = "examples/hello_test/headless_test.odin";

const helloSource = read(HELLO);
const helloTestSource = read(HELLO_TEST);

export const hello = {
  path: `odgx/${HELLO}`,
  state: declaration(helloSource, "Hello", HELLO),
  main: declaration(helloSource, "main", HELLO),
  build: declaration(helloSource, "build", HELLO),
  /** The lines of the whole program that are code: no comments, no blank lines. */
  lines: withoutComments(helloSource)
    .split("\n")
    .filter((line) => line.trim() !== "").length,
};

export const helloTest = {
  path: `odgx/${HELLO_TEST}`,
  click: declaration(helloTestSource, "a_click_on_the_button_counts_it_and_the_same_frame_shows_the_count", HELLO_TEST),
};

/*
 * The kits program belongs to the site: it draws one window in the look of several design
 * systems. Each look styles its primary button in a procedure named `<look>_button`.
 */
const KITS = "scripts/kits/kits.odin";
const kitsSource = readFileSync(join(library, "..", "site", KITS), "utf8").replaceAll("\r\n", "\n");

/** The colors a look declares: the constants under its comment, up to the first line that is not one. */
function palette(look: string): { name: string; rgb: [number, number, number] }[] {
  const lines = kitsSource.split("\n");
  const title = look[0].toUpperCase() + look.slice(1);
  const start = lines.findIndex((line) => line.startsWith(`// ${title}:`));
  if (start === -1) throw new Error(`${KITS} no longer has a "// ${title}:" comment above the colors of that look.`);
  const colors: { name: string; rgb: [number, number, number] }[] = [];
  for (const line of lines.slice(start + 1)) {
    const match = line.match(/^(\w+)\s*::\s*ui\.Color\{(\d+), (\d+), (\d+), \d+\}/);
    if (!match) break;
    colors.push({ name: match[1], rgb: [Number(match[2]), Number(match[3]), Number(match[4])] });
  }
  if (colors.length === 0) throw new Error(`${KITS} declares no colors under "// ${title}:".`);
  return colors;
}

export const kits = {
  path: `site/${KITS}`,
  /** The procedure that styles the primary button of a look, as the program has it. */
  button: (look: string) => ({ name: `${look}_button`, code: declaration(kitsSource, `${look}_button`, KITS) }),
  /** The color constants of a look, by name, as the program declares them. */
  palette,
};

/** The line of `code` that contains `needle`, counted from 1. The build fails when it is gone. */
export function lineOf(code: string, needle: string): number {
  const index = code.split("\n").findIndex((line) => line.includes(needle));
  if (index === -1) throw new Error(`The landing page highlights a line containing "${needle}", and the example no longer has one.`);
  return index + 1;
}
