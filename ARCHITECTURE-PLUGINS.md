# Provider and plugin platform — design RFC

- Status: proposed
- Date: 2026-11-29
- Decisions: [0011](openspec/decisions/0011-plugin-transport-jsonrpc.md), [0012](openspec/decisions/0012-capabilities-over-tools.md)
- Change: [provider-plugin-api](openspec/changes/provider-plugin-api/proposal.md)
- Current tree: [ARCHITECTURE.md](ARCHITECTURE.md), provider protocol today: [PROVIDERS.md](PROVIDERS.md)

This document is the target design, not a description of the shipped build. It
supersedes the provider half of `ARCHITECTURE.md` once the migration lands; the
rest of that file (stack, storage, clipboard, packaging) still applies.

## 1. Goals

1. **Third-party providers without PRs.** A Bitwarden, 1Password, Linear or
   Jira provider ships from its own repository, is installed by dropping a
   directory in place, and needs nothing from this repo.
2. **Generic capabilities.** Passwords, CodeHost, Clipboard, AppIndex, Files,
   Snippets, Capture and Theme are interfaces, not providers. The user picks the
   implementation; the trigger, the rail row and the keybindings stay the same
   when they switch from Bitwarden to 1Password.
3. **One process, two roles.** Any CLI or TUI can be a plugin (it answers
   queries) and a client (it asks Palette to search or to run an action),
   because both speak the same JSON-RPC dialect.
4. **First-party built-ins become plugins.** Bitwarden, GitHub, snippets,
   capture, themes and the paths engine are re-expressed on the public API, so
   the API is exercised by the code that ships.

## 2. Layers

```
┌──────────────────────────────────────────────────────────────────┐
│ clients      palette CLI · MCP server · external TUI             │
│              Unix socket, NDJSON JSON-RPC                        │
├──────────────────────────────────────────────────────────────────┤
│ kernel       query parsing · ranking · panel/TUI host            │
│              action runner · config · permissions · sockets      │
├──────────────────────────────────────────────────────────────────┤
│ capability   passwords · codehost · clipboard · appindex         │
│ API          files · snippets · capture · theme                  │
├──────────────────────────────────────────────────────────────────┤
│ plugin host  discovery · supervision · JSON-RPC over stdio       │
└──────────────────────────────────────────────────────────────────┘
                        │                         │
                 built-in plugins          third-party plugins
                 (same wire protocol)      (same wire protocol)
```

**Kernel.** Owns everything the user sees and everything decided once: the
query grammar, the merge and ranking, the panel and its focus zones, the action
runner for declarative actions, config and theme loading, the permission store,
the Unix socket, and the plugin supervisor. Nothing in the kernel knows what a
password is; it knows a capability named `passwords` exists.

**Capability API.** For each capability: the operations a plugin must implement,
the row shape those operations return, and the actions a row may carry. Defined
in §4. A capability has zero or more installed implementations and exactly one
selected implementation.

**Plugin host.** Discovers manifests, spawns plugins lazily, enforces timeouts,
restarts with backoff, and translates between the kernel's provider protocol and
JSON-RPC. It is the only code that touches plugin stdin/stdout.

**Clients.** Out-of-process consumers of the kernel. Same JSON-RPC encoding over
a Unix socket instead of stdio; the CLI and the MCP server are thin adapters.

Dependency rule: kernel → capability API → plugin host. A plugin depends on
nothing in this repo except the documented wire format. Built-in plugins live in
the same tree but may only import the capability API.

## 3. Wire protocol

### 3.1 Framing

Newline-delimited JSON-RPC 2.0 over stdio, one request or response per line.

- UTF-8, `\n` terminated, no BOM, no pretty-printing, no JSON-RPC batches.
- stdout carries protocol frames only. A plugin that writes anything else is
  logged and the frame is dropped.
- Diagnostics go to stderr (captured into the Palette log with the plugin id) or
  through `log`. Both are visible in `palette plugins list --verbose`.
