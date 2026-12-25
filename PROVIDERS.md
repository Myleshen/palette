# Providers

A provider turns a query into rows and knows what to do when one is chosen.
There are two kinds:

1. **Plugins** (`~/.config/palette/plugins/<id>/plugin.toml`) — the v3 platform.
   Bundled first-party plugins under `Resources/Plugins/` implement
   `passwords`, `codehost`, `files`, `snippets`, `capture` and `theme`, and any
   third-party plugin can implement the same capabilities or declare its own
   triggers.
2. **Legacy command providers** — any executable speaking Palette's original
   newline-delimited JSON over stdin/stdout, discovered from
   `~/.config/palette/providers/<id>/provider.toml` and run through a
   translation shim in the plugin host.

The old `engine = "paths"` `provider.toml` format is rejected with a migration
diagnostic; use the bundled files plugins or a plugin instead. Bundled plugins
ship inside the app under `Resources/Plugins`; a user plugin with the same `id`
overrides the bundled one. For a copy-paste minimal plugin see README →
**Create a plugin**; the full third-party example is
[Resources/Examples/plugins/sh.1password](Resources/Examples/plugins/sh.1password/README.md),
and the bundled `palette-plugin` agent skill covers the same workflow.

## 1. Plugin manifest

`plugin.toml` is the only plugin manifest format and lives at the root of the
plugin directory. The directory name must equal `id`.

```toml
id = "sh.1password"            # required, [a-z0-9][a-z0-9._-]*, equals directory name
name = "1Password"             # display name
version = "1.0.0"              # semver
protocol = 1                   # only 1 is accepted

entry = ["./bin/onepassword-palette", "--stdio"]  # argv; first path is relative to the plugin directory, must be executable
capabilities = ["passwords"]   # one or more of passwords, codehost, clipboard, appindex, files, snippets, capture, theme, command (use ["command"] with manifest triggers for utilities)
permissions = ["clipboard", "notify", "secret.api_token"]
priority = 30                  # trigger tie-break, higher wins
group_order = 30               # rail group order for multi-trigger plugins

[[triggers]]
trigger = "pw"                 # bare word, invoked as /pw
capability = "passwords"
label = "1Password"
short_name = "1Password"
icon = "key.fill"

[env]
OP_SERVICE_ACCOUNT_TOKEN = "secret.api_token"  # only for a declared, granted secret.<key>

[requires]
platform = "macos>=14"
tool = ["op"]                  # optional tool requirement list

[settings]
type = "object"

[settings.properties.vault]
type = "string"
default = "Personal"
```

- `trigger` is appended to the shared `provider_prefix` from `config.toml`
  (default `/`), so `trigger = "pw"` is `/pw`. Changing the prefix character
  moves every provider at once.
- A plugin may declare **one or more triggers per capability** (Bitwarden
  declares five for `passwords`; GitHub declares seven for `codehost`). Triggers
  must be unique within a manifest and each must name a declared capability.
  Each capability's generic trigger (`pw`, `code`, `clip`, `apps`, `files`,
  `snip`, `cap`, `theme`) stays owned by the kernel. `command` plugins declare
  their own triggers and have no generic trigger; `command` is not selectable
  in `[capabilities]`, and claiming a trigger that another plugin uses follows
  the usual precedence (`prefer` > `priority` > smaller `id`) with a warning.
- `permissions` accepts `clipboard`, `notify`, `terminal`, `network`,
  `files.read`, `files.write` and `secret.<key>`; unknown capabilities,
  permissions or protocol versions fail validation. Unknown keys warn.
  `terminal` is required for a plugin's `openTerminal` host call and for its
  rows to expose `run` or `openPathWith` actions; without the declared and
  granted permission those actions are dropped. `requires` accepts `platform`,
  `tool` (resolved with the tool locator) and `plugin` (`id@range`).
- Validation runs on every manifest before anything starts. Errors are
  diagnostics and the plugin never runs; warnings still load.
  `palette plugins validate [path]` prints `error`/`warning` lines with the
  field path and exits non-zero on any error. `palette plugins new <id>
  [--name NAME] [--template python|swift|command] [--dir PARENT_DIR]
  [--force]` scaffolds a plugin directory with a valid manifest, executable
  `main.py` or Swift template wrapper and README; `--template command` creates
  a `command`-capability utility plugin. It validates the manifest, defaults to
  the plugins directory and never installs or launches the plugin.
  `palette plugins test <path> [--query TEXT] [--trigger TRIGGER] [--action
  ID] [--allow PERM]... [--timeout SECONDS]` runs the local handshake plus
  `search`/`invoke` harness, reports declared versus granted permissions,
  denies host service calls by default (`-32001`), uses a temporary
  `PALETTE_CONFIG_DIR` without touching `plugins.db`, real config or secrets,
  and bounds output and runtime. `palette plugins link <path> [--force]` and
  `palette plugins doctor` are local development/diagnostic commands.

`trigger` tie-breaking: an explicit `[plugins] prefer` keyed by trigger or
capability wins, then higher `priority`, then the lexicographically smaller
`id`. The loser stays installed and callable through its own triggers, and a
diagnostic names both. A provider with no trigger can only be reached through
plain, unprefixed search, so it needs an entry in `[providers] global`.

Plain search is an **allowlist**: only the providers in `[providers] global`
answer an unprefixed query, and `apps` always does whether or not it is listed.
It covers providers you cannot edit — bundled and third-party ones alike — and
can be set in `config.toml` or with the **Plain queries** checkbox in
Settings → Providers:

```toml
[providers]
global = [
  "calc", "search", "web", "win", "zj",
  "bookmark", "quicklink", "pins", "system", "timer", "awake", "cheat",
]
```

The list is authoritative: removing an id removes that provider from plain
search, and `global = []` leaves only `apps`. An unlisted provider is still
reachable through its `/trigger`. The default applies when the key is absent;
a 2.12.x list of just `system`, `timer`, `awake` is upgraded to the full
allowlist on load, and an unknown id logs a warning.

