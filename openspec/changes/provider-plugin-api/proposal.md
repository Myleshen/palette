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
capabilities over per-tool prefixes. This change is milestone 1 of that plan:
the platform, not the extraction.

## What changes

- Plugins speak newline-delimited JSON-RPC 2.0 over stdio with an integer
  protocol version and a two-step handshake; the current `type`-keyed protocol
  stays as a translation shim for existing `provider.toml` command providers.
- A plugin manifest (`plugin.json`, `manifest.yaml`) declares identity, protocol,
  entry argv, capabilities, triggers, permissions, requirements and settings,
  and is validated before anything runs.
- Capabilities become first-class: `passwords`, `codehost`, `clipboard`,
  `appindex`, `files`, `snippets`, `capture`, `theme`. A capability has one
  selected implementation and a generic trigger.
- Plugins gain host services: clipboard read/write, terminal, prompt, confirm,
  theme read, notify, log, and keyed secrets behind declared permissions.
- Results stream: partial rows reach the list without waiting for `done`.
- `palette plugins validate` validates a manifest from the CLI.
- Plugins are discovered under `~/.config/palette/plugins/<id>/`.

## Out of scope

- Extracting Bitwarden, GitHub or the paths engine (milestones 2 and 5).
- The capability picker and `[capabilities]` selection (milestone 4).
- The Unix socket, `palette search`/`action`/`watch` and the MCP server
  (milestone 6).
- WASM isolation, remote plugins, a marketplace UI and plugin signing
  ([non-goals](../../../ARCHITECTURE-PLUGINS.md#10-non-goals-for-v1)).

## Capabilities

### New Capabilities

- `capabilities`: the plugin wire contract, capability declarations, manifest
  validation, permission consent, keyed secrets and plugin lifecycle.

### Modified Capabilities

- `launcher`: prefix routing also resolves a generic capability trigger to the
  selected implementation, and a capability with no usable implementation
  answers with a row that says why.

## Impact

- `Sources/PaletteRuntime` (codec, supervision, manifest), a new plugin host,
  and a `palette` client target for `plugins validate`.
- `Sources/PaletteCore`: provider protocol gains a partial-results channel; the
  host bridge gains clipboard, terminal, prompt, confirm, theme and secret.
- Config: `[plugins]` (disabled, prefer, pin, permissions) and a `plugins/`
  directory created on launch; `providers/` command providers keep working.
- No user-visible change to existing triggers, rail rows or ranking in this
  milestone; the acceptance gate is the unchanged app plus the existing 843
  tests.