- Common request fields: `id` (string, unique per process), `method`, `params`.
  A notification omits `id` and gets no response. A response carries exactly one
  of `result` or `error`.
- Host ids are `h<n>`; plugin ids are `p<n>`. Ids are opaque strings.
- A frame over 1 MiB is rejected with `-32600`; three rejections in a row mark
  the plugin `degraded` and are reported, never swallowed.
- `initialize` must be the first message in both directions. Anything else
  before it is answered with `-32006`.

### 3.2 Handshake

1. The host spawns `entry` (argv, no shell) with `cwd` at the plugin directory,
   a sanitized environment plus `PALETTE_PLUGIN_ID`, `PALETTE_CONFIG_DIR`,
   `PALETTE_SOCKET`.
2. Plugin → host `initialize` **notification**: what the plugin is and what it
   implements.
3. Host → plugin `initialize` **request**: what the user granted. The manifest
   and the declaration must agree; a capability the manifest did not declare, or
   one the user denied, is dropped from `granted` instead of being called.
4. Host → plugin `search` / capability operations.

```jsonc
// plugin → host (notification)
{"jsonrpc":"2.0","method":"initialize","params":{
  "protocol":1,
  "plugin":{"id":"sh.1password","name":"1Password","version":"1.2.0"},
  "capabilities":["passwords"],
  "triggers":[{"trigger":"pw","capability":"passwords","label":"1Password"}]
}}

// host → plugin (request, id "h1")
{"jsonrpc":"2.0","id":"h1","method":"initialize","params":{
  "protocol":1,
  "host":{"version":"2.21.0"},
  "granted":["clipboard","notify","secret.op_token"],
  "capabilities":["passwords"],
  "triggers":[{"trigger":"pw","capability":"passwords"}],
  "settings":{"vault":"Personal"}
}}
```

`protocol` is an integer, currently `1`. A plugin declaring a version the host
does not implement is not searched: the host answers `-32007`, marks the plugin
incompatible, and `palette plugins list` names the required version. There is no
silent downgrade and no "best effort" parse.

### 3.3 Plugin → host methods

| Method | Kind | Params | Result |
|---|---|---|---|
| `initialize` | notification | `protocol`, `plugin{id,name,version}`, `capabilities[]`, `triggers[]` | — |
| `health` | request | `state` (`ready`/`degraded`), `detail?` | `{ok, panelOpen, granted[]}` |
| `search` | notification | `id`, `items[]`, `partial`, `error?{code,message}` | — |
| `action` | notification | `id`, `state` (`running`/`done`/`failed`), `message?` | — |
| `notify` | request | `level` (`info`/`warning`/`error`), `message` | `{}` |
| `log` | notification | `level`, `message` | — |
| `readClipboard` | request | `kind` (`text`/`image`), `concealedOk?` | `{text?, base64?, concealed}` |
| `writeClipboard` | request | `text` or `base64`, `concealed?`, `clearAfterMs?` | `{}` |
| `openTerminal` | request | `command` (argv), `cwd?`, `title?` | `{ok}` |
| `prompt` | request | `kind` (`text`/`secure_text`/`confirm`), `title`, `placeholder?`, `validation?` | `{value, cancelled}` |
| `theme` | request | `op` (`current`/`list`) | `{id?, themes?}` |
| `confirm` | request | `title`, `message?`, `confirmTitle?`, `destructive?` | `{confirmed}` |
| `secret` | request | `op` (`get`/`set`/`delete`), `key`, `value?` | `{value?}` |

`search` and `action` are notifications correlated by the `id` of the host
request they belong to: rows stream as `partial: true`, and the last frame sets
`partial: false` (or carries `error`). `action` reports progress for an
in-flight `invoke`.

`secret` is keyed and permission-gated: `secret.<key>` must be granted, and the
first call prompts for consent. A denied or missing grant is `-32001`, never an
empty string.

