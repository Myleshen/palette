# Add a local live e2e verification harness

## Why

Scripted and unit tests prove Palette writes the right config files, but they do
not prove a running kitty, Neovim/Neovide, fish, Starship and zellij session
actually show the applied palette, react to a second apply without restarting,
or keep Visual selection visible against the pane background. Recent selection
and wallpaper-palette regressions reached users because nothing exercised the
real windows or sampled their pixels.

## What changes

- Add `make e2e-live` / `Scripts/e2e-live.sh`: an opt-in, local-only harness
  that runs one scripted Palette launch against a persistent dedicated zellij
  session `palette-testing-local` and sandbox configs, then verifies generated
  files, contrast contracts, live app state and real window captures.
- Add test-only script hooks for synchronized phases (`wait_file`), wallpaper
  variant applies (`theming_wallpaper`), and window/screen captures via
  Palette's own `screencapture` child (`live_capture_screen`,
  `live_capture_window`).
- Restrict zellij runtime theme switching to an allowlist when
  `PALETTE_ZELLIJ_SESSIONS` is set, so the harness can never touch the user's
  own sessions; keep the default behaviour unchanged.
- Verify live Neovim highlights through a `--listen` socket, kitty through its
  remote control, fish/Starship through sourced variables and Starship's own
  module renderer, and zellij through its session and theme config.
- Verify Vivid against the palette contract (contrast, saturation, distinct
  slots, no pastel washout) rather than one exact hex set.
- Add a provider smoke matrix in `Scripts/e2e-live/providers.sh` covering apps,
  files/edit, clip route, emoji, calc, atlas, theme, bookmarks, cheatsheets,
  web, port and zj, with credential/network providers skipped visibly.
- Document the harness, prerequisites, permissions, session reset and new
  script vocabulary in `TESTING.md`.

## Out of scope

- Fixing palette or theme-generation defects the harness may find; the harness
  reports them with a non-zero exit and per-check PASS/FAIL lines.
- Running on CI, running against the user's real configs/sessions, or adding
  new palette settings.
- Version bump, CHANGELOG entry, PR, tag or release work.
