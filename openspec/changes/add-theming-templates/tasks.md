# Tasks

- [x] 1.1 Add `templatesDir` to `PalettePaths` and seed ten built-in templates without overwriting.
- [x] 1.2 Express every renderer as a placeholder template; keep the built-in output byte-identical.
- [x] 1.3 Render from the user copy or built-in, substitute, prepend the header, validate and write atomically.
- [x] 1.4 Reject unknown tokens and invalid output with a diagnostic naming the file; keep the previous file and snapshot.
- [x] 1.5 Add the Settings → Theming → Templates card, reset confirmation and search keywords.
- [x] 1.6 Pin golden output and add tests for tokens, edits, deletion fallback, reset and invalid KDL.
- [x] 1.7 Document templates, placeholders and reset in `THEMING.md`.
- [x] 1.8 Run `swift build` (0 warnings), `swift test` and `openspec validate --all --strict`.