Applying a theme is not a plugin call: a row carries a declarative `theme.apply`
action and the kernel runs it as a user action. `theme` reads are free.

### 3.4 Host → plugin methods

| Method | Kind | Params | Result |
|---|---|---|---|
| `initialize` | request | `protocol`, `host{version}`, `granted[]`, `capabilities[]`, `triggers[]`, `settings` | `{protocol, ok}` |
| `search` | request | `id`, `query`, `hints{trigger,capability,prefix,bound}`, `limit`, `fields?` | `{items[]?, partial?}` |
| `invoke` | request | `id`, `action{id,kind,value}`, `item{id,title,subtitle,payload?}` | `{ok, message?}` |
| `cancel` | notification | `id` | — |
| `reload` | request | `reason` (`settings`/`config`/`manual`) | `{ok}` |

Capability operations are host → plugin requests named `<capability>.<op>`, e.g.
`passwords.list`. They are documented per capability in §4.

A plugin that answers a query in one shot puts its rows in the `search` result;
a streaming plugin acknowledges with `{"items":[],"partial":true}` and then
sends `search` notifications. Both are valid; the host merges identically and
keeps the selection on the same item id.

`fields` is the projection the host can display without extra calls: `preview`
and `actions` are opt-in, so a plugin returning 500 rows does not pay for
previews nobody opens.

### 3.5 Rows and actions

```jsonc
{
  "id": "01H8…",                 // stable per item; frecency keys on plugin:id
  "title": "GitHub — work",
  "subtitle": "myleshen · myleshen",
  "icon": {"type":"symbol","value":"person.badge.key"},
  "badge": "PASSWORDS",
  "group": "Logins",
  "accent": "#89b4fa",
  "score": 0.8,                   // optional hint, added to the match score
  "copyable": ["password","totp"],// what ⏎ may put on the clipboard
  "payload": {"id":"…"},          // opaque; echoed back in invoke
  "actions": [
    {"id":"copy-password","title":"Copy password","kind":"copy_text","value":"…","concealed":true,"clear_after_ms":30000},
    {"id":"open","title":"Open website","kind":"open_url","value":"https://…"},
    {"id":"reveal","title":"Show details","kind":"custom"}
  ]
}
```

Action kinds are the existing set — `open_path`, `open_path_with`, `open_url`,
`reveal`, `copy_text`, `paste_text`, `run`, `custom` — plus `theme.apply`.
`custom` sends the action back through `invoke`. The first action is ⏎, the
second is ⌘⏎, the rest are listed under ⌘K.

Rows for a capability add the fields its contract names (`username`, `url`,
`secretKind`, `repo`, `ref`), and the kernel renders them without special cases
per plugin.

### 3.6 Errors

| Code | Meaning |
|---|---|
| `-32700` | parse error |
| `-32600` | invalid request / frame too large |
| `-32601` | method not found |
| `-32602` | invalid params |
| `-32603` | internal error |
| `-32001` | permission denied |
| `-32002` | unsupported capability |
| `-32003` | locked (vault needs unlock) |
| `-32004` | cancelled |
| `-32005` | timeout |
| `-32006` | not ready (no handshake yet) |
| `-32007` | unsupported protocol version |

Every error surfaces: as a row when the user asked for something, as a
diagnostic in Settings → Plugins otherwise. A plugin that fails three queries in
a row is marked `degraded` and its trigger row says why.

## 4. Capability contracts

A capability fixes the operations, the row fields and the actions. Everything
else (auth, caching, network) belongs to the implementation.

### 4.1 Passwords

| Op | Params | Result |
|---|---|---|
| `status` | — | `{state: "ok"\|"locked"\|"signedOut"\|"missing", account?}` |
| `unlock` | — | `{state}` (the plugin may use `prompt kind=secure_text`) |
| `list` | `{query?, limit?, kinds?}` | `{items: [password]}` |
| `get` | `{id, field}` (`password`/`username`/`notes`) | `{value}` (never cached by the kernel) |
| `totp` | `{id}` | `{code, expiresIn}` |
| `open` | `{id}` | `{ok}` (opens the URL or reveals the vault item) |

