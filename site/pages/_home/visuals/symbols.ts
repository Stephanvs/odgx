/*
 * The rows of the list in the scale visual. The names, files, and kinds repeat the way the
 * symbol list of examples/workbench repeats them, so row 83 here reads as row 83 does there.
 */
export const ROWS = 100_000;

const NAMES = ["parse_file", "Graph", "layout_nodes", "Symbol_Table", "emit_edges", "walk_tree", "Repository", "load_blob"];
const FILES = ["src/parse.odin", "src/graph.odin", "src/layout.odin", "src/repo.odin"];

export interface Symbol {
  name: string;
  path: string;
  /** 0 a procedure, 1 a package level type, 2 a struct, 3 a variable. */
  kind: number;
}

export function symbol(index: number): Symbol {
  return { name: `${NAMES[index % NAMES.length]}_${index}`, path: FILES[index % FILES.length], kind: index % 4 };
}
