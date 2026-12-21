# Tasks

Task list for the v3 provider/plugin platform change: protocol and host (M1),
Bitwarden extraction (M2), third-party 1Password example (M3), capability
registry (M4), remaining built-in plugins (M5) and CLI/socket/MCP (M6). All six
milestones ship in 3.0.0; the design and migration plan remain in
[ARCHITECTURE-PLUGINS.md](../../../ARCHITECTURE-PLUGINS.md#9-migration-plan-landed-in-300).

## Milestone 1

- [x] 1.1 JSON-RPC 2.0 NDJSON codec in both directions: framing, ids, notifications, the error table, the 1 MiB frame cap. Unit tests for each error code and for a frame split across reads.
- [x] 1.2 Handshake: `protocol: 1`, plugin declaration notification, host grant request, mismatch refused with `-32007` and shown as an incompatible plugin.
- [x] 1.3 Host services for plugins: `notify`, `log`, `prompt`, `confirm`, `readClipboard`, `writeClipboard`, `openTerminal`, `theme`, `capture`, `openPath`, `revealPath`, `secret`; test doubles for each.
- [x] 1.4 Permission store: manifest `permissions`, per-`(id, version)` grants, consent sheet with Allow / Allow once / Deny, denial returns `-32001` and a visible row.
- [x] 1.5 Secrets: `secret.get`/`set`/`delete` backed by `plugins.db` (0600), per-key grants, no argv path, env only through a declared and granted mapping.
- [x] 1.6 Manifest: parse `plugin.toml` (the only manifest format), apply the validation rules, reject unknown capabilities/permissions/protocol, warn on unknown keys, and surface failures as diagnostics.
- [x] 1.7 Discovery and lifecycle under `~/.config/palette/plugins/<id>/`: lazy start, idle exit, backoff restart, `reload` on change with a 300 ms debounce, enable/disable, pin range.
- [x] 1.8 Streaming: the provider protocol carries partial rows, the registry publishes them, and the selection stays on the same item id across updates.
- [x] 1.9 Compatibility shim: existing `provider.toml` command providers answer through the new host; `Resources/Examples/hello` runs on both paths with identical rows.
- [x] 1.10 Headless `PaletteCLI` target (packaged as `Palette.app/Contents/Helpers/palette`) with `palette plugins validate [path]`; exit code and one line per diagnostic; runs without AppKit.
- [x] 1.11 Conformance harness: the `hello` plugin plus three broken manifests (bad protocol, unknown capability, missing entry) fail with the documented codes.
- [x] 1.12 Regression: `swift test` green, `make e2e` green, and a manual pass over every prefix, rail row and badge compared against the previous build.
- [x] 1.13 Gate and reinstall for the user's manual check.

## Milestone 2

- [x] 2.1 `PalettePluginSDK`: stdio NDJSON framing, handshake, correlated host requests, concurrent request dispatch, streaming search notifications, structured row/action types; unit tests.
- [x] 2.2 Bundled `bitwarden` plugin under `Resources/Plugins/bitwarden/` implementing `passwords`, with `bw`/`bwu`/`bwt`/`bwn`/`bwo` triggers and full 2.24.1 row/action/cache parity; `BitwardenPluginCore` + `BitwardenPlugin` executable.
- [x] 2.3 Multi-trigger rail metadata (`short_name`, `icon`, `group_order`) and generic `ProviderRail` children for multi-trigger plugins; Bitwarden group matches 2.24.1.
- [x] 2.4 App bundle copies `Resources/Plugins` and the `bitwarden-plugin` executable; no Bitwarden code remains in `Sources/PaletteProviders`.
- [x] 2.5 Tests: SDK, core parity, plugin-host integration, capability ops over the wire, scale, app-bundle smoke and e2e green (only the known baseline timing flake was observed in the full run and passed alone).

## Milestone 4

- [x] 4.1 `[capabilities]` config table (`capabilitySelection`), parsed and rendered only when non-empty, validated and round-tripped; `CapabilityTriggers` defines the eight kernel generic triggers.
- [x] 4.2 `ProviderRegistry` resolves generic triggers to the selected/effective implementation, accepts generic triggers with no plugin, keeps kernel providers for `clipboard`/`appindex`, and returns a placeholder row plus diagnostic when nothing implements the capability.
- [x] 4.3 `CapabilitySelector` precedence is explicit `[capabilities]` selection, then `[plugins] prefer` (trigger or capability key, case-insensitive), then `priority` desc, then id asc; loser stays installed and a diagnostic names both. Generic requests carry `capability`, `trigger`, `prefix` and `bound` hints to plugins; `/pw` on Bitwarden returns the Passwords view.
- [x] 4.4 Explicit selection that is disabled, missing, invalid/pinned or lacks the capability falls back to the next eligible implementation (or kernel provider) and shows a visible row naming the choice and reason plus a diagnostic.
- [x] 4.5 Settings → Plugins shows each capability's effective implementation, an implementation picker writing `[capabilities]`, plugin enable/disable toggles writing `[plugins] disabled`, Allow/Reset permission actions backed by `PluginStore.clearDecisions`, an Open plugins folder button, and lifecycle diagnostics; changes persist and reload the registry without restarting the app.
- [x] 4.6 Tests: `CapabilityRegistryTests` covers config round-trip, generic trigger map, selection switching, fallback reasons, placeholder rows, precedence, longest trigger, absolute paths, native fallback, plugin hints, permission reset and the bundled Bitwarden plugin; `make specs`, `make app` and `make e2e` green.

## Milestone 3

- [x] 3.1 Third-party example plugin under `Resources/Examples/plugins/sh.1password/` (`plugin.toml`, executable Python 3 entry, README) implementing `passwords` on the public protocol with the `pw` trigger and `clipboard`, `notify`, `secret.api_token` permissions.
- [x] 3.2 Copying the directory into a clean user plugins directory works with no repo change: `/pw` lists rows, `copy-password`/`copy-username` copy via host `writeClipboard` (password concealed with a 30 s clear), and the token is read via host `secret` and passed to `op` through the environment only, never argv.
- [x] 3.3 Denied consent surfaces a visible permission row; missing secret shows a setup row; missing `op` shows an install row; capability ops `passwords.status`/`unlock`/`list`/`get`/`totp`/`open` are implemented.
- [x] 3.4 `OnePasswordExamplePluginTests` cover manifest validation, clean-directory copy, `/pw` search, copy actions, consent denial, missing secret/`op`, and capability ops over the wire with a fake `op`; `PaletteCLI plugins validate` passes.

## Milestone 6

- [x] 6.1 Unix socket protocol/backend/server/client in `PaletteCore`: NDJSON JSON-RPC 2.0, `initialize` handshake (protocol 1), `search`, streaming `watch`/`cancel`, `action`, `plugins.*`, `clipboard.*`, `theme.*`, 0600 socket/0700 dir, stale-socket cleanup and second-instance refusal; `PaletteSocketTests`.
- [x] 6.2 Headless `PaletteCLI` on Core with testable parser/dispatch: `search`, `action`, `watch`, `plugins list|validate|enable|disable`, `mcp`, help, usage and not-running exit codes; `PaletteCLITests`.
- [x] 6.3 `palette plugins install git+<url> [--ref <branch|tag>] [--force]`: temp shallow clone, manifest/entry validation, atomic install under `$XDG_CONFIG_HOME/palette/plugins/<id>`, overwrite refusal/`--force`, executable bits preserved, cleanup on failure; hermetic git tests.
- [x] 6.4 MCP stdio server (`palette mcp`): `initialize` version negotiation, `ping`, `tools/list`, `tools/call` for `palette_search`, `palette_action`, `palette_clipboard`, `palette_theme`; protocol-only stdout; `PaletteMCPTests`.
- [x] 6.5 AppDelegate wiring: start/stop `PaletteSocketServer`, implement `PaletteSocketBackend` over the shared search/action pipeline and `PluginHost` list/enable/disable/validate, `HostBridge` clipboard and theme engine; plugin enable/disable writes config; E2E checks.
- [x] 6.6 Packaging/docs gate: ship the `palette` helper at `Palette.app/Contents/Helpers/palette`, verify `palette search` matches panel order, real copy/open actions from CLI, and MCP client calls against the live app; document README/PROVIDERS/ARCHITECTURE-PLUGINS/TESTING/CHANGELOG and the 1Password example.

## Milestone 5 — GitHub family (codehost)

- [x] 5.1 Bundled `github` plugin under `Resources/Plugins/github/plugin.toml` implementing `codehost` with `gh`, `ghp`, `ghi`, `gha`, `ghn`, `ghr`, `ghb` triggers, rail group order 10 and 2.24.1 trigger labels/icons/order; `GitHubPluginCore` + `GitHubPlugin` executable own the ported `gh`/`devx branches` logic.
- [x] 5.2 Row/action/cache parity: 20 s / 40-entry stale cache with coalescing and invalidation, parallel PR/issue queries, context-aware `/gh`, setup/scope/error rows and `cmd-run-panel` host actions; URLs open declaratively and slugs copy declaratively; auth/clone/checkout use host `openTerminal`, rerun/cancel use host `confirm`, mark-done uses host notify.
- [x] 5.3 Codehost contract ops over JSON-RPC: `codehost.pullRequests`, `codehost.issues`, `codehost.repositories`, `codehost.notifications`, `codehost.open`; plugin rows carry `repo`/`ref`/`state` extras through `PluginRow`, `PluginRowCodec` and `PaletteItem`.
- [x] 5.4 Kernel cleanup and host settings: removed native GitHub provider loop and `Sources/PaletteProviders/GitHubProvider.swift`; added `github` to `ProviderRequirements`; AppDelegate passes `cwd`, `devx_config` and `tools_path` plugin settings; `PluginRuntime`/`PluginHost`/`PluginProvider` expose capability op requests; Makefile bundles `github-plugin`.
- [x] 5.5 Tests: `GitHubTests` ported to `GitHubPluginCore` with fake `gh` runner/cache/actions/codehost ops, `GitHubPluginIntegrationTests` through `PluginHost` with fake `gh` on PATH and consent allow (handshake, seven triggers, rail metadata, missing gh, scope/error rows, host services, capability ops), `GitHubBranchesTests` covers `/ghb` branches/checkout/fetch/worktree, `ActionRoutingTests` scans plugin core sources; `ProviderScaleTests` uses the core adapter.

## Milestone 5 — Files (paths engine)

- [x] 5.6 Shared `PalettePathEngine` target: moved the fd/fzf enumeration, ranking and disk snapshot cache out of `PalettePlatform`/`PaletteProviders`; moved `EditorLaunch` to `PaletteCore` and `displayPath` to `PathExpansion.displayPath`; deleted `Sources/PaletteProviders/PathsProvider.swift`, the old bundled `Resources/Providers/neo/provider.toml` and the seeded `providers/neof` wiring with a one-time migration cleanup.
- [x] 5.7 Bundled `neo` (`/edit`) and `neof` (`/editf`) files plugins under `Resources/Plugins/` sharing one `FilesPlugin` executable and `FilesPluginCore` (disk cache, background refresh, directory browse, freeform, missing-`fd` install row, home-indexing consent row, declarative open/reveal/copy actions, host-glued `term-here`, persisted settings defaults).
- [x] 5.8 Files capability ops over JSON-RPC: `files.search`, `files.open`, `files.reveal`, `files.roots`; SDK/row extras `path`, `isDirectory`, `size`, `modified`; host `openPath`/`revealPath` services; background refresh sends `changed` so the panel re-runs the bound query.
- [x] 5.9 Generic per-plugin settings delivery and reload: `initialize` sends manifest defaults plus configured values; `reload` carries updated settings and the SDK `onSettings` hook applies them without restarting the process; AppDelegate passes scopes, editor, terminal, home consent, cache/config dirs and home; per-plugin overrides supported; files plugins stay lazy (no launch-time spawn or startup consent prompt).
- [x] 5.10 Kernel cleanup: removed native paths construction/prewarm/consent observer/manifest engine from AppDelegate, SearchController, ProviderFactory and Manifest; legacy `provider.toml` command shim stays; old `engine = "paths"` manifests are rejected with a migration diagnostic; capability/preview/rows/aliases/rail parity for `/edit`, `/editf`, `/neo`, `/neof`, `/files`.
- [x] 5.11 Tests and packaging: `PathsEngineTests` and `ProviderScaleTests` ported to `FilesPluginCore`/`PalettePathEngine`; `FilesPluginIntegrationTests` covers manifest validation, rail/triggers/generic selection, rows/actions/browse/freeform, missing tools/install, home consent, permission allow/deny, disk cache warm/refresh + 1000-entry budget, settings reload/overrides and capability ops through `PluginHost`; Makefile bundles `files-plugin` into both plugin directories; `make specs` green.

## Milestone 5 — Snippets, Theme, Capture

- [x] 5.12 Bundled `snip` (`snippets`), `theme` (`theme`), `shot` and `rec` (`capture`) plugins under `Resources/Plugins/` with `SnippetsPluginCore`/`SnippetsPlugin`, `ThemePluginCore`/`ThemePlugin`, `CapturePluginCore`/`CapturePlugin`; providers removed from `Sources/PaletteProviders`; capability ops `snippets.list`/`expand`/`save`, `theme.current`/`list` and `capture.begin`/`stop`/`list`/`open`; capture UI, TCC, display choice, annotator, recording controls/boundary and OCR stay in the kernel and `/shots`/`/ocr` remain kernel providers; `clipboard` and `appindex` stay kernel providers.
- [x] 5.13 Capture plugin routing and tests: `shot`/`rec` share priority 47 so `/cap` selects `rec` by id unless selected/preferred; `SnippetsPluginTests`, `ThemePluginTests` and `CapturePluginTests` cover rows, actions, capability ops, permissions and the capture host boundary; Makefile bundles the executables for `snip`, `theme`, `shot` and `rec`.