Plugin lifecycle, permissions, secrets and the wire protocol are described in
[ARCHITECTURE-PLUGINS.md](ARCHITECTURE-PLUGINS.md); see §6 for the CLI.

## 2. Files plugins (`neo`, `neof`)

The bundled `Resources/Plugins/neo/plugin.toml` (`/edit`, kind `any`) and
`Resources/Plugins/neof/plugin.toml` (`/editf`, kind `directories`) declare the
`files` capability with the `edit` and `editf` triggers, priority 60, and the
`files.read`, `files.write`, `terminal`, and `notify` permissions. `/neo`,
`/editor`, `/neof` and `/folders` remain aliases, and `/files` is the kernel's
generic `files` trigger (selection via `[capabilities] files = "neof"` or
`[plugins] prefer`).

The plugin has no external tool dependency. It walks each scope root with a
native POSIX enumerator (breadth-first, hidden/gitignore/scope rules applied
during the walk, directory symlinks never followed), ranks in-process, sends
large result sets in small chunks to stay under the wire frame cap, and keeps
the last snapshot in memory and in a SQLite file under the cache dir for 24 h.
A query returns the snapshot immediately while one background refresh runs;
FSEvents invalidates the snapshot after a debounced change and when it finishes
the plugin sends the `changed` notification so the launcher re-runs the visible
query. Below `max_entries` the walk stops and the default depth cap is
`max_depth` (12, per scope in `config.toml`); permission errors are skipped and
a timed-out walk keeps its partial results. A query with `freeform` offers
exact absolute/`~/…`/relative paths, and a trailing `/` browses a directory
breadth-first. Opening a row records a small persisted usage boost so recently
chosen files rank first among equal matches (and at the top of an empty query).
File and folder rows are selectable: Space toggles them and the plugin prepends
a batch action row (Copy Paths, Move to…, Copy to…, Move to Trash…) while
selection is non-empty. Row actions also expose Rename…, Duplicate, Move to…,
Copy to… and Move to Trash… through the plugin's `invoke` handler; mutations
validate absolute existing sources and existing destination folders, never
overwrite (collisions become ` copy`/numbered names), require confirmation for
Trash (via `FileManager.trashItem`), report every outcome with `notify`, and
invalidate the snapshot for the existing background refresh. Existing file rows
can also be dragged out to Finder or other apps.

Settings come from the kernel through `initialize`/`reload`:

- plugin manifest defaults: `kind`, `scope_name`, `open_with`, `secondary`,
  `max_results`, `max_entries`, `refresh_interval`, `freeform`
- kernel config: `[scopes.*]` (`roots`, `exclude`, `include`, `include_hidden`,
  `max_depth`, `respect_gitignore`), `editor_open_with`, `terminal_app`,
  `[indexing] home_consent`, `tools_path`, `cache_dir`, `home`

Scopes shape (shared with the kernel):

```toml
[scopes.projects]
roots = ["~/dev", "~/dot-files"]
exclude = [
  "**/node_modules/**", "**/.git/**", "**/.build/**",
  "**/target/**", "**/Library/**", "**/*.app/**",
]
include_hidden = false
max_depth = 12
respect_gitignore = false
```

Glob rules are gitignore-style: a bare name matches any path segment, a pattern
containing `/` is anchored at the root, a trailing `/` means directories only,
and `!` re-includes. Roots are an allow list: nothing outside them is searched.
Whole-home indexing waits for `[indexing] home_consent = true`.

## 3. Legacy command providers (`provider.toml`)

Legacy command providers keep working through a translation shim in the plugin
host. Their manifest is `provider.toml` with a non-empty `command`:

```toml
id = "hello"
name = "Hello Provider"
trigger = "hello"
command = ["python3", "main.py"]  # argv, no shell
timeout_ms = 2000
idle_timeout_s = 120
priority = 1
keywords = ["example", "external", "python"]
```

An `engine = "paths"` manifest is rejected with a migration diagnostic pointing
at the bundled `neo`/`neof` files plugins. Legacy manifests have no plugin
permissions or keyed secrets; migrate to a `plugin.toml` plugin to get consent,
secrets and capability operations.

### 3.1 Lifecycle

- Started lazily on the first query routed to it.
- Kept alive while idle, then terminated after `idle_timeout_s`.
- One query in flight at a time; a new query cancels the previous one.
- Restarted with backoff (1 s, 2 s, 5 s, 30 s) after a crash.
- Killed (with its process group) on timeout.
- stderr is captured to the Palette log with the provider id.

No shell is involved: `command` is an argv array. Use `["/bin/sh", "-lc", "..."]`
if you really want shell semantics.

### 3.2 Framing

One JSON object per line, UTF-8, no pretty-printing. Lines may arrive in any
order, but a response must reference a request `id`.

Host → provider:

```json
{"type":"init","api_version":1,"config":{}}
{"type":"query","id":"q7","text":"some","terms":["some"],"limit":20,"trigger":"neo"}
{"type":"cancel","id":"q7"}
{"type":"activate","id":"a3","item_id":"item-1","action_id":"open"}
{"type":"shutdown"}
```

Provider → host:

```json
{"type":"results","id":"q7","items":[...]}
{"type":"done","id":"q7"}
{"type":"error","id":"q7","message":"..."}
{"type":"prompt_result","id":"p1","value":"..."}
```

`results` may be sent multiple times to stream. `done` ends the query. An
`error` is shown as a diagnostic row but does not kill the provider.

### 3.3 Items

```json
{
  "id": "item-1",
  "title": "deploy.sh",
  "subtitle": "~/dev/infra/deploy.sh",
  "icon": {"type": "file", "value": "/Users/me/dev/infra/deploy.sh"},
  "badge": "script",
  "group": "Scripts",
  "accent": "#89b4fa",
  "score": 1.0,
  "actions": [
    {"id": "open", "title": "Open", "kind": "open_path", "value": "/Users/me/dev/infra/deploy.sh"},
    {"id": "run", "title": "Run", "kind": "run", "value": ["/bin/sh", "/Users/me/dev/infra/deploy.sh"]},
    {"id": "copy", "title": "Copy path", "kind": "copy_text", "value": "/Users/me/dev/infra/deploy.sh"}
  ]
}
```

