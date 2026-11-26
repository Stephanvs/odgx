import { defineConfig } from "blume";

export default defineConfig({
  title: "odgx",
  description:
    "A GPU rendered UI framework for Odin. Write one build procedure and ship blazing fast UI.",
  logo: { image: "/logo.svg", text: "odgx" },
  // The docs live in docs/ and are served under /docs. The site root is pages/index.astro.
  content: { root: "docs" },
  basePath: "/docs",
  // The production address. The canonical links, the sitemap, and the share cards read it.
  deployment: {
    site: "https://odgx.dev",
  },
  navigation: {
    tabs: [{ label: "Docs", path: "/" }],
  },
  github: {
    owner: "Stephanvs",
    repo: "odgx",
    branch: "main",
    // The site is one project of the repository, so edit links need its folder.
    dir: "site",
  },
  theme: {
    accent: { light: "#c2410c", dark: "#ff6a2b" },
    background: { light: "#ffffff", dark: "#000000" },
    radius: "md",
    mode: "system",
    toggle: true,
    fonts: { display: "geist", body: "geist", mono: "jetbrains-mono" },
  },
  markdown: {
    code: {
      theme: { light: "github-light", dark: "github-dark" },
    },
  },
  footer: {
    copyright: `© ${new Date().getFullYear()} odgx`,
    links: [{ label: "Source", href: "https://github.com/Stephanvs/odgx" }],
  },
});
