# Provider and plugin platform

## Why

Providers are already an extension point, but the extension point is a private
one: the wire format is Palette's own `type` protocol, the manifest is TOML that
only this repo's parser understands, there is no permission model, and there is
no way for another program to ask Palette anything. Every new integration needs
a PR here, and every integration reimplements passwords, code hosting or
snippets instead of filling a role the launcher already understands.

The design is in [ARCHITECTURE-PLUGINS.md](../../../ARCHITECTURE-PLUGINS.md),
with [ADR 0011](../../decisions/0011-plugin-transport-jsonrpc.md) for the
transport and [ADR 0012](../../decisions/0012-capabilities-over-tools.md) for
capabilities over per-tool prefixes. This change tracks the whole v3 provider
platform: protocol and host (milestone 1), Bitwarden extraction (milestone 2),
the third-party 1Password example (milestone 3), the capability registry
(milestone 4), the remaining built-in plugins (milestone 5) and the CLI, socket
and MCP clients (milestone 6). All six milestones ship together in 3.0.0.

## What changes

- Plugins speak newline-delimited JSON-RPC 2.0 over stdio with an integer
  protocol version and a two-step handshake; the older `type`-keyed protocol
  stays as a translation shim for existing `provider.toml` command providers.
  Old `engine = "paths"` manifests are rejected with a migration diagnostic.
- A plugin manifest (`plugin.toml`, the only manifest format) declares
  identity, protocol, entry argv, capabilities, one or more triggers per
  capability, permissions, requirements, env mappings and settings, and is
  validated before anything runs.
- Capabilities become first-class: `passwords`, `codehost`, `clipboard`,
  `appindex`, `files`, `snippets`, `capture`, `theme`. A capability has one
  selected implementation (`[capabilities]` in config, `[plugins] prefer`, or
  the Settings → Plugins picker) and a kernel-owned generic trigger (`/pw`,
  `/code`, `/clip`, `/apps`, `/files`, `/snip`, `/cap`, `/theme`); a disabled
  or missing selection falls back with a visible reason, and no implementation
  answers its trigger with a placeholder row. `clipboard` and `appindex` remain
  kernel providers.
- Bundled first-party JSON-RPC plugins ship under `Resources/Plugins/`:
  `bitwarden` (`passwords`; `bw`, `bwu`, `bwt`, `bwn`, `bwo`), `github`
  (`codehost`; `gh`, `ghp`, `ghi`, `gha`, `ghn`, `ghr`, `ghb`), `neo`/`neof`
  (`files`; `edit`, `editf`), `snip` (`snippets`), `theme` (`theme`) and
  `shot`/`rec` (`capture`). Capture UI, TCC, display choice, annotator,
  recording bars/boundary and OCR stay in the kernel; `/shots` and `/ocr` stay
  kernel providers.
- `Resources/Examples/plugins/sh.1password/` is a third-party-style `passwords`
  plugin installed by copying its directory; `Resources/Examples/hello/`
  exercises the legacy shim.
- Plugins gain host services: clipboard read/write, terminal, prompt, confirm,
  theme read, capture, open/reveal path, notify, log, and keyed secrets behind
  declared permissions and consent recorded per plugin version (`plugins.db`,
  0600).
- Results stream: partial rows reach the list without waiting for `done`.
- A headless `palette` helper (`PaletteCLI`, packaged at
  `Palette.app/Contents/Helpers/palette`) provides `search`, `action`, `watch`,
  `plugins list|validate|enable|disable|install git+<url>` and `mcp`;
  `plugins validate` and `plugins install` run locally without the app.
- The app listens on `$XDG_STATE_HOME/palette/palette.sock` (0600 in a 0700
  directory) while running, exposing the same NDJSON JSON-RPC 2.0 protocol to
  the CLI and MCP stdio server. Socket commands exit 2 with
  `Palette is not running` and never launch the GUI.
- Plugins are discovered under `~/.config/palette/plugins/<id>/`; a user plugin
  with a bundled id overrides it.

## Out of scope

- WASM isolation, remote plugins, a marketplace UI, plugin signing/content
  hashes and a Settings secret editor
  ([non-goals](../../../ARCHITECTURE-PLUGINS.md#10-non-goals-for-v1)).

## Capabilities

### New Capabilities

- `capabilities`: the plugin wire contract, capability declarations, manifest
  validation, generic triggers and selection/fallback, permission consent,
  keyed secrets, plugin lifecycle, bundled plugin coverage, capture boundary,
  CLI validation/install and socket/MCP clients.

### Modified Capabilities

- `launcher`: prefix routing also resolves a generic capability trigger to the
  selected implementation, and a capability with no usable implementation
  answers with a row that says why.

## Impact

- `Sources/PaletteRuntime` (plugin host, runtime, store, legacy shim),
  `Sources/PalettePluginSDK`, bundled plugin core/executable targets
  (`BitwardenPlugin`, `GitHubPlugin`, `FilesPlugin`, `SnippetsPlugin`,
  `ThemePlugin`, `CapturePlugin`) and `PaletteCLI`/`PaletteCore` clients
  (socket, CLI, MCP).
- `Sources/PaletteCore`: provider protocol gains partial results; the host
  bridge gains clipboard, terminal, prompt, confirm, theme, capture, open/reveal
  and secret services; plugin manifest validation, config and paths.
- Config: `[plugins]` (disabled, prefer, pin), `[capabilities]` (capability →
  selected plugin id) and a `plugins/` directory created on launch;
  `providers/` command providers keep working through the shim.
- Settings has 23 panes, including Plugins (capability pickers, enable/disable,
  Allow/Reset permissions, diagnostics), Linkwarden and Scheduled scripts.
- `Resources/Plugins/` ships bundled manifests and executables;
  `Resources/Examples/plugins/sh.1password/` ships the third-party example.
- No user-visible regression to existing triggers, rail rows or ranking; the
  full suite, app build and e2e gates cover the migration.
