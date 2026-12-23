# Provider and plugin platform — design RFC

- Status: shipped in v3.0.0 (milestones 1–6 implemented)
- Date: 2026-11-29 (design), implemented 2026-12-21
- Decisions: [0011](openspec/decisions/0011-plugin-transport-jsonrpc.md), [0012](openspec/decisions/0012-capabilities-over-tools.md)
- Change: [provider-plugin-api](openspec/changes/provider-plugin-api/proposal.md)
- Current tree: [ARCHITECTURE.md](ARCHITECTURE.md), provider protocol today: [PROVIDERS.md](PROVIDERS.md)

This document is the design of the v3.0.0 plugin platform. It
supersedes the provider half of `ARCHITECTURE.md`; the rest of that file
(stack, storage, clipboard, packaging) still applies.

## 1. Goals

1. **Third-party providers without PRs.** A Bitwarden, 1Password, Linear or
   Jira provider ships from its own repository, is installed by dropping a
   directory in place, and needs nothing from this repo.
2. **Generic capabilities.** Passwords, CodeHost, Clipboard, AppIndex, Files,
   Snippets, Capture, Theme and Command (user-invocable plugin utilities) are
   interfaces, not providers. The user picks the implementation; the trigger,
   the rail row and the keybindings stay the same when they switch from
   Bitwarden to 1Password. Command is the exception with no generic trigger:
   each command plugin declares its own words in `plugin.toml`.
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
│ API          files · snippets · capture · theme · command        │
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