- `id` must be stable for the same item; frecency is keyed on
  `<provider-id>:<item-id>`.
- `score` is an optional hint, added to the host's match score.
- `icon` types: `symbol` (SF Symbol name), `file` (path), `url`, `base64`
  (PNG). Omit it to use the manifest icon.
- The first action is the primary action (`⏎`); the second is the secondary
  (`⌘⏎`); the rest appear in the action list (`⌘K`).
- `group` renders a section header whenever the visible rows contain more than
  one distinct group; consecutive rows in the same group share one header.

### 3.4 Actions

| `kind` | `value` | Behavior |
|---|---|---|
| `open_path` | string | open with the default app |
| `open_path_with` | `{"path": "...", "app": "..."}` | open a path with an app |
| `open_url` | string | open in the default browser |
| `reveal` | string | reveal in Finder |
| `copy_text` | string | write to the clipboard; optional `concealed`, `clear_after_ms` |
| `paste_text` | string | copy, hide, and paste into the previous app |
| `run` | array of strings | run argv detached |
| `custom` | any JSON | sent back to the provider via `activate` |

Declarative actions mean most providers never need to implement side effects.
For plugin rows, `run` and `openPathWith` are executing actions: they survive
only when the plugin declared and was granted `terminal` for that version.

### 3.5 Host requests

Providers may ask the host for input or feedback at any time:

```json
{"type":"prompt","id":"p1","kind":"secure_text","title":"Unlock Bitwarden","placeholder":"Master password"}
{"type":"prompt","id":"p2","kind":"confirm","title":"Delete this item?"}
{"type":"notify","level":"info","message":"Synced 42 items"}
{"type":"copy","text":"secret","concealed":true,"clear_after_ms":30000}
```

`kind` is `text`, `secure_text`, or `confirm`. The host replies with
`prompt_result` and a string value (`"true"`/`"false"` for confirm). Prompts are
modal to the launcher, not the system.

`notify` shows a transient footer message. `copy` is a convenience for actions
that produce a value after activation.

### 3.6 Example

```python
#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

send({"type": "init", "api_version": 1, "config": {}})

for line in sys.stdin:
    msg = json.loads(line)
    if msg["type"] == "query":
        q = msg["text"].lower()
        items = [
            {
                "id": "hello",
                "title": "Hello, " + (msg["text"] or "world"),
                "subtitle": "from an external provider",
                "icon": {"type": "symbol", "value": "hand.wave"},
                "actions": [
                    {"id": "copy", "title": "Copy", "kind": "copy_text",
                     "value": "Hello, " + (msg["text"] or "world")}
                ],
            }
        ] if q in "hello" or not q else []
        send({"type": "results", "id": msg["id"], "items": items})
        send({"type": "done", "id": msg["id"]})
    elif msg["type"] == "activate":
        send({"type": "notify", "level": "info", "message": "Activated"})
    elif msg["type"] == "shutdown":
        break
```

Run it with `chmod +x` and point a manifest at it. The full example lives in
`Resources/Examples/hello/`.

### 3.7 Installing

Drop a directory into `~/.config/palette/providers/` and press `⌘R`. No install
step, no signature, no sandbox. Legacy providers have no manifest permission
gate and run with your privileges; only install providers you trust. Migrate to
`plugin.toml` for permission consent, keyed secrets and capability methods.

## 4. Bundled providers

The preview pane is only offered for a curated set — `clip`, `snip`, `recent`,
`neo`, `neof`, `proj`, `shots`, `cheat`, and `atlas` — while one of them is the
bound prefix, and only while the selected row has preview content. Other
providers fill the list but never widen the panel.

Built-in providers may flag individual rows as selectable (`selectable: true`
on the row payload). The launcher draws a checkbox only on those rows; Space in
list focus or a click on the checkbox toggles them without activating the row,
and the provider receives the selected row ids on refresh. External providers
do not expose this flag yet.

The rail shows **Everything** and **Apps** first, then one row per provider
group, then one row per ungrouped provider. Bundled families that answer one
trigger stem share a group: Bitwarden (`bw`, `bwu`, `bwt`, `bwn`, `bwo`) and
GitHub (`gh`, `ghr`, `ghp`, `ghi`, `gha`, `ghn`, `ghb`) and Linkwarden (`lw`, `lwc`,
`lwt`). Selecting a group opens its
first member and shows the others as a secondary strip; every trigger still
works on its own when typed. **Apps** is the one rail row that opens a provider
without a prefix, and plain text keeps filtering it until another scope is
chosen. Bundled groups come from `plugin.toml` (`group_order`); legacy
`provider.toml` providers appear as their own rows.