```jsonc
{
  "id": "bw:4f1c…",
  "title": "GitHub",
  "subtitle": "myleshen",
  "username": "myleshen",
  "url": "https://github.com",
  "secretKind": "password",     // password | totp | note | key
  "copyable": ["password","username","totp"]
}
```

`status` is the only op the kernel calls before `list`; `unlock` runs when the
user acts on the locked row, and a locked vault makes `/pw` answer with one row
that unlocks instead of an empty list. `get` and `totp` values go straight to the
clipboard with `concealed: true` and a 30 s clear timer unless the row says
otherwise.

### 4.2 CodeHost

| Op | Params | Result |
|---|---|---|
| `pullRequests` | `{repo?, scope: "mine"\|"review"\|"all", limit?}` | `{items: [pullRequest]}` |
| `issues` | `{repo?, scope: "mine"\|"assigned"\|"all", limit?}` | `{items: [issue]}` |
| `repositories` | `{query?, limit?}` | `{items: [repository]}` |
| `notifications` | `{unreadOnly?, limit?}` | `{items: [notification]}` |
| `open` | `{repo, kind, number?, ref?}` | `{ok}` |

```jsonc
{
  "id": "gh:pr:1842",
  "title": "Provider plugin platform",
  "subtitle": "myleshen/palette · #1842 · 3 checks",
  "repo": {"owner":"myleshen","name":"palette"},
  "ref": {"kind":"pullRequest","number":1842,"sha":"a1b2c3d","branch":"plugin-api"},
  "state": "open",              // open | draft | merged | closed
  "badge": "PR"
}
```

`ref` is what `open` and local checkout use; a missing `number` means the row is
a repository or a notification with no ref. Actions that need a checkout are
declarative (`run` with argv, or `custom` back to the plugin) so the kernel does
not learn git.

### 4.3 Clipboard

Host-implemented in v1, plugin-compatible later. Kernel ops: `list`,
`search`, `get`, `pin`, `delete`, `clear`, `transform`. Row shape adds `kind`
(`text`/`image`/`files`), `hash`, `pinned`, `created`. The kernel keeps polling
the pasteboard and writing history; a plugin that claims `clipboard` replaces
only the query side, so a broken clipboard plugin cannot stop history.

### 4.4 AppIndex

Host-implemented in v1, plugin-compatible later. Kernel ops: `list`, `search`,
`launch`, `reveal`, `icon`. Row shape adds `bundleID`, `path`. The bundled scan
stays in the kernel so hotkey-to-first-row latency does not depend on a child
process.

### 4.5 Files, Snippets, Capture, Theme

| Capability | Ops | Row extras |
|---|---|---|
| `files` | `search`, `open`, `reveal`, `roots` | `path`, `isDirectory`, `size`, `modified` |
| `snippets` | `list`, `expand`, `save` | `body`, `language`, `placeholders[]` |
| `capture` | `begin`, `stop`, `list`, `open` | `kind` (`screenshot`/`recording`), `path`, `durationMs` |
| `theme` | `current`, `list` | `palette[]`, `appearance` (`dark`/`light`) |

`files` absorbs today's declarative paths engine: the fd/fzf walk becomes the
first-party plugin, and `[scopes.*]` stays kernel config passed through
`initialize`.

## 5. Manifest

`plugin.toml` is canonical and the only manifest format — one config language across Palette.

```json
{
  "id": "sh.1password",
  "name": "1Password",
  "version": "1.2.0",
  "protocol": 1,
  "entry": ["./bin/onepassword-palette", "--stdio"],
  "capabilities": ["passwords"],
  "triggers": [{"trigger": "pw", "capability": "passwords"}],
  "permissions": ["clipboard", "notify", "secret.op_token"],
  "requires": {"platform": "macos>=14", "tool": ["op"]},
  "settings": {
    "type": "object",
    "properties": {"vault": {"type": "string", "default": "Personal"}}
  }
}
```

