# Design

## Context

This change lands the v3 provider/plugin platform in 3.0.0: milestones 1–6 of
the design — protocol and host, Bitwarden extraction, third-party 1Password
example, capability registry, remaining built-in plugins, and CLI/socket/MCP.
The full design — layers, wire protocol, capability contracts, manifest,
lifecycle, permissions, clients, migration plan, non-goals — is
[ARCHITECTURE-PLUGINS.md](../../../ARCHITECTURE-PLUGINS.md); it is not repeated
here. Two decisions carry the weight:

- [ADR 0011](../../decisions/0011-plugin-transport-jsonrpc.md): JSON-RPC 2.0
  over stdio rather than one-shot argv, WASM or HTTP.
- [ADR 0012](../../decisions/0012-capabilities-over-tools.md): capability
  interfaces rather than one prefix per integration.

## Goals / Non-Goals

**Goals:**

- A third-party plugin runs against a documented contract with no PR here.
- The handshake, permissions and manifest are strict enough that a broken plugin
  is a visible diagnostic, never a silent absence.
- First-party built-ins are expressed on the same wire protocol, while existing
  triggers, rows, ranking, rail groups and keybindings stay intact.

**Non-Goals:**

- Sandboxing, remote transport, marketplace, signing/content hashes and a
  Settings secret editor (§10 and §11 of the RFC).
- Plugin implementations of `clipboard` and `appindex`; both stay kernel
  providers in 3.0.0.

## Decisions

1. **Protocol version is an integer and mismatches are refused.** `1` is the only
   accepted value; there is no feature probing and no downgrade.
2. **The handshake runs in both directions.** The plugin declares what it
   implements, then the host grants permissions and settings. A plugin cannot
   widen its own capability set at runtime.
3. **`provider.toml` command providers keep working through a shim.** The shim
   translates the old `type` frames to JSON-RPC in the plugin host, so no user
   command provider breaks; old `engine = "paths"` manifests are rejected with a
   migration diagnostic and replaced by the bundled `neo`/`neof` plugins.
4. **Permissions are per `(plugin id, version)` and visible.** A denied
   permission is an error code plus a row, never an empty result; Settings →
   Plugins Allow/Reset changes the answer.
5. **Secrets live in `plugins.db` (0600), keyed per plugin.** argv never carries a
   secret; the environment only carries a declared, granted key; plugins read
   and write secrets through the `secret` host service.
6. **Partial rows are a protocol feature, not a UI hack.** The provider protocol
   gains a partial-results channel so streaming plugins and built-ins share one
   path.
7. **The client is a separate headless executable.** `PaletteCLI` is built
   without AppKit and packaged inside the app at
   `Palette.app/Contents/Helpers/palette`; its local commands
   (`plugins validate`, `plugins install git+<url>`) run without the app, while
   socket commands require the running app (exit 2 otherwise), and `palette mcp`
   serves the four tools over stdio.
8. **Capabilities are selected in one place.** `[capabilities]` or the Settings
   → Plugins picker chooses the implementation for each kernel-owned generic
   trigger (`/pw`, `/code`, `/clip`, `/apps`, `/files`, `/snip`, `/cap`,
   `/theme`), with `[plugins] prefer/disabled/pin` and visible fallback rows;
   `clipboard` and `appindex` remain kernel providers.
9. **Capture UI stays in the kernel.** Bundled `shot`/`rec` plugins implement
   `capture` rows/actions and `capture.begin/stop/list/open`; TCC, display
   choice, annotator, recording controls/boundary and OCR remain kernel-owned,
   and `/shots`/`/ocr` remain kernel providers.

## Risks / Trade-offs

- [A plugin streams rows faster than the list can rank] → per-provider row cap
  and a publish budget, as the registry already does for parallel providers.
- [JSON-RPC framing doubles the bytes of the old protocol] → rows are compact
  and large file snapshots stream in chunks under the 1 MiB frame cap.
- [The shim hides drift between the two protocols] → the conformance harness
  runs the legacy `hello` example through the shim and plugin tests cover the
  JSON-RPC contract.
- [Permission prompts train users to click Allow] → one sheet per plugin
  version, plain-English lines, and Deny is a first-class button.
- [A capability with no implementation looks like a missing feature] → the
  generic trigger answers with a row that names the capability and what to
  install, plus a diagnostic.
- [A secret editor is not shipped] → Settings → Plugins shows permissions and
  diagnostics; plugins write secrets through `secret.set` after consent and the
  example README documents seeding `plugins.db` until an editor lands.

## Migration Plan

All six milestones are implemented in the 3.0.0 tree. Existing `provider.toml`
command files load unchanged through the shim, `plugins/` is created next to
`providers/` on launch, and built-in providers move to bundled plugins without
renaming item ids (`<plugin-id>:<item-id>`) or trigger words. Rollback is
reverting the 3.0.0 change; no data migration is required.

## Links

- [ARCHITECTURE-PLUGINS.md](../../../ARCHITECTURE-PLUGINS.md)
- [ADR 0011](../../decisions/0011-plugin-transport-jsonrpc.md)
- [ADR 0012](../../decisions/0012-capabilities-over-tools.md)
- [tasks.md](tasks.md)
