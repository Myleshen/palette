# Tasks

Milestone 1 only: protocol, plugin host, manifest, permissions, streaming. Later
milestones are acceptance gates in
[ARCHITECTURE-PLUGINS.md](../../../ARCHITECTURE-PLUGINS.md#9-migration-plan) and
get their own change.

- [ ] 1.1 JSON-RPC 2.0 NDJSON codec in both directions: framing, ids, notifications, the error table, the 1 MiB frame cap. Unit tests for each error code and for a frame split across reads.
- [ ] 1.2 Handshake: `protocol: 1`, plugin declaration notification, host grant request, mismatch refused with `-32007` and shown as an incompatible plugin.
- [ ] 1.3 Host services for plugins: `notify`, `log`, `prompt`, `confirm`, `readClipboard`, `writeClipboard`, `openTerminal`, `theme`, `secret`; test doubles for each.
- [ ] 1.4 Permission store: manifest `permissions`, per-`(id, version)` grants, consent sheet with Allow / Allow once / Deny, denial returns `-32001` and a visible row.
- [ ] 1.5 Secrets: `secret.get`/`set`/`delete` backed by `plugins.db` (0600), per-key grants, no argv path, env only through a declared and granted mapping.
- [ ] 1.6 Manifest: parse `plugin.json` and `manifest.yaml`, apply the validation rules, reject unknown capabilities/permissions/protocol, warn on unknown keys, and surface failures as diagnostics.
- [ ] 1.7 Discovery and lifecycle under `~/.config/palette/plugins/<id>/`: lazy start, idle exit, backoff restart, `reload` on change with a 300 ms debounce, enable/disable, pin range.
- [ ] 1.8 Streaming: the provider protocol carries partial rows, the registry publishes them, and the selection stays on the same item id across updates.
- [ ] 1.9 Compatibility shim: existing `provider.toml` command providers answer through the new host; `Resources/Examples/hello` runs on both paths with identical rows.
- [ ] 1.10 `palette` executable target with `palette plugins validate [path]`; exit code and one line per diagnostic; runs without AppKit.
- [ ] 1.11 Conformance harness: the `hello` plugin plus three broken manifests (bad protocol, unknown capability, missing entry) fail with the documented codes.
- [ ] 1.12 Regression: `swift test` green at 843 tests, `make e2e` green, and a manual pass over every prefix, rail row and badge compared against the previous build.
- [ ] 1.13 Gate and reinstall for the user's manual check.