| Field | Rule |
|---|---|
| `id` | `^[a-z0-9][a-z0-9._-]*$`, must equal the directory name, unique per install |
| `name` | non-empty, shown in the rail and Settings |
| `version` | semver; used by pinning and `requires.plugin` |
| `protocol` | integer; `1` is the only accepted value |
| `entry` | non-empty argv; first element resolved against the plugin directory; must be executable; no shell |
| `capabilities` | subset of the kernel's capability names; at least one |
| `triggers` | `^[a-z0-9][a-z0-9._-]*$`, lowercase, unique within the manifest, at most one per capability, and each must name a declared capability |
| `permissions` | subset of §7; each `secret.<key>` matches `^secret\.[a-z0-9._-]+$` |
| `requires` | `platform`, `tool[]` (resolved by ToolLocator), `plugin` (`id@range`) |
| `settings` | flat JSON Schema: `string`, `number`, `boolean`, `enum`; rendered as a Settings form |

Validation rules beyond the table: an unknown key is a warning, not a failure;
an unknown capability, permission or protocol is an error; a manifest that fails
validation never runs. `palette plugins validate [path]` prints one line per
diagnostic with the field path and exits non-zero on any error. The app runs the
same validator at load time and shows failures as diagnostics instead of
dropping the plugin silently.

## 6. Discovery and lifecycle

| Purpose | Path |
|---|---|
| User plugins | `$XDG_CONFIG_HOME/palette/plugins/<id>/` (`~/.config/palette/plugins/<id>/`) |
| Bundled plugins | `Palette.app/Contents/Resources/Plugins/<id>/` |
| Grants and secrets | `$XDG_STATE_HOME/palette/plugins.db` (0600) |
| Socket | `$XDG_STATE_HOME/palette/palette.sock` (0600, dir 0700) |

- **Override by id.** A user plugin with a bundled plugin's id replaces it, as
  today (`ManifestLoader.load`, `Sources/PaletteRuntime/Manifest.swift:111`).
- **Trigger precedence.** Two different ids claiming one trigger: an explicit
  `[plugins] prefer = { pw = "sh.1password" }` wins; otherwise higher `priority`,
  then the lexicographically smaller id. The loser stays installed and callable
  through `palette action`, and both are listed with a warning. Today the rule is
  id-only (`Sources/PaletteRuntime/ProviderRegistry.swift:139`).
- **Enable/disable.** `[plugins] disabled = ["…"]` in `config.toml`, plus a
  toggle in Settings → Plugins. Disabled means no process, no trigger, no rail
  row, and a disabled capability falls back to the next implementation.
- **Hot reload.** The plugin directory is watched; a manifest or entry change
  debounces 300 ms, then sends `reload` and restarts only if `entry` or
  `version` changed. A new plugin is discovered without a restart.
- **Version pinning.** `[plugins.pin] "sh.1password" = ">=1.2,<2"`; a manifest
  outside its range is refused with a visible diagnostic.
- **Install from git (after v1).** `palette plugins install git+https://…` clones
  into the plugin directory, validates, and prompts for permissions. Nothing
  else in v1 assumes it exists.

## 7. Permissions and secrets

Declared permissions:

| Permission | Grants |
|---|---|
| `clipboard` | `readClipboard`, `writeClipboard` |
| `notify` | `notify` |
| `terminal` | `openTerminal` |
| `network` | the manifest may claim network use; the kernel does not sandbox it but shows it in consent |
| `files.read` / `files.write` | rows and actions may touch those paths |
| `secret.<key>` | `secret.get`/`set`/`delete` for that key only |

