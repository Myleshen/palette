# Tasks

- [x] 1.1 Add `[linkwarden]`, `[theming] auto_wallpaper*` config parsing,
      rendering, diagnostics and default TOML with legacy `system_appearance`
      ignored and dropped.
- [x] 1.2 Add SQLite additive tables `wallpaper_rotation`, `cron_runs` and
      `cron_state` and include `cron.toml` in backup exports.
- [x] 1.3 Implement auto wallpaper planner, rotation state persistence,
      AppDelegate timer, manual/external reset, all-Spaces spreading and
      palette re-apply.
- [x] 1.4 Replace split system appearance control with single Auto/Dark/Light
      Appearance driving palette and macOS, with visible permission refusal.
- [x] 1.5 Implement cron config/validator/schedule parser, runner, scheduler,
      run store, provider, Settings pane, wake catch-up, overlap prevention,
      output capture and notifications.
- [x] 1.6 Implement Linkwarden config/client/provider family (`/lw`, `/lwc`,
      `/lwt`) with search/CRUD, encrypted token store, Settings pane and
      environment overrides; port AskKeychain onto the shared secret store.
- [x] 1.7 Implement `/ghb` GitHub branches via devx with target parsing,
      branch rows, checkout/fetch/worktree/GitHub actions and requirements.
- [x] 1.8 Extend PortProvider with full command line, executable path, preview
      text and search while preserving StaleCache and ToolLocator.
- [x] 1.9 Update README, PROVIDERS, THEMING and settings specs; validate with
      `make specs` and `Scripts/release-check.sh`.
- [x] 1.10 Run full `swift test`, `make app`, `make e2e` and layout snapshots on
      the merged tree.