| ID | Trigger | Backend | Notes |
|---|---|---|---|
| `apps` | — | kernel | applications, always searched for plain queries; the **Apps** rail row opens it without a prefix; `/apps` generic `appindex` trigger |
| `calc` | `calc` | native | arithmetic, units, currency, time zones, dates, bases, CSS and colour; unprefixed by default |
| `pins` | — | native | pinned items, in the default allowlist |
| `neo` | `edit` | plugin (`neo`) | files plugin: files and folders across home, freeform, opens in the configured editor (`/neo` alias, generic `/files`) |
| `neof` | `editf` | plugin (`neof`) | files plugin: folders only (`/neof` alias, selectable for `/files`) |
| `zj` | `zj` | native | in the default allowlist; running sessions appear unprefixed, create rows only under `/zj` |
| `search` | — | native | web-search rows for configured engines by default; `!keyword` bangs when an engine has one, and per-engine `app_mode` opens that bang in a web app |
| `bw` | `bw` | plugin (`bitwarden`) | Bitwarden passwords (also generic `/pw` by default) |
| `bwu` | `bwu` | plugin (`bitwarden`) | Bitwarden usernames |
| `bwt` | `bwt` | plugin (`bitwarden`) | Bitwarden TOTP codes |
| `bwn` | `bwn` | plugin (`bitwarden`) | Bitwarden notes |
| `bwo` | `bwo` | plugin (`bitwarden`) | Bitwarden URLs |
| `lw` | `lw` | native | Linkwarden bookmarks: up to 500 newest, server text search, full CRUD, pin/archive; token saved in Settings → Linkwarden or `LINKWARDEN_TOKEN`, server from `[linkwarden] base_url` or `LINKWARDEN_URL` |
| `lwc` | `lwc` | native | Linkwarden collections: CRUD, search by collection name and filter bookmarks locally |
| `lwt` | `lwt` | native | Linkwarden tags: CRUD, search by tag name and filter bookmarks locally |
| `clip` | `clip` | kernel | clipboard history: text, images, Finder files; grouped and previewable; image rows copy text with on-device OCR and open detected http(s) links; `/clip` stays the `clipboard` generic trigger |
| `ocr` | `ocr` | native | on-device Vision text and QR/barcode reading of the clipboard image (or last screenshot); optional path argument; rows copy the text, open validated links, or search the web; stays in the kernel |
| `port` | `port` | native | listening TCP ports with full command line, executable path, process/user/cwd, confirmed kill |
| `cmd` | `cmd` | native | manifest commands from commands.toml |
| `proj` | `proj` | native | devx projects/worktrees, `~/dev` fallback; empty query adds **Clone a repository…** and **New project…** |
| `git` | `git` | native | repository status and safe Git actions |
| `github` | `gh` | plugin (`github`) | current repo, an explicit `owner/repo`, or the account's open PRs and repo issues through `gh` (also generic `/code` by default) |
| `ghr` | `ghr` | plugin (`github`) | the account's repositories: open, clone into a devx root, copy slug |
| `ghp` | `ghp` | plugin (`github`) | open PRs authored by you and awaiting your review; check out locally when a clone exists |
| `ghi` | `ghi` | plugin (`github`) | open issues assigned to you |
| `gha` | `gha` | plugin (`github`) | workflow runs for the current repo or `owner/repo`: view log, re-run failed jobs, cancel |
| `ghn` | `ghn` | plugin (`github`) | notification inbox: open, mark done |
| `ghb` | `ghb` | plugin (`github`) | local and cached origin branches via `devx branches`: checkout, fetch origin, create devx worktree, copy branch name, open on GitHub |
| `term` | `term` | native | embedded SwiftTerm login shell |
| `awake` | `awake` | native | keep-awake durations and lid-closed clamshell guard |
| `scratch` | `scratch` | native | named, searchable scratch notes and in-panel editor |
| `recent` | `recent` | native | recently opened projects and files |
| `snip` | `snip` | plugin (`snip`) | snippets from snippets.toml with safe placeholder expansion; generic `/snip` trigger |
| `web` | `web` | native | web apps with optional in-app global shortcuts, in the default allowlist |
| `cron` | `cron` | native | unattended scheduled scripts from `~/.config/palette/cron.toml`: list/filter, add via prompts, run now, view last output, enable/disable, delete; runs are also managed in Settings → Scheduled scripts |
| `bookmark` | `bookmark` | native | bookmarks from `bookmarks.toml`, opened in a normal browser window, in the default allowlist |
| `quicklink` | `ql` | native | URL templates with arguments from `quicklinks.toml`: `/ql` lists, `/ql <keyword> <args>` resolves, keyword matches also join plain queries; only http/https/mailto, in the default allowlist |
| `selection` | `selection` | native | actions for the last captured selection: web search, open URL, copy/paste, Ask, clipboard transforms, and Finder files (open, reveal, copy path/files); captured by the `selection` hotkey binding |
| `emoji` | `emoji` | native | full Unicode emoji catalog with name search; persisted recents/frequency rank first |
| `cheat` | `cheat` | native | cheatsheet folders from Settings → Cheatsheets, one level deep, QuickLook preview; in the default allowlist (plain queries) |
| `atlas` | `atlas` | native | artifacts and docs from `~/.config/atlas/state.json`, inbox first with a review badge and document preview; `/atlas review [filter]` lists the inbox with Space-toggled checkboxes, a confirmed **Review N selected** batch (`atlas review <paths...>`) and **Mark all M reviewed** (`atlas review --all`); add it to the allowlist for plain queries |
| `ssh` | `ssh` | native | hosts from `~/.ssh/config`; connect in the embedded terminal, one session per host that reattaches on re-run |
| `shot` | `shot` | plugin (`shot`) | screenshot rows and actions (screen, region, window, annotate, last-screenshot OCR); UI, TCC, display chooser, annotator and OCR stay in the kernel |
| `shots` | `shots` | native | capture directory browser (screenshots and recordings, async previews); stays in the kernel |
| `rec` | `rec` | plugin (`rec`) | recording start/stop rows; options bar, region selector, control bar and boundary stay in the kernel |
| `system` | `sys` | native | sleep, lock, log out, screen saver, volume, mute, dark/light/toggle appearance, Wi-Fi on/off, eject removable volumes, empty trash, reload, quit; confirmations for destructive rows |
| `ps` | `ps` | native | running processes by name, PID or arguments; confirmed SIGTERM/SIGKILL with protections for PID ≤ 1, Palette and its parent |
| `dict` | `dict` | native | system dictionary definitions via Dictionary Services; copy definition or word |
| `now` | `now` | native | current Music or Spotify track (also `/music`); play/pause, next, previous; only scripts running players |
| `contact` | `contact` | native | contacts by name, email or phone (also `/contacts`); email, copy email/phone/name; Contacts permission requested on first use |
| `cal` | `cal` | native | upcoming calendar events for the next 14 days (also `/calendar`); copy details/title, open link, open Calendar |
| `rem` | `rem` | native | incomplete reminders, soonest due first (also `/reminders`); copy details/title, open Reminders |
| `menu` | `menu` | native | frontmost app's menu bar commands via Accessibility, 3 s cache; AXPress on selection; requires Accessibility permission |
| `theme` | `theme` | plugin (`theme`) | live theme switching; generic `/theme` trigger; apply action stays kernel-owned (`theme.apply`) |