For a copy-paste minimal plugin see README → **Create a plugin**; the complete
third-party example is
[Resources/Examples/plugins/sh.1password](Resources/Examples/plugins/sh.1password/README.md).
The bundled `palette-plugin` agent skill covers the same authoring workflow.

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
   a sanitized environment plus `PALETTE_PLUGIN_ID`, `PALETTE_CONFIG_DIR` and
   `PALETTE_STATE_DIR` (the host's resolved state directory, so app-owned
   plugin reports land beside Palette's own state). Plugins do not receive the
   CLI socket path.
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
  "host":{"version":"3.0.0"},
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
| `changed` | notification | `capability?` | — (background rows changed; the host re-runs a bound query) |
| `readClipboard` | request | `kind` (`text`/`image`), `concealedOk?` | `{text?, base64?, concealed}` |
| `writeClipboard` | request | `text` or `base64`, `concealed?`, `clearAfterMs?` | `{}` |
| `openTerminal` | request | `command` (argv), `cwd?`, `title?` | `{ok}` |
| `openPath` | request | `path` | `{ok}` (requires `files.read`) |
| `revealPath` | request | `path` | `{ok}` (requires `files.read`) |
| `capture` | request | `op` (`state`/`begin`/`stop`/`recognize`), `mode?`, `annotate?`, `openLink?` | state object, `{ok, path?}`, or `{message?}` (begin/stop/recognize require `notify`; capture UI stays in the kernel) |
| `prompt` | request | `kind` (`text`/`secure_text`/`confirm`), `title`, `placeholder?`, `validation?` | `{value, cancelled}` |
| `pickFiles` | request | `title?`, `multiple?`, `extensions?[]` (no dots) | `{paths[], cancelled}` (native file picker; no permission) |
| `pickDirectory` | request | `title?` | `{path?, cancelled}` (native folder chooser; no permission) |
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
| `search` | request | `id`, `query`, `hints{trigger,capability,prefix,bound}`, `limit`, `fields?`, `selectedIDs[]?` | `{items[]?, partial?}` |
| `invoke` | request | `id`, `action{id,kind,value}`, `item{id,title,subtitle,payload?}` | `{ok, message?}` |
| `cancel` | notification | `id` | — |
| `reload` | request | `reason` (`settings`/`config`/`manual`), `settings?` | `{ok}` |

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

Kernel-implemented in 3.0.0 (Shipped); plugin-compatible later. Kernel ops:
`list`, `search`, `get`, `pin`, `delete`, `clear`, `transform`; socket exposes
`clipboard.read`/`clipboard.write`. Row shape adds `kind`
(`text`/`image`/`files`), `hash`, `pinned`, `created`. The kernel keeps polling
the pasteboard and writing history; `/clip` is a kernel-owned generic trigger
and no plugin implements this capability in 3.0.0.

### 4.4 AppIndex

Kernel-implemented in 3.0.0 (Shipped); plugin-compatible later. Kernel ops:
`list`, `search`, `launch`, `reveal`, `icon`. Row shape adds `bundleID`,
`path`. The bundled scan stays in the kernel so hotkey-to-first-row latency does
not depend on a child process; `/apps` is a kernel-owned generic trigger.

### 4.5 Files, Snippets, Capture, Theme

| Capability | Ops | Row extras | 3.0.0 bundled implementation |
|---|---|---|---|
| `files` | `search`, `open`, `reveal`, `roots` | `path`, `isDirectory`, `size`, `modified` | `neo`/`neof` share `FilesPlugin`/`FilesPluginCore` |
| `snippets` | `list`, `expand`, `save` | `body`, `language`, `placeholders[]` | `snip` (`SnippetsPlugin`) |
| `capture` | `begin`, `stop`, `list`, `open` | `kind` (`screenshot`/`recording`), `path`, `durationMs` | `shot`/`rec` share `CapturePlugin`/`CapturePluginCore` |
| `theme` | `current`, `list` | `palette[]`, `appearance` (`dark`/`light`) | `theme` (`ThemePlugin`); applying is the kernel `theme.apply` action |

`files` absorbs the paths engine: the native walk and ranker become the
first-party plugin, and `[scopes.*]` stays kernel config passed through
`initialize`/`reload` settings. The bundled `neo` (`edit`) and `neof` (`editf`)
plugins share one executable and select `kind`/settings per manifest.

Capture keeps its UI and platform work in the kernel: the capture plugins only
render screenshot/recording rows and ask the host through `capture.begin`,
`capture.stop`, `capture.list` and `capture.open` plus search/invoke. Screen
Recording permission, the display chooser, annotator, recording options bar,
control bar, boundary overlay and OCR stay kernel-owned. `/shots` (capture
gallery with async previews) and `/ocr` remain kernel providers; `/shot` and
`/rec` are the capture plugins' triggers.

### 4.6 Generic triggers and selection

Each capability has one kernel-owned generic trigger. The 3.0.0 routing is:

| Capability | Generic trigger | 3.0.0 effective implementation |
|---|---|---|
| `passwords` | `pw` | selected/bundled plugin (`bitwarden` by default) |
| `codehost` | `code` | selected/bundled plugin (`github` by default) |
| `clipboard` | `clip` | kernel clipboard provider (always) |
| `appindex` | `apps` | kernel app provider (always) |
| `files` | `files` | selected/bundled plugin (`neo`/`neof`) |
| `snippets` | `snip` | selected/bundled plugin (`snip`) |
| `capture` | `cap` | selected/bundled plugin (`shot`/`rec`; id tie-break picks `rec`) |
| `theme` | `theme` | selected/bundled plugin (`theme`) |

`[capabilities] <capability> = "<plugin-id>"` selects the implementation. The
selected plugin must be installed, valid, enabled, not pin-refused and declare
the capability; otherwise Palette falls back to the next eligible implementation
(§6 precedence) and shows a row naming the disabled or missing plugin and the
fallback, plus a diagnostic. With no eligible plugin and no kernel fallback,
the generic trigger returns one row naming the capability and how to install or
select one instead of an empty list. Plugin-specific triggers keep working
alongside the generic trigger, and switching the selection changes only where
the generic trigger routes. `/clip` and `/apps` always serve the kernel
providers.

### 4.7 Command

`command` is the user-invocable utility capability: a plugin implements its own
triggers (for example `/uuid`, `/hash`, `/epoch`, `/base64`, `/jwt`, `/url`) and
handles `search` and `invoke` for each `[[triggers]]` entry whose
`capability = "command"`. Unlike the eight capabilities above, `command` has no
kernel-owned generic trigger, no `<capability>.<op>` operations, and no
selection slot: triggers live entirely in the plugin manifest, and
`[capabilities] command = "…"` is ignored with a config warning (Settings →
Plugins does not list it as a picker). The host grants `command` in the
handshake and passes `hints.capability = "command"` plus `hints.trigger` for the
matched word; the plugin answers `search`/`invoke` like any other provider.
Rows use the ordinary action set, so a command plugin can copy or paste results
with declarative `copy_text`/`paste_text` actions and needs no permissions at
all unless it calls host services. Multiple plugins claiming the same command
trigger use the ordinary precedence (`[plugins.prefer]` by trigger, then higher
`priority`, then the lexicographically smaller `id`) and produce a collision
warning; the loser stays callable through its other triggers. Bundled
implementations: `utils` (`uuid`, `hash`, `epoch`, `base64`, `jwt`, `url`),
`browser` (`tabs`, `history`, `books`, `bmarks`; Safari/Chromium tabs via
Automation, Firefox-family tabs via sessionstore, history/bookmarks read-only
from Chromium profiles, Safari and Firefox-family `places.sqlite`), and the
3.3.0 file-tool plugins `pdf` (`pdf`), `image` (`image`), `archive` (`zip`),
`checksum` (`checksum`), `dedupe` (`dupes`) and `batch-rename` (`rename`).
`pickFiles` and `pickDirectory` are user-mediated native pickers
(`NSOpenPanel`): hosts without a picker return `cancelled: true` (as
`PluginTester` does), and no permission is required because the user chooses
the paths.

## 5. Manifest

`plugin.toml` is canonical and the only plugin manifest format — one config language across Palette.

```toml
id = "sh.1password"
name = "1Password"
version = "1.2.0"
protocol = 1
entry = ["./bin/onepassword-palette", "--stdio"]
capabilities = ["passwords"]
permissions = ["clipboard", "notify", "secret.op_token"]
priority = 30
group_order = 30

[[triggers]]
trigger = "pw"
capability = "passwords"
label = "1Password"
short_name = "1Password"
icon = "key.fill"

[env]
OP_SERVICE_ACCOUNT_TOKEN = "secret.op_token"

[requires]
platform = "macos>=14"
tool = ["op"]

[settings]
type = "object"

[settings.properties.vault]
type = "string"
default = "Personal"
```

| Field | Rule |
|---|---|
| `id` | `^[a-z0-9][a-z0-9._-]*$`, must equal the directory name, unique per install |
| `name` | non-empty, shown in the rail and Settings |
| `version` | semver; used by pinning and `requires.plugin` |
| `protocol` | integer; `1` is the only accepted value |
| `entry` | non-empty argv; first element resolved against the plugin directory; must be executable; no shell |
| `capabilities` | subset of the kernel's capability names (`passwords`, `codehost`, `clipboard`, `appindex`, `files`, `snippets`, `capture`, `theme`, `command`); at least one |
| `triggers` | `^[a-z0-9][a-z0-9._-]*$`, lowercase, unique within the manifest, one or more per capability allowed (the capability's generic trigger stays owned by the kernel; `command` has none, so all its triggers come from the manifest), and each must name a declared capability; optional `label`, `short_name`, `icon` for rail metadata |
| `permissions` | subset of §7; each `secret.<key>` matches `^secret\.[a-z0-9._-]+$` |
| `requires` | `platform`, `tool[]` (resolved by ToolLocator), `plugin` (`id@range`) |
| `settings` | flat JSON Schema: `string`, `integer`, `number`, `boolean`, `enum`; defaults delivered to the plugin through `initialize`/`reload` |
| `env` | declares env names mapping to declared `secret.<key>` grants; only granted keys reach the environment |
| `priority` | integer tie-break for triggers (higher wins) |
| `group_order` | integer rail group order for multi-trigger plugins |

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
| Grants and secrets | `$XDG_STATE_HOME/palette/plugins.db` (0600) and its key `plugins.db.key` (0600) |
| Socket | `$XDG_STATE_HOME/palette/palette.sock` (0600, dir 0700) |

- **Override by id.** A user plugin with a bundled plugin's id replaces it.
- **Bundled plugins.** `Resources/Plugins/` ships `bitwarden` (`passwords`:
  `bw`, `bwu`, `bwt`, `bwn`, `bwo`), `github` (`codehost`: `gh`, `ghp`,
  `ghi`, `gha`, `ghn`, `ghr`, `ghb`), `neo`/`neof` (`files`: `edit`/`editf`),
  `snip` (`snippets`: `snip`), `theme` (`theme`: `theme`), `shot`/`rec`
  (`capture`: `shot`/`rec`), `utils` (`command`: `uuid`, `hash`, `epoch`,
  `base64`, `jwt`, `url`), `browser` (`command`: `tabs`, `history`, `books`,
  `bmarks`; open tabs via AppleScript Automation for running Safari/Chromium
  browsers plus Firefox-family sessionstore (Firefox, Zen, LibreWolf, Waterfox,
  Floorp), history and bookmarks read-only from Chromium profiles, Safari and
  Firefox-family `places.sqlite`, with Safari and Gecko DBs needing Full Disk
  Access if blocked), and the file-tool command plugins `pdf` (`pdf`), `image`
  (`image`), `archive` (`zip`), `checksum` (`checksum`), `dedupe` (`dupes`) and
  `batch-rename` (`rename`). `shot` and `rec` share priority 47, so the id
  tie-break selects `rec` for `/cap`; select `shot` via `[capabilities]` or
  `[plugins.prefer]`. `clipboard` and `appindex` stay kernel providers, as do
  `/shots` and `/ocr`. Command triggers are collision-checked with the same
  precedence as every other trigger; `command` is never selectable in
  `[capabilities]`.
- **Capability selection.** `[capabilities] <capability> = "<id>"` picks the
  implementation the generic trigger routes to. If that plugin is disabled,
  missing, invalid, pinned out or does not declare the capability, Palette
  falls back to the next eligible implementation (below) or the built-in
  provider and shows a row naming the plugin and the reason, plus a diagnostic.
- **Trigger precedence.** Two different ids claiming one trigger: an explicit
  `[plugins] prefer = { pw = "sh.1password" }` wins (keys are matched
  lowercased; a capability key matches every provider declaring it); otherwise
  higher `priority`, then the lexicographically smaller id. The loser stays
  installed and callable through its own triggers or `palette action`, and both
  are listed with a warning.
- **Enable/disable.** `[plugins] disabled = ["…"]` in `config.toml`, plus a
  toggle in Settings → Plugins. Disabled means no process, no trigger, no rail
  row, and a disabled capability falls back to the next implementation.
- **Hot reload.** The plugin directory is watched; a manifest or entry change
  debounces 300 ms, then sends `reload` and restarts only if `entry` or
  `version` changed. A new plugin is discovered without a restart.
- **Version pinning.** `[plugins.pin] "sh.1password" = ">=1.2,<2"`; a manifest
  outside its range is refused with a visible diagnostic.
- **Install from git.** `palette plugins install git+https://… [--ref
  <branch|tag|commit>] [--force]` (with `--rev` as an alias) validates the ref,
  shallow-clones branches/tags or clones and detaches a commit hash, rejects
  symlinks that escape the plugin directory, validates, atomically moves the
  tree into `plugins/<id>/` and refuses an existing id unless `--force`. A
  failure leaves an existing install untouched. The resolved commit is reported
  and recorded in `$XDG_STATE_HOME/palette/plugin-installs.json` (0600). The
  app discovers the plugin on its next refresh and asks for its permissions on
  first use. `palette plugins validate [path]` runs the same validation locally
  without the app (defaulting to the user plugins directory). For development,
  `palette plugins link <path> [--force]` validates a local plugin directory
  and atomically symlinks it to `plugins/<id>/` so edits are live.
  `palette plugins doctor` checks the config, plugin directory and state files
  offline (invalid manifests, dangling or stale entries, trigger collisions,
  plugin database/key permissions, socket type, install metadata).

## 7. Permissions and secrets

Declared permissions:

| Permission | Grants |
|---|---|
| `clipboard` | `readClipboard`, `writeClipboard` |
| `notify` | `notify` |
| `terminal` | `openTerminal`, and executing row actions (`run`, `openPathWith`) |
| `network` | the manifest may claim network use; the kernel does not sandbox it but shows it in consent |
| `files.read` / `files.write` | rows and actions may touch those paths |
| `secret.<key>` | `secret.get`/`set`/`delete` for that key only |

`pickFiles` and `pickDirectory` are not permission-gated: the host shows a
native open panel and only returns paths the user explicitly chose. Plugins
still declare `files.read`/`files.write`/`notify`/`clipboard` for the host calls
they make afterwards (`revealPath`, `notify`, `writeClipboard`).

Rows whose `run` or `openPathWith` action the plugin is not allowed to emit are
dropped before they reach the UI: a plugin must declare and be granted
`terminal` for the current version for those actions to survive.

First run of a plugin shows what it declared, in the plugin's own words plus the
kernel's plain-English line, and stores the answer per `(plugin id, version)`.
Allow / Allow once / Deny. A denied permission is not retried on every query; the
call returns `-32001`, the row explains it, and Settings → Plugins lists each
declared permission with its current state (Allowed / Denied / Allowed for this
session / Not requested), showing Allow only while not all are allowed and
Reset only when a decision exists. No permission is implied by another.

Status labels are user-facing: an enabled plugin that has not spawned yet (or
exited idle) reads **on demand**, a running one **ready**, a disabled one
**disabled**, and degraded/invalid/incompatible/failed states carry their
reason and a distinct warning or error tone. The host posts a coalesced
main-queue status-change notification so an open Settings window updates in
place without rebuilding.

Secrets: the kernel holds per-plugin key/value pairs in `plugins.db` (0600),
sealed with AES-GCM using a random 32-byte per-user key stored beside the
database as `plugins.db.key` (0600). Legacy plaintext rows are migrated in
place when read. Because the key lives next to the database, anyone who can
read both files can decrypt the values; the key never leaves this Mac. Secrets
are never passed in argv. They reach the environment only when the manifest
maps an env name to a granted key — `[env] OP_TOKEN = "secret.op_token"` — and
only with that key granted. Plugins that store secrets themselves are not
prevented, but the documented path is `secret`, so the values are not duplicated
into dotfiles and shell history. In 3.0.0 Settings → Plugins shows permissions
and Allow/Reset but does not edit arbitrary plugin settings or secret values;
plugins write secrets through `secret.set` after consent (the example plugin
README shows seeding `api_token` in `plugins.db`).

## 8. Clients

Unix socket, same NDJSON JSON-RPC. Default
`$XDG_STATE_HOME/palette/palette.sock` (`~/.local/state/palette/palette.sock`);
mode 0600 in a 0700 directory. The app creates it at startup, removes a stale
socket, refuses to replace a non-socket path, and refuses a second server
instance. Framing and error codes are identical to §3.1 and §3.6.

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

Socket actions are resolved only against host state: an `item` string or row
object is matched against the recent search cache or panel items, and
caller-supplied row fields and actions are ignored. Executing actions (`run`)
and `openPathWith` actions with `create = true` are refused over the socket.

CLI (packaged at `Palette.app/Contents/Helpers/palette`, built from the
`PaletteCLI` product):

```
palette search "github pr" [--json] [--limit 20] [--trigger ghp]
palette action "gh:pr:1842" [--action open]
palette watch "github pr"    # search updates as JSON lines until final or Ctrl-C
palette plugins new <id> [--name NAME] [--template python|swift|command] [--dir PARENT_DIR] [--force]
palette plugins test <path> [--query TEXT] [--trigger TRIGGER] [--action ID] [--allow PERM]... [--timeout SECONDS]
palette plugins list|validate|enable|disable [id|path]
palette plugins install git+https://… [--ref <branch|tag|commit>] [--force]
palette plugins link <path> [--force]
palette plugins doctor
palette skills list|path
palette skills install <name>... [--dir <dir>] [--force]
palette mcp                  # MCP server on stdio
```

`palette search` returns the same rows, in the same order, as the panel for the
same query — it calls the kernel's registry, not a reimplementation. `palette
plugins validate`, `palette plugins install` and the `skills` commands run
locally without the app; every other command requires the app, exits 2 with
"Palette is not running" when it is not running, and never auto-launches the
GUI. `plugins enable`/`disable` mutate `[plugins] disabled` and take effect
without restart.
Environment overrides `XDG_CONFIG_HOME`, `XDG_STATE_HOME`, `PALETTE_HOME`,
`PALETTE_CONFIG_DIR` and `PALETTE_STATE_DIR` resolve paths in both app and CLI.

Bundled agent skills live in `Resources/Skills/` and ship inside the app bundle
at `Contents/Resources/Skills/`: `palette` (CLI, socket and MCP usage) and
`palette-plugin` (creating, validating and installing plugins). `palette skills
list` names them with their descriptions, `palette skills path` prints the
bundled skills directory, and `palette skills install <name>... --dir <dir>
--force` copies the named skills into `--dir`, defaulting to
`~/.agents/skills` (or `PALETTE_AGENT_SKILLS_DIR` when set), refusing to
overwrite unless `--force` is passed; it runs locally without the app. To give
an agent the MCP tools, configure a stdio MCP server whose command is
`Palette.app/Contents/Helpers/palette` (or the local `build/Palette.app` path)
with args `["mcp"]`; the tools are `palette_search`, `palette_action`,
`palette_clipboard` and `palette_theme`, and Palette must be running for
socket-backed calls.

MCP tools map onto socket methods with no extra logic:

| MCP tool | Socket method |
|---|---|
| `palette_search` | `search` |
| `palette_action` | `action` |
| `palette_clipboard` | `clipboard.read` / `clipboard.write` |
| `palette_theme` | `theme.current` / `theme.apply` |

A plugin and a client can be the same binary: `palette watch` inside a TUI, or a
plugin that calls `palette action` for rows another plugin produced.

## 9. Migration plan (landed in 3.0.0)

All six milestones ship together in the 3.0.0 release on the stable channel
with the existing UX kept intact.

| # | Milestone | Status and acceptance gate |
|---|---|---|
| 1 | **Protocol and plugin host.** JSON-RPC 2.0 codec, handshake, host bridge methods, permissions, discovery under `plugins/`, `palette plugins validate`, streaming rows. `provider.toml` command providers keep working through a translation shim. | Landed: `swift test` green, the `Resources/Examples/hello` provider answers through the shim, and every existing prefix, rail row and badge is unchanged. |
| 2 | **Bitwarden extracted.** The bundled Bitwarden provider becomes a first-party plugin implementing `passwords`, shipped in `Resources/Plugins/`, with `/bw`, `/bwu`, `/bwt`, `/bwn`, `/bwo` declared as its triggers. | Landed: all five triggers keep their rows and actions; unlock, TOTP, copy, paste, 30 s clear and login/install rows verified; no Bitwarden code left in `Sources/PaletteProviders`. |
| 3 | **1Password, third-party.** An external repository implements `passwords` on the public API only, installed by copying a directory. | Landed as `Resources/Examples/plugins/sh.1password`: clean-directory install, `/pw`, capability ops, consent denial and host `secret` verified with a fake `op`. |
| 4 | **Capability registry.** `[capabilities]` selection, generic triggers, fallback when the chosen implementation is disabled or missing, Settings → Plugins picker. | Landed: switching password implementations changes `/pw`; disabling the chosen one falls back with a reason row; trigger collision precedence is explicit. |
| 5 | **The rest of the built-ins.** `codehost` (GitHub family), `files` (paths engine), `snippets`, `capture`, `theme` move to plugins; `clipboard` and `appindex` stay host-implemented behind the same API. | Landed: bundled `github`, `neo`/`neof`, `snip`, `shot`/`rec`, `theme` plugins and capability ops; capture UI/TCC/OCR and `/shots`/`/ocr` stay kernel; conformance/integration tests cover each. |
| 6 | **CLI and MCP.** `palette` executable helper, socket server, `search`/`action`/`watch`/`plugins`, MCP server. | Landed: helper packaged at `Palette.app/Contents/Helpers/palette`, socket/CLI/MCP wired in `PaletteCore`/`PaletteApp`, `PaletteSocketTests`/`PaletteCLITests`/`PaletteMCPTests` green. |

The legacy `provider.toml` command shim remains for existing command providers;
`engine = "paths"` manifests are rejected with a migration diagnostic. There is
no data migration; frecency survives because item ids stay
`<plugin-id>:<item-id>`.

## 10. Non-goals for v1

- **WASM sandbox.** Plugins are child processes with the user's privileges. Say
  so in the install copy; do not pretend otherwise.
- **Remote plugins over the network.** No HTTP transport, no plugin server, no
  multi-machine search.
- **Plugin marketplace UI.** Discovery is a directory, a git URL and a README.
- **Signing and notarisation of plugins.** Ad-hoc signing already prevents a
  meaningful chain; content hashes and trust prompts stay on the roadmap.

## 11. Implementation notes (v3.0.0)

What shipped relative to the original RFC, and current known limits:

- **Manifest.** `plugin.toml` is the only plugin manifest format (no
  `plugin.json`/`manifest.yaml`). Triggers allow one or more per capability
  with optional `label`/`short_name`/`icon`; `priority` and `group_order` are
  top-level fields; `[env]` maps env names to granted `secret.<key>` values.
- **Capabilities.** `passwords`, `codehost`, `files`, `snippets`, `capture`,
  `theme` and (since 3.2.0) `command` are implemented by bundled Swift plugins;
  `clipboard` and `appindex` remain kernel providers behind the same API.
  Command plugins declare their own triggers in `plugin.toml`; `command` has
  no generic trigger and is not selectable in `[capabilities]`. Capture plugins only
  render rows and call `capture.begin`/`stop`/`list`/`open`; capture UI, TCC,
  display chooser, annotator, recording bars/boundary and OCR stay in the
  kernel, and `/shots` and `/ocr` remain kernel providers.
- **Host services.** `openPath`, `revealPath`, `pickFiles`, `pickDirectory`,
  `changed` notifications and the `capture` host service were added to the
  RFC's §3.3 table; `reload` also carries updated settings so plugins
  reconfigure without restart.
- **Clients.** `palette` is the `PaletteCLI` product packaged at
  `Palette.app/Contents/Helpers/palette`; the socket is 0600 in a 0700 state
  directory; socket actions resolve only host-cached rows and refuse executing
  actions; `palette plugins install` and `validate` and the `skills` commands
  run locally; every other client command requires the running app and exits 2
  otherwise. Bundled agent skills (`palette` and `palette-plugin`) ship in
  `Resources/Skills/` and are listed, located and installed (default
  `~/.agents/skills`) by `palette skills list|path|install`.
- **Settings.** Settings has 23 panes including Plugins (capability pickers,
  enable/disable toggles, live status, per-permission decision state with
  contextual Allow/Reset actions, diagnostics), Linkwarden and Scheduled
  scripts. Plugin settings schema defaults and kernel settings are sent to
  plugins, but Settings → Plugins does not yet render arbitrary plugin settings
  or edit secret values; secrets are written by plugins through the `secret`
  service and sealed in `plugins.db` with a `0600` key file beside it.
- **Authoring and install (3.2.0).** `palette plugins new --template command`
  scaffolds a Python command plugin; `plugins test --trigger <word>` selects a
  manifest trigger; `plugins install` accepts branch/tag/commit refs and
  `--rev`, records the resolved commit, and rejects escaping symlinks;
  `plugins link` symlinks a local development plugin; `plugins doctor` reports
  config, manifest, staging, socket and permission problems. The bundled
  `utils` plugin ships `uuid`, `hash`, `epoch`, `base64`, `jwt` and `url`.
- **Not yet.** Plugin signing/content hashes, a marketplace UI, remote
  transport, a WASM sandbox and a secret editor UI remain future work.
