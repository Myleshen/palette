# Tasks

- [x] 1.1 Add the dedicated `palette-testing-local` zellij session bootstrap/reuse with prompt + Neovim panes, sandbox home/XDG dirs and a zellij wrapper so the user's sessions stay isolated.
- [x] 1.2 Add minimal test-only script hooks: `wait_file=`, `theming_wallpaper=<variant>[@path]`, `live_capture_screen=`, `live_capture_window=` (owner/pid/pidfile + `-l` with `-R` fallback), and flush the log before script exit.
- [x] 1.3 Add `PALETTE_ZELLIJ_SESSIONS` allowlist to zellij theme reload and a unit test pinning default and filtered behaviour.
- [x] 1.4 Add the Swift checker for generated palette files, contrast/distinctness/Vivid contracts, live Neovim/kitty/fish/Starship state, captured window pixels and provider dumps.
- [x] 1.5 Add `Scripts/e2e-live.sh`: one Palette launch with A/B live reload, Faithful/Vivid applies, window captures, provider matrix, isolation checks and per-check PASS/FAIL summary.
- [x] 1.6 Add fixtures (syntax/selection/diagnostic buffer, muted wallpaper PNG) and `Scripts/e2e-live/providers.sh`.
- [x] 1.7 Add `make e2e-live`, document the harness, prerequisites, TCC fallback, reset and script vocabulary in `TESTING.md`.
- [x] 1.8 Add the OpenSpec `e2e-testing` capability delta and validate with `openspec validate --all --strict`.
- [x] 1.9 Run `swift build` (0 warnings), `swift test`, and the live harness; report the actual PASS/FAIL output.
