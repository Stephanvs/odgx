/*
 * Code on the landing page is monochrome, like the page. Strings and numbers take the one
 * accent, and everything else is a step of gray. The two themes below say so for Shiki, and
 * home.css picks the one that matches the color mode through --shiki-light and --shiki-dark.
 */
import type { ThemeRegistration } from "shiki";

function theme(name: string, type: "light" | "dark", c: Record<"fg" | "strong" | "soft" | "faint" | "accent", string>) {
  return {
    name,
    type,
    colors: { "editor.foreground": c.fg, "editor.background": type === "dark" ? "#181818" : "#fafafa" },
    tokenColors: [
      { scope: ["comment", "punctuation.definition.comment"], settings: { foreground: c.faint } },
      {
        scope: ["keyword", "storage", "keyword.control", "keyword.operator", "storage.modifier", "storage.type"],
        settings: { foreground: c.soft },
      },
      { scope: ["punctuation", "meta.brace", "punctuation.accessor"], settings: { foreground: c.soft } },
      { scope: ["entity.name.function", "support.function", "meta.function-call entity.name.function"], settings: { foreground: c.strong } },
      { scope: ["entity.name.type", "support.type", "entity.name.namespace", "entity.name.type.module"], settings: { foreground: c.fg } },
      { scope: ["string", "punctuation.definition.string", "constant.character.escape"], settings: { foreground: c.accent } },
      { scope: ["constant.numeric", "constant.language"], settings: { foreground: c.accent } },
      { scope: ["variable", "variable.other"], settings: { foreground: c.fg } },
    ],
  } satisfies ThemeRegistration;
}

export const codeThemes = {
  light: theme("hairline-light", "light", { fg: "#262626", strong: "#000000", soft: "#6b6b6b", faint: "#8c8c8c", accent: "#c2410c" }),
  dark: theme("hairline-dark", "dark", { fg: "#d4d4d4", strong: "#ffffff", soft: "#9b9b9b", faint: "#6e6e6e", accent: "#ff6a2b" }),
};

/** A Shiki transformer that marks the given lines, counted from 1, and numbers every line. */
export function markLines(lines: number[] = []) {
  return {
    name: "hairline-mark-lines",
    line(this: { addClassToHast(node: unknown, name: string): void }, node: { properties: Record<string, unknown> }, line: number) {
      node.properties["data-line"] = line;
      if (lines.includes(line)) this.addClassToHast(node, "is-marked");
    },
  };
}
