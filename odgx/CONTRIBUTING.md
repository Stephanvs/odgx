# Working on Trellis

These rules apply to every change in this folder, whether a person or an agent makes it. [docs/plan.md](docs/plan.md) holds the design decisions and the milestones.

## Read the contract first

- Every package starts with a header comment that says what the package owns. Read it before you edit the package.
- A stub's signature and its doc comment are the contract. Keep both unless you can say why a change is needed, and keep every example compiling.
- The comments inside a stub body are a sketch. Follow the sketch or depart from it. Delete those comments once the body exists.

## Keep the package fences

Arrows point at what a package imports.

```
host ──► platform ──► ui ──► text ──► draw
  │          └──► gpu ──────────────────┘
  └──► gpu, ui, text, draw              uitest ──► ui, text, draw
```

- `ui` imports neither `platform` nor `gpu`, and it never calls an OS or a GPU API.
- OS types stay inside `platform`. GPU API types stay inside `gpu`.
- Use only Odin's `base:` and `core:` packages and the `vendor:` packages that the plan names. Add no other dependency.
- Put OS-specific code in a file named `*_windows.odin`, `*_darwin.odin`, or `*_linux.odin`. Odin compiles such a file only for that OS.

## Write code this way

- Name the data shape before you write logic. Prefer a table, an enum, or a tagged union to conditionals spread over several procedures.
- Pass `cx: ^ui.Context` explicitly. Keep no global or thread-local UI state.
- Return errors as values. Use `assert` and `ensure` for programmer errors only, never for a condition that can happen at run time.
- Allocate nothing during a frame except from the frame arena or a fixed pool. A procedure that allocates takes an allocator parameter.
- Give every loop and every buffer a limit. At a limit, follow the policy written on `ui.Limits`.
- Write full words in names. Never name a struct field after an imported package, because that field hides the package from the fields declared after it.
- Write a doc comment on each public declaration that states its contract. Inside a body, comment only a reason that the code cannot show.
- Do not use the long dash character in comments or in docs.

## Run the checks

Run every command from this folder. Each task prints one line per item and writes the full output to a file under `build/`. Search that file instead of printing it.

```
odin run tools/task -collection:trellis=. -- check
odin run tools/task -collection:trellis=. -- test draw
```

- `check` type-checks every package directory for Windows, macOS, and Linux. Run it before every commit.
- `test` runs the test packages you name, or all of them when you name none. A test package is a directory under `tests/` or an `examples/*_test` directory.
- `odin run` and `odin test` write their executable to the current directory. When you call them yourself, pass `-out:` with a path under `build/`.

## Test behavior

- Put the tests of a package in `tests/<package>/`. A test calls the package the way an application does and compares the result with a literal expected value.
- Add no procedure to a package only so that a test can call it.
- A change to rendering needs a picture as evidence: a golden PNG under `tests/gpu/golden/<backend>/`, or a capture under `build/captures/`.
- A build that compiles proves nothing about behavior. Run the program or the test, and report what it printed or drew.

## Commit

- Make small commits. Write the message as `type(scope): summary`, for example `feat(trellis/draw): pack an instance into 64 bytes`.
- Do not push, rebase, or amend a commit that someone else made.