The GitHub family ships as the bundled `github` plugin
(`Resources/Plugins/github/plugin.toml`) declaring the `codehost` capability
with triggers `gh`, `ghp`, `ghi`, `gha`, `ghn`, `ghr` and `ghb`, and rail group
order 10. `/code` is the generic `codehost` trigger and resolves to the selected
`codehost` plugin (GitHub by default). The `shot` and `rec` plugins both declare
`capture` with priority 47, so `/cap` selects `rec` by the id tie-break unless
`[capabilities] capture = "shot"` or `[plugins.prefer] cap = "shot"` picks the
screenshot plugin.

`/cron` reads `~/.config/palette/cron.toml`, a list of `[[scripts]]` entries
with `id`, `name`, `command`, `schedule` (5-field cron), absolute `shell`, `cwd`,
`keep` (default 5) and `enabled`. Palette runs an in-app scheduler while it is
open, coalesces missed runs after sleep or relaunch to one per script, never
overlaps the same script, captures stdout+stderr (last 256 KB) into SQLite, and
notifies on both success and failure.

A provider that cannot answer yet returns a row instead of an empty list. The
GitHub family uses the badge to say which kind it is: `SETUP` for a missing
`gh`, a failed auth check, or `/gha` outside a checkout with no `owner/repo`
(**Pick a repository**); `SCOPE` when the token lacks the `notifications` scope
(the action runs `gh auth refresh -s notifications` in the panel); and `EMPTY`
when `/ghn` finds no notifications in the inbox. The `/gh` setup row carries a
**Run gh auth login** action. The `/ghb` provider needs `devx` and `git` instead
of `gh`: it shows **SETUP** rows for a missing `devx`, a directory outside Git, or
a failed `devx branches` call, and lists registered devx projects when it is not
inside a repository.

## 5. Conformance checklists

A legacy command provider is correct when:

- [ ] It starts and answers `init` without blocking.
- [ ] It emits `results` then `done` for every `query`, even when empty.
- [ ] It handles `cancel` by stopping work for that id.
- [ ] It never blocks reading stdin while waiting on slow I/O.
- [ ] It emits one JSON object per line and flushes after each.
- [ ] It returns within `timeout_ms` or streams partial results.
- [ ] Item `id`s are stable across identical queries.
- [ ] It exits cleanly on `shutdown`.

A v3 plugin is correct when:

- [ ] `palette plugins validate <dir>` reports no errors (`plugin.toml`, id
      matches directory, protocol 1, declared capability/triggers/permissions,
      executable entry).
- [ ] Its `initialize` declaration matches the manifest, and it respects the
      host's grant list and uses `secret` for secrets (never argv or stdout).
- [ ] It streams `search` notifications with final `partial: false`, answers
      `invoke` with `{ok, message?}`, implements its capability operations and
      exits cleanly on shutdown.
- [ ] Its rows use stable ids and declarative actions where possible, with any
      kernel UI (capture, theme apply) left to host actions.

## 6. Plugins and the Palette CLI (v3)

Plugins live under `$XDG_CONFIG_HOME/palette/plugins/<id>/`
(`~/.config/palette/plugins/<id>/`) with a `plugin.toml` at the directory root
and speak newline-delimited JSON-RPC 2.0; see
[ARCHITECTURE-PLUGINS.md](ARCHITECTURE-PLUGINS.md) for the protocol, host
services, permission list and capability operations. A user plugin overrides a
bundled plugin with the same `id`. `$XDG_CONFIG_HOME`, `XDG_STATE_HOME`,
`PALETTE_HOME`, `PALETTE_CONFIG_DIR` and `PALETTE_STATE_DIR` resolve the
directories the same way in app and CLI.

### Bundled plugins

| ID | Capability | Triggers | Manifest / executable | Notes |
|---|---|---|---|---|
| `bitwarden` | `passwords` | `bw`, `bwu`, `bwt`, `bwn`, `bwo` | `Resources/Plugins/bitwarden/plugin.toml` · `bitwarden-plugin` | permissions `clipboard`, `notify`, `terminal`, `network`; priority 34 |
| `github` | `codehost` | `gh`, `ghp`, `ghi`, `gha`, `ghn`, `ghr`, `ghb` | `Resources/Plugins/github/plugin.toml` · `github-plugin` | permissions `terminal`, `notify`, `network`, `files.read`; priority 44 |
| `neo` | `files` | `edit` | `Resources/Plugins/neo/plugin.toml` · `files-plugin` | kind `any`, priority 60 |
| `neof` | `files` | `editf` | `Resources/Plugins/neof/plugin.toml` · `files-plugin` | kind `directories`, priority 60 |
| `snip` | `snippets` | `snip` | `Resources/Plugins/snip/plugin.toml` · `snippets-plugin` | permissions `clipboard`, `notify`, `files.read`, `files.write`; priority 59 |
| `theme` | `theme` | `theme` | `Resources/Plugins/theme/plugin.toml` · `theme-plugin` | permission `files.read`; priority 5 |
| `shot` | `capture` | `shot` | `Resources/Plugins/shot/plugin.toml` · `capture-plugin` | permissions `files.read`, `notify`; priority 47 |
| `rec` | `capture` | `rec` | `Resources/Plugins/rec/plugin.toml` · `capture-plugin` | permissions `files.read`, `notify`; priority 47 |
| `utils` | `command` | `uuid`, `hash`, `epoch`, `base64`, `jwt`, `url` | `Resources/Plugins/utils/plugin.toml` · `utils-plugin` | no permissions; priority 52 |
| `browser` | `command` | `tabs`, `history`, `books`, `bmarks` | `Resources/Plugins/browser/plugin.toml` · `browser-plugin` | no manifest permissions; Safari/Chromium-family tabs use macOS Automation for running browsers (Safari, Chrome, Chromium, Brave, Edge, Arc, Helium), Firefox-family tabs come from sessionstore (Firefox, Zen, LibreWolf, Waterfox, Floorp), history/bookmarks read Chromium profiles, Safari and Gecko `places.sqlite` read-only (Safari and Gecko DBs need Full Disk Access if blocked); priority 50 |
| `pdf` | `command` | `pdf` | `Resources/Plugins/pdf/plugin.toml` · `pdf-plugin` | permissions `notify`, `files.read`, `files.write`; priority 54 |
| `image` | `command` | `image` | `Resources/Plugins/image/plugin.toml` · `image-plugin` | permissions `notify`, `files.read`, `files.write`; priority 54 |
| `archive` | `command` | `zip` | `Resources/Plugins/archive/plugin.toml` · `archive-plugin` | permissions `notify`, `files.read`, `files.write`; priority 54 |
| `checksum` | `command` | `checksum` | `Resources/Plugins/checksum/plugin.toml` · `checksum-plugin` | permissions `clipboard`, `notify`, `files.read`; priority 54 |
| `dedupe` | `command` | `dupes` | `Resources/Plugins/dedupe/plugin.toml` · `dedupe-plugin` | permissions `notify`, `files.read`, `files.write`; priority 54 |
| `batch-rename` | `command` | `rename` | `Resources/Plugins/batch-rename/plugin.toml` · `batch-rename-plugin` | permissions `notify`, `files.read`, `files.write`; priority 54 |

