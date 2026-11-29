# Design

## Context

This change lands milestone 1 of the provider/plugin platform. The full design —
layers, wire protocol, capability contracts, manifest, lifecycle, permissions,
clients, migration plan, non-goals — is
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
- The shipped app is unchanged from the user's side: same triggers, same rows,
  same ranking, same 843 green tests.

**Non-Goals:**

- Extracting any built-in provider (milestones 2 and 5).
- Capability selection UI and generic triggers (milestone 4).
- Socket, CLI search/action and MCP (milestone 6).
- Sandboxing, remote transport, marketplace, signing (§10 of the RFC).

## Decisions

1. **Protocol version is an integer and mismatches are refused.** `1` is the only
   accepted value; there is no feature probing and no downgrade.
2. **The handshake runs in both directions.** The plugin declares what it
   implements, then the host grants permissions and settings. A plugin cannot
   widen its own capability set at runtime.
3. **`provider.toml` command providers keep working through a shim.** The shim
   translates the old `type` frames to JSON-RPC in the plugin host, so no user
   provider breaks in milestone 1 and the shim is deleted with the last
   `provider.toml` in the tree.
4. **Permissions are per `(plugin id, version)` and visible.** A denied
   permission is an error code plus a row, never an empty result.
5. **Secrets live in `plugins.db` (0600), keyed per plugin.** argv never carries a
   secret; the environment only carries a declared, granted key.
6. **Partial rows are a protocol feature, not a UI hack.** The provider protocol
   gains a partial-results channel so the streaming plugin and the built-ins use
   one path.
7. **The client target is a separate executable.** `palette plugins validate`
   ships without linking AppKit, so validation runs in CI on Linux-less macOS
   runners and on a user's machine without launching the GUI.

## Risks / Trade-offs

- [A plugin streams rows faster than the list can rank] → per-provider row cap
  and a publish budget, as the registry already does for parallel providers.
- [JSON-RPC framing doubles the bytes of the current protocol] → rows are
  compact; measured against the `hello` example in the conformance harness.
- [The shim hides drift between the two protocols] → the conformance harness
  runs the example provider through both paths and compares output.
- [Permission prompts train users to click Allow] → one sheet per plugin
  version, plain-English lines, and Deny is a first-class button.
- [A capability with no implementation looks like a missing feature] → the
  generic trigger answers with a row that names the capability and what to
  install (milestone 4; the kernel prints the same diagnostic in milestone 1).

## Migration Plan

Milestone 1 only; the rest is in §9 of the RFC. Existing `provider.toml` files
load unchanged through the shim, `plugins/` is created next to `providers/` on
launch, and nothing is moved or deleted. Rollback is deleting the new code path:
the shim keeps the old protocol reachable until milestone 2 removes the last
`provider.toml`.

## Links

- [ARCHITECTURE-PLUGINS.md](../../../ARCHITECTURE-PLUGINS.md)
- [ADR 0011](../../decisions/0011-plugin-transport-jsonrpc.md)
- [ADR 0012](../../decisions/0012-capabilities-over-tools.md)
- [tasks.md](tasks.md)
