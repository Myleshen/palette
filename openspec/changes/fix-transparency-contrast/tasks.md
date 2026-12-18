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
- [ ] 2.1 Manual: rebuild app, apply wallpaper with kitty 0.6 / Neovide
      normal opacity 0.6, verify Neovide keeps blended Normal bg and contrast.
- [ ] 2.2 Release steps (PR, CI, tag, Homebrew bump) — not part of this change.