### File-tool command plugins (3.3.0)

Six domain-focused command plugins cover local file work without touching the
`neo`/`neof` files plugins. Every workflow starts from the host's native
picker (`pickFiles` / `pickDirectory`, bridged to `NSOpenPanel`; both need no
permission because the user chooses the paths), asks for any parameters with
host text prompts, writes beside the source through a temp file + rename with
collision-safe names (`name 2.ext`, `folder 2`), then notifies with the output
path and reveals it. Passwords use `secure_text` and never appear in
notifications, logs or argv. Errors (locked or corrupt PDFs, wrong passwords,
bad ranges, unreadable images, invalid archives, bad quality values) come back
as a visible error notification and a failed invoke result.

- **`pdf` (`/pdf`, `pdf-plugin`, PDFKit + CoreGraphics + ImageIO)** — rows:
  *PDF Page Count* (`<name>` page count shown in the result, no files written), *Split PDF* (all pages → `<name>-pages/page-N.pdf`, or ranges like `1-3,5` →
  `<name>-pages-1-3.pdf`, `<name>-page-5.pdf`), *Extract Pages*
  (`<name>-extracted.pdf`), *Merge PDFs* (multi-select, natural filename order,
  `<first>-merged.pdf`), *Add Password* (`secure_text` twice, PDFKit encryption,
  `<name>-protected.pdf`), *Remove Password* (`secure_text`, unlocked and written as a fresh unencrypted PDF so
  `<name>-unlocked.pdf` keeps annotations, forms, links and metadata; falls back to
  a CoreGraphics redraw only when the fresh copy cannot be verified), *Images to PDF* (PNG/JPEG/HEIC/TIFF/BMP/WebP,
  natural filename order, one page per image at its pixel size,
  `<first>-images.pdf`), *Rotate Pages* (90/180/270, optional range,
  `<name>-rotated.pdf`), *Delete Pages* (range, never all pages,
  `<name>-trimmed.pdf`), *Extract Text* (`<name>.txt`) and *Compress PDF*.
  Compress tries PDFKit image optimization and, when no page has annotations,
  the system `Reduce File Size` Quartz filter unless any page has annotations or
  the document has outlines; a candidate must open unlocked, keep the page count,
  selectable text, per-page annotation counts and outline items, and only a smaller
  copy is written as `<name>-compressed.pdf`. Otherwise the original stays
  untouched and the message reports the best attempt honestly.
- **`image` (`/image`, `image-plugin`, ImageIO + CoreGraphics)** — rows:
  *Convert Image* (PNG/JPEG/HEIC/TIFF, default JPEG, quality 1–100 default 85
  for lossy formats), *Resize Image* (downscale longest side to a pixel limit,
  aspect preserved; an image that already fits is rejected) and *Compress
  Image* (re-encode as JPEG/HEIC with chosen quality; only writes
  `<name>-compressed.ext` when smaller, otherwise reports honestly). EXIF
  orientation is applied; lossless formats skip the quality prompt.
- **`archive` (`/zip`, `archive-plugin`, `/usr/bin/ditto` + `/usr/bin/unzip`)**
  — rows: *Zip File* (`<name>.zip`), *Zip Folder* (`<folder>.zip`, contents at
  the archive root so unzip restores the layout) and *Unzip Archive*
  (`<archive>.zip` → `<archive>/` folder). Extraction lists entries with
  `unzip -Z1` and rejects absolute paths, `..` components and NUL bytes before
  `ditto -x -k` runs, then rejects any extracted symlink that points outside
  the destination; the extraction temp folder is removed on failure.
- **`checksum` (`/checksum`, `checksum-plugin`, CryptoKit)** — row: *File
  Checksums*. Streams the file once in 1 MiB chunks through SHA-256, SHA-1 and
  MD5, copies SHA-256 to the clipboard, and notifies with all three digests
  and the size. No files are written.
- **`dedupe` (`/dupes`, `dedupe-plugin`)** — row: *Find Duplicate Files*.
  Picks a folder, asks `recursive` (default) or `top-level`, skips hidden
  entries and symlinks, pregroups by size, confirms with SHA-256, writes a
  report to `$PALETTE_STATE_DIR/filetools/dedupe/duplicates-<UTC stamp>.txt`,
  notifies groups/files/wasted bytes and reveals the report. Empty results
  message without writing a report. Nothing is deleted.