First run of a plugin shows what it declared, in the plugin's own words plus the
kernel's plain-English line, and stores the answer per `(plugin id, version)`.
Allow / Allow once / Deny. A denied permission is not retried on every query; the
call returns `-32001`, the row explains it, and Settings → Plugins has a button
to change the answer. No permission is implied by another.

Secrets: the kernel holds per-plugin key/value pairs in `plugins.db` (0600).
They are never passed in argv. They reach the environment only when the manifest
maps an env name to a granted key — `"env": {"OP_TOKEN": "secret.op_token"}` —
and only with that key granted. Plugins that store secrets themselves are not
prevented, but the documented path is `secret`, so the values are not duplicated
into dotfiles and shell history.

## 8. Clients

Unix socket, same NDJSON JSON-RPC. Default
`$XDG_STATE_HOME/palette/palette.sock`; the app creates it at startup, removes a
stale socket, and refuses a second instance. Framing and error codes are
identical to §3.1 and §3.6.

Client handshake: host → client `initialize` is not used; the client sends
`initialize` as a request with `{"client":{"name":"palette-cli","version":"1.0"}}`
and gets `{protocol, version, capabilities[]}`.

| Method | Params | Result |
|---|---|---|
| `search` | `query`, `limit?`, `bound?` | `{items[], parsed{scope,text}}` |
| `watch` | `query` | stream of `search` notifications until `cancel` |
| `action` | `item`, `action?` | `{ok, message?}` |
| `plugins.list` / `.enable` / `.disable` / `.validate` | `id?`, `path?` | `{plugins[], diagnostics[]}` |
| `clipboard.read` / `.write` | as §4.3 | as §4.3 |
| `theme.current` / `.list` | as §4.5 | as §4.5 |
| `theme.apply` | `id` | `{ok}` (applies through the kernel's theme engine) |

CLI:

```
palette search "github pr" [--json] [--limit 20] [--trigger ghp]
palette action "gh:pr:1842" [--action open]
palette watch            # search updates as JSON lines
palette plugins list|validate|enable|disable [id|path]
palette mcp              # MCP server on stdio
```

`palette search` returns the same rows, in the same order, as the panel for the
same query — it calls the kernel's registry, not a reimplementation. If the app
is not running the CLI exits 2 with "Palette is not running"; v1 does not
auto-launch the GUI.

MCP tools map onto socket methods with no extra logic:

| MCP tool | Socket method |
|---|---|
| `palette_search` | `search` |
| `palette_action` | `action` |
| `palette_clipboard` | `clipboard.read` / `clipboard.write` |
| `palette_theme` | `theme.current` / `theme.apply` |

A plugin and a client can be the same binary: `palette watch` inside a TUI, or a
plugin that calls `palette action` for rows another plugin produced.

## 9. Migration plan

Each milestone ships on `main` with the existing UX intact. Membership changes
only when its gate passes.

| # | Milestone | Acceptance gate |
|---|---|---|
| 1 | **Protocol and plugin host.** JSON-RPC 2.0 codec, handshake, host bridge methods, permissions, discovery under `plugins/`, `palette plugins validate`, streaming rows. `provider.toml` command providers keep working through a translation shim. | `swift test` green with the existing 843 tests, the `Resources/Examples/hello` provider answers through the new codec, and every prefix, rail row, and badge in the app is unchanged. |
| 2 | **Bitwarden extracted.** The bundled Bitwarden provider becomes a first-party plugin implementing `passwords`, shipped in `Resources/Plugins/`, with `/bw`, `/bwu`, `/bwt`, `/bwn`, `/bwo` declared as its triggers. | All five triggers return the same rows as 2.20.1; unlock, TOTP, copy, paste, 30 s clear and the login/install rows verified by hand; tests green; no Bitwarden code left in `Sources/PaletteProviders`. |
| 3 | **1Password, third-party.** An external repository implements `passwords` on the public API only, installed by copying a directory. | Installed from a clean `~/.config/palette/plugins/` with no repo change; `/pw` lists and copies; every secret goes through `secret`; the consent sheet shows `clipboard`, `notify`, `secret.*`; denied permission is visible, not silent. |
| 4 | **Capability registry.** `[capabilities]` selection, generic triggers, fallback when the chosen implementation is disabled or missing, Settings → Plugins picker. | With both password plugins installed, switching the implementation changes `/pw` without touching config by hand; disabling the chosen one falls back with a row that names the reason; two plugins on one trigger follow §6 precedence. |
| 5 | **The rest of the built-ins.** `codehost` (GitHub family), `files` (paths engine), `snippets`, `capture`, `theme` move to plugins; `clipboard` and `appindex` stay host-implemented behind the same API. | Each capability has a first-party plugin and a conformance test; the kernel no longer links the provider code it replaced; the rail groups and closed-trigger behaviour are unchanged. |
| 6 | **CLI and MCP.** `palette` executable, socket server, `search`/`action`/`watch`/`plugins`, MCP server. | `palette search` matches the panel for the same query including order; `palette action` runs a real copy and a real open; `palette_search`/`palette_action`/`palette_clipboard`/`palette_theme` work from an MCP client; the GUI is unaffected when the socket is unused. |

Rollback is per milestone: each one is additive until its gate, and milestones 2
and 5 keep the old provider compiled until the plugin is verified on `main`.
There is no data migration; frecency survives because item ids stay
`<plugin-id>:<item-id>`.

## 10. Non-goals for v1

- **WASM sandbox.** Plugins are child processes with the user's privileges. Say
  so in the install copy; do not pretend otherwise.
- **Remote plugins over the network.** No HTTP transport, no plugin server, no
  multi-machine search.
- **Plugin marketplace UI.** Discovery is a directory, a git URL later, and a
  README.
- **Signing and notarisation of plugins.** Ad-hoc signing already prevents a
  meaningful chain; content hashes and trust prompts stay on the roadmap.

## 11. Gaps in the current tree (2.20.1)

What the proposed contracts need that the code cannot do yet. Line numbers as of
this RFC; none of these is a protocol flaw, they are the kernel work in
milestone 1.

| Need | Today | Change |
|---|---|---|
| Streamed rows reach the list | `search` returns a finished array (`Sources/PaletteCore/Models.swift:364`), partial results are accumulated until `done` (`Sources/PaletteRuntime/ExternalProvider.swift:270`) | Provider protocol gains a partial-results channel; the registry already publishes on the main actor |
| Clipboard, terminal, theme, confirm, secret for plugins | `HostBridge` exposes prompt, notify, copy, progress only (`Sources/PaletteCore/Models.swift:430`) | Extend the host protocol and the proxy (`Sources/PaletteApp/AppDelegate.swift:11`) |
| Action outcome | `activate` is fire-and-forget (`Sources/PaletteRuntime/ExternalProvider.swift:100`, `ProviderRegistry.swift:283`) | `invoke` request/response plus `action` notifications |
| Permissions and consent | No manifest field, no gate (`Sources/PaletteRuntime/Manifest.swift:35`) | Manifest field, store, prompt, enforcement |
| Two triggers per capability, capability mapping | One `trigger` string per provider (`Manifest.swift:38`), validated as a bare word (`Manifest.swift:173`) | Capability-scoped triggers and a trigger → capability table |
| Manifest schema | TOML only, no version/permissions fields (`Manifest.swift:138`, `:155`) | Versioned `plugin.toml` schema with capabilities, triggers and permissions |
| Socket, CLI, MCP | One executable target (`Package.swift:7`); no socket code in `Sources` | New client target plus a listener in the kernel |
| Trigger collision policy | Lexicographically smaller provider id wins (`ProviderRegistry.swift:139`) | Explicit preference, then priority, then id |
| Plugin directory | `~/.config/palette/providers` (`Sources/PaletteCore/Config.swift:669`) | `plugins/` added beside it; `providers/` keeps working until the TOML shim is deleted |
