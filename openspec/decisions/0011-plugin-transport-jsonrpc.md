# 0011. Plugins speak JSON-RPC 2.0 over stdio

- Status: proposed
- Date: 2026-11-29

## Context

Palette's current external provider lane is a long-lived child process speaking
a private `type`-keyed newline-delimited JSON protocol. It works, but every
message is Palette-specific: `{"type":"query","id":"q7"}`, `{"type":"results"}`,
`{"type":"done"}`. There is no standard envelope, no error codes, no
request/response symmetry, and the same protocol cannot be reused for the
launcher's other role — answering a query posed by another program.

The platform needs one transport that a plugin can implement in twenty lines of
any language, that a client can consume too, and that is documented outside this
repository.

## Options considered

- **One-shot argv.** Run `<provider> list <query>` and `<provider> act <id>`,
  the rofi/wofi script model. Simplest to write, no supervision, no state. But a
  cold start per keystroke (Python: 40–80 ms), no streaming partial rows, no way
  for the provider to ask the host anything (unlock, prompt, clipboard), and no
  place to hold a vault session.
- **JSON-RPC 2.0 over stdio (NDJSON).** Standard envelope, standard error codes,
  both directions are requests, notifications express streaming, and the same
  dialect works over a Unix socket for clients. Costs a supervisor, a handshake
  and slightly larger frames.
- **WASM.** Real sandbox and a stable ABI. But no mature Swift WASM host, no
  filesystem or Keychain access without bespoke imports, and every plugin author
  needs a toolchain. Sandboxing is a v2 problem, not a v1 blocker.
- **HTTP.** Easy to implement from any language, but needs a port, a bearer
  token, auth and lifecycle management, and it invites remote plugins by
  accident. Loopback HTTP also collides with local proxies and firewalls.

## Decision

Plugins and clients speak JSON-RPC 2.0 with newline-delimited framing: one
object per line, UTF-8, stdout carries protocol frames only. Version `1` is an
integer in the handshake and mismatches are refused. The host and the plugin
both initiate requests; streaming rows are notifications correlated by request
id. The same dialect runs over the Unix socket for the CLI and MCP server.

The existing `type`-keyed protocol survives only as a translation shim inside the
plugin host, deleted when the last `provider.toml` leaves the tree.

## Consequences

- A plugin is ~20 lines in Python or shell; a client is the same code pointed at
  a socket.
- Standard error codes (`-32601`, `-32602`, `-32001` …) replace ad-hoc strings,
  and permission denials become a documented failure instead of an empty list.
- Frames are larger than the compact `type` protocol; the conformance harness
  measures the `hello` provider on both paths before the shim is removed.
- The kernel must own a supervisor with timeouts, backoff and idle exit — work
  that already exists and moves rather than grows.
- stdio is not a sandbox. Plugins run with the user's privileges, and the install
  copy has to say so until WASM or signing exists.

## Links

- [ARCHITECTURE-PLUGINS.md §3](../../ARCHITECTURE-PLUGINS.md#3-wire-protocol)
- [0012](0012-capabilities-over-tools.md)