- **`batch-rename` (`/rename`, `batch-rename-plugin`)** — row: *Batch Rename
  Files*. Picks a folder, asks the mode (`prefix`, `suffix`, `replace` or
  `number`), shows a confirm dialog with the count and up to 12
  `old → new` previews, then renames only the folder's visible regular files
  in natural filename order (hidden entries, folders and symlinks are
  skipped). Colliding names get ` 2`, ` 3`, … against every existing entry so
  nothing is overwritten; numbering pads to at least two digits; failed
  renames stop and roll back earlier renames in the batch.

`browser` is the command-capability plugin for browser data. `/tabs` reads open
tabs from running Safari and Chromium-family browsers through AppleScript, and
reads Firefox-family sessions (Firefox, Zen, LibreWolf, Waterfox, Floorp) from
`sessionstore-backups` (`mozLz4` or plain JSON) without AppleScript; it never
launches or activates a browser. `/history` reads Chromium `History` SQLite
databases, Safari `History.db` and Gecko `places.sqlite` newest-first with a
bounded row count; `/books` and `/bmarks` read Chromium `Bookmarks` JSON, Safari
`Bookmarks.plist` and Gecko `places.sqlite` with folder paths in the subtitle.
Locked history and places databases are copied to a temporary directory before
reading; browser files are never written. Gecko profile discovery is
case-tolerant under `~/Library/Application Support` and honours `profiles.ini`.
Failures and Automation/Full Disk Access denials appear as visible error rows
telling you where to grant access in System Settings → Privacy & Security.

`clipboard` (`/clip`) and `appindex` (`/apps`) remain kernel-implemented and
have no bundled plugin; `/shots` and `/ocr` also stay kernel providers. Capture
plugins only render rows and call the capture host service (`capture.begin`,
`capture.stop`, `capture.list`, `capture.open`); Screen Recording permission,
display choice, annotator, recording options/control bar/boundary and OCR stay
in the kernel.

### Installing and managing

Copy a plugin directory into `~/.config/palette/plugins/` so the directory name
equals its `id`, install from git with the CLI, or scaffold a new plugin locally
with `palette plugins new <id> [--name NAME] [--template python|swift] [--dir
PARENT_DIR] [--force]` (validates the manifest and never installs or launches
it). Use `palette plugins test <path> [--query TEXT] [--action ID] [--allow
PERM]... [--timeout SECONDS]` for a local handshake/search/invoke check with
isolated temporary config and default-denied host calls (`-32001`). The app
watches the plugins directory, reloads manifests, and asks for declared
permissions on first use
(Allow / Allow once / Deny, stored per plugin version). Settings → Plugins
shows capability pickers, live plugin status (**on demand**, **ready**,
**disabled**, or a reason when degraded/invalid), enable/disable toggles, each
declared permission with its current state, Allow/Reset buttons only when
there is something to change, and lifecycle diagnostics; pickers write
`[capabilities]`, toggles write `[plugins] disabled`, and `[plugins.prefer]` /
`[plugins.pin]` remain config-file controls. Secrets are read/written by the
plugin through the host `secret` service behind `secret.<key>` grants and
stored AES-GCM sealed in `$XDG_STATE_HOME/palette/plugins.db` (0600), with the
random 32-byte key in `plugins.db.key` (0600); legacy plaintext rows are sealed
in place when read. Clipboard history ignores copies from 1Password, Bitwarden
desktop, Apple Passwords and Keychain Access by default (`[clipboard]
ignored_apps` replaces the list).

### Palette CLI, Unix socket and MCP

The headless `palette` helper is built from the `PaletteCLI` SwiftPM product
and packaged inside the app at `Palette.app/Contents/Helpers/palette`. It talks
to the running app over `$XDG_STATE_HOME/palette/palette.sock` (default
`~/.local/state/palette/palette.sock`; socket mode 0600 in a 0700 directory;
stale sockets are cleaned up and a second server instance is refused):

```sh
Palette.app/Contents/Helpers/palette search "github pr" [--json] [--limit 20] [--trigger ghp]
Palette.app/Contents/Helpers/palette action "gh:pr:1842" [--action open]
Palette.app/Contents/Helpers/palette watch "github pr"   # search updates as JSON lines
Palette.app/Contents/Helpers/palette plugins list
Palette.app/Contents/Helpers/palette plugins validate [path]  # runs locally, no app needed
Palette.app/Contents/Helpers/palette plugins enable <id>
Palette.app/Contents/Helpers/palette plugins disable <id>
Palette.app/Contents/Helpers/palette plugins install git+<url> [--ref <branch|tag|commit>] [--force]  # local
Palette.app/Contents/Helpers/palette plugins new <id> [--name NAME] [--template python|swift|command] [--dir PARENT_DIR] [--force]  # local
Palette.app/Contents/Helpers/palette plugins test <path> [--query TEXT] [--trigger TRIGGER] [--action ID] [--allow PERM]... [--timeout SECONDS]  # local
Palette.app/Contents/Helpers/palette plugins link <path> [--force]  # local
Palette.app/Contents/Helpers/palette plugins doctor  # local
Palette.app/Contents/Helpers/palette snippets list [--json]
Palette.app/Contents/Helpers/palette snippets get <id>
Palette.app/Contents/Helpers/palette snippets save [--id ID] --title TITLE (--text TEXT | --text-file PATH) [--keywords CSV] [--language LANG] [--json]
Palette.app/Contents/Helpers/palette snippets delete <id>
Palette.app/Contents/Helpers/palette bookmarks list
Palette.app/Contents/Helpers/palette bookmarks add <name> <url> [--browser B] [--keywords CSV]
Palette.app/Contents/Helpers/palette bookmarks remove <url>
Palette.app/Contents/Helpers/palette webapps list
Palette.app/Contents/Helpers/palette webapps add <url> [--name NAME] [--shortcut SHORTCUT]
Palette.app/Contents/Helpers/palette webapps remove <id>
Palette.app/Contents/Helpers/palette cron list | run <id> | enable <id> | disable <id> | remove <id>
Palette.app/Contents/Helpers/palette agent list [--json]
Palette.app/Contents/Helpers/palette agent allow|deny|revoke <capability>...
Palette.app/Contents/Helpers/palette agent audit [--limit N] [--json]
Palette.app/Contents/Helpers/palette skills list
Palette.app/Contents/Helpers/palette skills path
Palette.app/Contents/Helpers/palette skills install <name>... [--dir <dir>] [--force]
Palette.app/Contents/Helpers/palette mcp                  # MCP server on stdio
```

