# Tasks

- [x] 1.1 Replace the single transparency bool with a structured per-host profile
      (kitty, Ghostty, Neovide window, Neovide normal opacity) and explicit
      forced transparency.
- [x] 1.2 Render runtime host selection (`vim.g.neovide`) in nvim.lua when the
      two host modes differ; keep opaque/transparent single-table output
      byte-identical.
- [x] 1.3 Add effective-background and contrast-floor helpers; thread backdrop
      opacity/average through wallpaper extraction and previews into the engine.
- [x] 1.4 Enforce floors against both opaque and blended backgrounds for roles,
      ANSI 1–14 and selection; gate Faithful adjustment on transparency active.
- [x] 1.5 Make auto appearance compare dark/light worst-case blended contrast;
      explicit appearance stays explicit.
- [x] 1.6 Fix Vivid greyscale hue derivation and deterministic cool monochrome
      ramp; keep Faithful unchanged.
- [x] 1.7 Add state-consistency regression test; update TransparencyTests,
      contrast, monochrome and auto-appearance tests.
- [x] 1.8 Update THEMING.md and validate openspec.
- [x] 1.9 Run swift build/tests; commit locally.
- [x] 2.1 Per-host transparency + blended-backdrop contrast tests and the live
      harness (`make e2e-live`, 338 passed / 0 failed) pass on the merged tree;
      a real Neovide normal-opacity spot-check happens after installing 2.24.0.
- [x] 2.2 Included in the single 2.24.0 release PR; tag and Homebrew bump follow CI.
