# Add Linkwarden, scheduled scripts, GitHub branches, auto wallpaper and port preview

## Why

Palette already has the theming, settings and provider foundations from 2.21–2.24.
This batch adds the remaining user-facing workflows requested for 2.25.0:

- Auto wallpaper needs to rotate the wallpaper folder on a timer, set each
  picture on every display/Space and apply its palette, with state that survives
  restarts.
- Appearance is split across `dark_mode` and legacy `system_appearance`; one
  Auto/Dark/Light picker should drive both the palette variant and macOS.
- Scheduled scripts need a `cron.toml` scheduler, `/cron` provider, SQLite run
  history and Settings editing with launch/sleep catch-up.
- Self-hosted Linkwarden needs `/lw`, `/lwc` and `/lwt` bookmarks, collections
  and tags with CRUD, a Settings server/token pane and encrypted token storage.
- Devx projects need `/ghb` branch listing, checkout/fetch/worktree actions and
  GitHub links without going through `gh`.
- `/port` should show the full command line and executable path in its preview
  and match them during filtering.

## What changes

- Add `[theming] auto_wallpaper`, `auto_wallpaper_interval`,
  `auto_wallpaper_order`, persisted rotation state in SQLite, timer scheduling,
  manual/external reset and all-Spaces spreading.
- Make `dark_mode` the single Appearance setting for palette and macOS; ignore
  and drop legacy `system_appearance`.
- Add `cron.toml` config/validation, provider, scheduler, run store, Settings
  pane, wake catch-up, overlap prevention, output capture and notifications.
- Add Linkwarden config (`[linkwarden] base_url`), provider family with full
  CRUD/search, Settings pane, `LINKWARDEN_TOKEN`/`LINKWARDEN_URL` overrides and
  `EncryptedSecretStore` token storage; generalize `AskKeychain` onto it.
- Add GitHub branches (`ghb`) kind/target parsing, branch provider actions and
  devx requirement entries.
- Extend PortProvider parsing with `ps` command/executable details, preview
  text and matching while keeping the shared stale cache.
- Preserve main's 2.21–2.24 theming templates, zsh target, transparency,
  capture/recording, stale caches and provider filter behaviour.

## Out of scope

- The provider-plugin API / 3.0 RFC work (`provider-plugin-api`) and plugin
  manifest changes.
- Changing existing capture, recording, display chooser or theme catalogue
  behaviour beyond keeping them working in the merged Settings and providers.
- Homebrew tap changes outside the release workflow.

## Capabilities

- `theming`: auto wallpaper rotation and single Appearance semantics.
- `settings`: Linkwarden and Scheduled scripts panes, auto wallpaper controls.
- `providers`: Linkwarden, cron, GitHub branches and port preview providers.
- `launcher`: preview/action routing for the new provider rows.
- `security`: encrypted Linkwarden token storage.