`--trigger` binds the search to a provider trigger; `--json` prints the
`{items, parsed}` result as one JSON line and the default prints one readable
row per line. `action` accepts a stable item id or a row object; a row object
resolves only against rows in the host cache or panel, caller-supplied actions
are ignored, and executing actions (`run`, or `openPathWith` with `create`) are
refused over the socket. `palette watch` prints each `search` notification as a
JSON line (`partial: true` rows followed by `partial: false`) until the final
update or Ctrl-C, which sends the `cancel` notification.

`palette plugins validate`, `palette plugins install`, `palette plugins new`,
`palette plugins test`, `palette plugins link`, `palette plugins doctor` and
the `skills` commands run locally without the app.
`palette plugins new` scaffolds a plugin directory (defaulting to the plugins
directory, `--dir PARENT_DIR` to choose the parent) with a valid `plugin.toml`,
executable `main.py` or Swift template wrapper and README, validates the
manifest, refuses an existing directory unless `--force` is passed, and never
installs or launches the plugin. `palette plugins test` validates the manifest,
runs the handshake plus search/invoke, reports declared versus granted
permissions, denies host service calls by default (`-32001`), uses a temporary
`PALETTE_CONFIG_DIR` without touching `plugins.db`, real config or secrets, and
bounds output and runtime. `palette plugins install` clones
`git+<url>` (for example
`git+https://host/plugin.git`, or `git+file:///path/to/repo` for a local repo)
into a temp directory, requires `plugin.toml` at the repo root, validates it
with the same rules as `validate` (id equals the plugin directory name,
protocol 1, declared capabilities, executable entry), and atomically moves the
tree to `plugins/<id>/`. `--ref`/`--rev` accepts a branch, tag or commit hash;
symlinks that escape the plugin directory are rejected. Executable bits are
preserved and `.git` is not copied. The resolved commit is printed and stored
in `$XDG_STATE_HOME/palette/plugin-installs.json` (0600). An existing plugin
id is refused unless `--force` replaces it safely; any failure (including a
bad new manifest) cleans staging and leaves the existing install untouched.
The plugin is not launched; the running app discovers it on its next refresh.
The `git+` URL is passed as a separate argv entry to `git clone` (no shell
interpolation).
`palette plugins link <path> [--force]` validates a local plugin directory and
atomically symlinks it to `plugins/<id>/` for development. `palette plugins
doctor` reports offline diagnostics for config, manifests, links, stale
staging entries, trigger collisions, `plugins.db`/key permissions, the socket
and install metadata.

If the app is not running, socket commands exit 2 with `Palette is not running`
and never auto-launch the GUI. `palette plugins validate`, `palette plugins
install`, `palette plugins new`, `palette plugins test` and the `skills`
commands run locally without the app. `palette plugins list` reads the live
host's installed plugins, status, triggers, permissions and diagnostics;
`enable`/`disable` mutate `[plugins] disabled` in config and take effect
without restarting. The `snippets`, `bookmarks`, `webapps` and `cron` commands
edit `snippets.toml`, `bookmarks.toml`, web apps in SQLite and `cron.toml`
through the running app, and each command prints its `--json` option in usage.

`palette agent list [--json]`, `palette agent allow|deny|revoke <capability>...`
and `palette agent audit [--limit N] [--json]` manage the local agent
operations policy for capabilities `snippets.read/write`,
`bookmarks.read/write`, `webapps.read/write`, `cron.read/write` and `cron.run`.
Read-only capabilities are allowed by default; mutating and run capabilities
require explicit approval (Allow Once / Always Allow / Deny / Always Deny) in
the app unless granted locally with `palette agent allow <capability>`. `deny`
forces denial and `revoke` clears a grant or deny. Policy and audit files live
under the Palette state directory as `agent-policy.json` and
`agent-audit.jsonl` (0600 in a 0700 directory; the audit rotates at 1 MiB to
`.1`). Every tool call is audited with the self-reported client label and
version (an audit label, not identity), method, capability, decision, outcome
and target or error; denied calls return JSON-RPC `-32001`, and approval
prompts show the client label and a warning. Policy mutation is local CLI only
and is never exposed over the socket or MCP, preventing self-escalation.

`palette mcp` serves MCP on stdio; its tools `palette_search`, `palette_action`,
`palette_clipboard` and `palette_theme` map directly onto the socket methods
`search`, `action`, `clipboard.read`/`clipboard.write` and
`theme.current`/`theme.list`/`theme.apply`. `palette_snippets`,
`palette_bookmarks`, `palette_webapps` and `palette_cron` expose the matching
snippet, bookmark, web app and cron operations, and read-only `palette_agent`
supports `op: list|audit` with an optional `limit`. Policy mutation is not an
MCP tool.

### Agent skills

Palette bundles two agent skills in `Resources/Skills/` (packaged in the app at
`Palette.app/Contents/Resources/Skills/`): `palette` (CLI, socket, MCP usage and
agent operations policy) and `palette-plugin` (plugin scaffolding, testing,
authoring, validation and installation).
`palette skills list` lists them with descriptions, `palette skills path` prints
the bundled skills directory, and `palette skills install <name>... [--dir
<dir>] [--force]` copies the named skills to `--dir`, defaulting to
`~/.agents/skills` (or `PALETTE_AGENT_SKILLS_DIR` when set); it refuses to
overwrite an existing skill unless `--force` is passed and runs locally without
the app. To expose the MCP server to an agent, add a stdio MCP server whose
command is `Palette.app/Contents/Helpers/palette` and args `["mcp"]` (for
example under `mcpServers` in the agent's config); Palette must be running for
the socket tools.
