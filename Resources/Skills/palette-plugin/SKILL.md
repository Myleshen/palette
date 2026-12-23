---
name: palette-plugin
description: Scaffold, test, create, validate and install Palette v3 plugins. Covers `palette plugins new` scaffolding (python, swift, command templates) and `palette plugins test` local harness (`--trigger`, `--action`, `--allow`), the `plugin.toml` manifest, permissions and secrets, the NDJSON JSON-RPC 2.0 stdio handshake and host/client methods, capability contracts (including `command` plugins with manifest-owned triggers), row and action shape, local validation (`palette plugins validate`), git install (`palette plugins install git+<url>` with branch/tag/commit refs), local development links (`palette plugins link`) and diagnostics (`palette plugins doctor`), and security rules. Use when asked to write or fix a Palette plugin/provider, add a capability implementation or command, or install one.
---

# Palette plugin skill

A Palette v3 plugin is a directory named after its `id` containing
`plugin.toml` and an executable entry that speaks newline-delimited JSON-RPC
2.0 over stdio. User plugins live in `$XDG_CONFIG_HOME/palette/plugins/<id>/`
(default `~/.config/palette/plugins/<id>/`); bundled plugins ship in
`Palette.app/Contents/Resources/Plugins/<id>/`; a user plugin with the same id
overrides the bundled one. Legacy `provider.toml` command providers still work
through a translation shim, but new work should use `plugin.toml`.

Reference docs: `ARCHITECTURE-PLUGINS.md` (§3 protocol, §4 capabilities, §5
manifest, §6 lifecycle, §7 permissions, §8 clients), `PROVIDERS.md` (§1
manifest, §6 CLI), the complete example in
`Resources/Examples/plugins/sh.1password/` (`plugin.toml`, `main.py`,
`README.md`), and bundled manifests in `Resources/Plugins/*/plugin.toml`.

## Minimal manifest

Create the directory with the same name as `id` (here `example.hello/`) and
put `plugin.toml` plus an executable entry beside it:

```toml
id = "example.hello"          # required, [a-z0-9][a-z0-9._-]*, equals directory name
name = "Hello"                # required, display name
version = "1.0.0"             # required, semver
protocol = 1                  # required, only 1 is accepted
entry = ["./main.py"]         # required argv; first item relative to plugin dir, inside it, executable; no shell
capabilities = ["passwords"]  # required, at least one supported capability
permissions = ["clipboard", "notify", "secret.api_token"]
priority = 30                 # optional, higher wins trigger tie-break
group_order = 30              # optional, rail group order

[[triggers]]
trigger = "hello"             # [a-z0-9][a-z0-9._-]*, unique within manifest
capability = "passwords"      # must be declared in capabilities
label = "Hello"               # optional rail metadata
short_name = "Hello"
icon = "key.fill"

[env]
API_TOKEN = "secret.api_token"  # env name -> declared secret.<key>; only granted keys reach env

[requires]                    # optional
platform = "macos>=14"
tool = ["op"]                 # string or array, resolved by ToolLocator
# plugin = "other.plugin@>=1.0,<2"  # string or array

[settings]                    # optional flat JSON Schema
type = "object"

[settings.properties.vault]
type = "string"
default = "Personal"
enum = ["Personal", "Work"]   # enum is only supported for string settings
```

Manifest rules:

- Required: `id`, `name`, `version`, `protocol`, `entry`, `capabilities`.
  `triggers` is optional, but without one the plugin cannot be reached by
  prefix (warning). At least one capability is required.
- Supported capabilities: `passwords`, `codehost`, `clipboard`, `appindex`,
  `files`, `snippets`, `capture`, `theme`, `command`. In 3.0.0 `clipboard` and
  `appindex` are kernel-implemented; the plugin contracts are `passwords`,
  `codehost`, `files`, `snippets`, `capture`, `theme` and `command`.
- `command` is for user-invocable utilities (for example `/uuid`, `/hash`,
  `/epoch`, `/base64`, `/jwt`, `/url`). A command plugin declares
  `capabilities = ["command"]` and puts every trigger it serves in
  `[[triggers]]` with `capability = "command"`; the host sends ordinary
  `search`/`invoke` requests with `hints.capability = "command"` and
  `hints.trigger = "<word>"`. There are no `command.*` capability operations
  and no generic `/command` trigger; use declarative `copy_text`/`paste_text`
  actions on rows (no permissions needed) rather than host clipboard calls.
- `command` is **not** selectable in `[capabilities]` and does not appear in
  Settings capability pickers; `[capabilities] command = "…"` is ignored with
  a config warning. `palette plugins new <id> --template command` scaffolds
  this kind of plugin; `palette plugins test <path> --trigger <word>` selects
  the trigger under test.
- `permissions`: subset of `clipboard`, `notify`, `terminal`, `network`,
  `files.read`, `files.write`, and `secret.<key>` (`key` matches
  `^[a-z0-9._-]+$`). Unknown capability, permission or protocol is an error;
  unknown keys warn.
- `triggers`: unique within the manifest, each names a declared capability;
  one or more triggers per capability are allowed. Generic triggers (`pw`,
  `code`, `clip`, `apps`, `files`, `snip`, `cap`, `theme`) stay kernel-owned;
  `command` plugins own all of their triggers. Precedence: explicit
  `[plugins.prefer]` wins, then higher `priority`, then lexicographically
  smaller `id`; the losing plugin still works through its other triggers and
  the collision is reported as a warning.
- `settings`: flat schema with `string`, `integer`, `number`, `boolean`;
  defaults are delivered to the plugin in `initialize` and `reload`. In 3.0.0
  Settings → Plugins does not edit arbitrary plugin settings or secret values.
- `entry`: first element resolved against the plugin directory and must stay
  inside it (symlinks resolved), exist and be executable; remaining elements
  are argv. No shell is used.
- Validation runs on every manifest before start and in
  `palette plugins validate`; errors block the plugin, warnings do not.

## Wire protocol

Newline-delimited JSON-RPC 2.0 over stdio, one request or response per line.

- UTF-8, `\n` terminated, no BOM, no pretty printing, no batches. Frames over
  1 MiB are rejected with `-32600`; three rejections in a row mark the plugin
  `degraded`.
- stdout carries protocol frames only; anything else is logged and dropped.
  Diagnostics go to stderr (captured in the Palette log with the plugin id) or
  through `log`.
- The host spawns `entry` as argv (no shell), with cwd at the plugin directory,
  a sanitized environment plus `PALETTE_PLUGIN_ID` and `PALETTE_CONFIG_DIR`.
  Plugins do not receive the CLI socket path.
- `initialize` must be the first message in both directions; anything else
  before it is answered with `-32006`.
- Host ids are `h<n>`; plugin ids are `p<n>`; ids are opaque strings. A
  notification omits `id` and gets no response; a response carries exactly one
  of `result` or `error`.

### Handshake

1. Plugin → host `initialize` notification:

```json
{"jsonrpc":"2.0","method":"initialize","params":{"protocol":1,"plugin":{"id":"example.hello","name":"Hello","version":"1.0.0"},"capabilities":["passwords"],"triggers":[{"trigger":"hello","capability":"passwords","label":"Hello"}]}}
```

2. Host → plugin `initialize` request:

```json
{"jsonrpc":"2.0","id":"h1","method":"initialize","params":{"protocol":1,"host":{"version":"3.0.0"},"granted":["clipboard","notify","secret.api_token"],"capabilities":["passwords"],"triggers":[{"trigger":"hello","capability":"passwords"}],"settings":{"vault":"Personal"}}}
```

3. Plugin replies `{"jsonrpc":"2.0","id":"h1","result":{"protocol":1,"ok":true}}`.
   An unsupported protocol is answered with `-32007`; the host marks the
   plugin incompatible.
4. Host sends `search` and capability requests. The manifest and declaration
   must agree; a capability not declared or denied by the user is dropped from
   `granted` and never called.

### Host → plugin methods

| Method | Kind | Params | Result |
|---|---|---|---|
| `initialize` | request | `protocol`, `host{version}`, `granted[]`, `capabilities[]`, `triggers[]`, `settings` | `{protocol, ok}` |
| `search` | request | `id`, `query`, `hints{trigger,capability,prefix,bound}`, `limit`, `fields?` | `{items[]?, partial?}` |
| `invoke` | request | `id`, `action{id,kind,value}`, `item{id,title,subtitle,payload?}` | `{ok, message?}` |
| `cancel` | notification | `id` | — |
| `reload` | request | `reason` (`settings`/`config`/`manual`), `settings?` | `{ok}` |

Capability operations are host → plugin requests named `<capability>.<op>`,
for example `passwords.list`. A plugin that answers in one shot puts rows in
the `search` result; a streaming plugin acknowledges with
`{"items":[],"partial":true}` and then sends `search` notifications. Both are
merged identically and keep the selection on the same item id.

### Plugin → host methods

| Method | Kind | Params | Result |
|---|---|---|---|
| `initialize` | notification | `protocol`, `plugin{id,name,version}`, `capabilities[]`, `triggers[]` | — |
| `health` | request | `state` (`ready`/`degraded`), `detail?` | `{ok, panelOpen, granted[]}` |
| `search` | notification | `id`, `items[]`, `partial`, `error?{code,message}` | — |
| `action` | notification | `id`, `state` (`running`/`done`/`failed`), `message?` | — |
| `notify` | request | `level` (`info`/`warning`/`error`), `message` | `{}` |
| `log` | notification | `level`, `message` | — |
| `changed` | notification | `capability?` | — (background rows changed; host re-runs a bound query) |
| `readClipboard` | request | `kind` (`text`/`image`), `concealedOk?` | `{text?, base64?, concealed}` |
| `writeClipboard` | request | `text` or `base64`, `concealed?`, `clearAfterMs?` | `{}` |
| `openTerminal` | request | `command` (argv), `cwd?`, `title?` | `{ok}` |
| `openPath` | request | `path` | `{ok}` (requires `files.read`) |
| `revealPath` | request | `path` | `{ok}` (requires `files.read`) |
| `capture` | request | `op` (`state`/`begin`/`stop`/`recognize`), `mode?`, `annotate?`, `openLink?` | state object, `{ok, path?}`, or `{message?}` (begin/stop/recognize require `notify`; capture UI stays in the kernel) |
| `prompt` | request | `kind` (`text`/`secure_text`/`confirm`), `title`, `placeholder?`, `validation?` | `{value, cancelled}` |
| `theme` | request | `op` (`current`/`list`) | `{id?, themes?}` |
| `confirm` | request | `title`, `message?`, `confirmTitle?`, `destructive?` | `{confirmed}` |
| `secret` | request | `op` (`get`/`set`/`delete`), `key`, `value?` | `{value?}` |

`search` and `action` notifications are correlated by the `id` of the host
request they belong to. `action` reports progress for an in-flight `invoke`.
`secret` is keyed and permission-gated: `secret.<key>` must be granted and the
first call prompts for consent; a denied or missing grant is `-32001`, never an
empty string. Applying a theme is not a plugin call: a row carries a
declarative `theme.apply` action and the kernel runs it.

### Error codes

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

## Rows and actions

```json
{
  "id": "hello:1",
  "title": "Hello",
  "subtitle": "detail line",
  "icon": {"type": "symbol", "value": "hand.wave"},
  "badge": "HELLO",
  "group": "Hello",
  "copyable": ["title"],
  "payload": {"itemId": "1"},
  "actions": [
    {"id": "copy", "title": "Copy", "kind": "custom", "value": "copy"},
    {"id": "open", "title": "Open", "kind": "open_url", "value": "https://example.com"}
  ]
}
```

- `id` must be stable per item (frecency keys on `plugin:id`); `payload` is
  opaque and echoed back in `invoke`. Capability rows add the fields its
  contract names (`username`, `url`, `secretKind`, `repo`, `ref`, ...).
- Action kinds: `open_path`, `open_path_with`, `open_url`, `reveal`,
  `copy_text`, `paste_text`, `run`, `custom`, plus `theme.apply`. The first
  action is ⏎, the second is ⌘⏎, the rest are listed under ⌘K.
- `custom` sends the action back through `invoke`. `run` and `open_path_with`
  require the plugin to declare and be granted `terminal`; without that grant
  the host drops the action before it reaches the UI.
- Never put passwords, tokens or secret values in row JSON. Fetch them in a
  `custom` action handler and pass them to `writeClipboard` with
  `concealed: true` and `clearAfterMs` (for example 30000).

## Capability contracts

| Capability | Ops | Row extras | 3.0.0 bundled implementation |
|---|---|---|---|
| `passwords` | `status`, `unlock`, `list`, `get`, `totp`, `open` | `username`, `url`, `secretKind`, `copyable` | `bitwarden`; example `sh.1password` |
| `codehost` | `pullRequests`, `issues`, `repositories`, `notifications`, `open` | `repo`, `ref`, `state`, `badge` | `github` |
| `files` | `search`, `open`, `reveal`, `roots` | `path`, `isDirectory`, `size`, `modified` | `neo` / `neof` |
| `snippets` | `list`, `expand`, `save` | `body`, `language`, `placeholders[]` | `snip` |
| `capture` | `begin`, `stop`, `list`, `open` | `kind`, `path`, `durationMs` | `shot` / `rec` |
| `theme` | `current`, `list` | `palette[]`, `appearance` | `theme` |
| `clipboard` | kernel: `list`, `search`, `get`, `pin`, `delete`, `clear`, `transform` | `kind`, `hash`, `pinned`, `created` | kernel (`/clip`) |
| `appindex` | kernel: `list`, `search`, `launch`, `reveal`, `icon` | `bundleID`, `path` | kernel (`/apps`) |

`passwords` details:

- `status` → `{state: "ok"|"locked"|"signedOut"|"missing", account?}`
- `unlock` → `{state}` (the plugin may use `prompt` with `kind: "secure_text"`)
- `list` `{query?, limit?, kinds?}` → `{items: [password]}`
- `get` `{id, field}` (`password`/`username`/`notes`) → `{value}` (never cached
  by the kernel)
- `totp` `{id}` → `{code, expiresIn}`
- `open` `{id}` → `{ok}`

`codehost` details:

- `pullRequests` `{repo?, scope: "mine"|"review"|"all", limit?}` →
  `{items: [pullRequest]}`
- `issues` `{repo?, scope: "mine"|"assigned"|"all", limit?}` →
  `{items: [issue]}`
- `repositories` `{query?, limit?}` → `{items: [repository]}`
- `notifications` `{unreadOnly?, limit?}` → `{items: [notification]}`
- `open` `{repo, kind, number?, ref?}` → `{ok}`

`files`, `snippets`, `capture` and `theme` ops are named in the table above;
their row extras and bundled examples are the reference. `clipboard` and
`appindex` are kernel-owned in 3.0.0 and have no plugin implementation yet.

## Permissions and secrets

| Permission | Grants |
|---|---|
| `clipboard` | `readClipboard`, `writeClipboard` |
| `notify` | `notify`; `capture` begin/stop/recognize |
| `terminal` | `openTerminal`, and executing row actions (`run`, `openPathWith`) |
| `network` | the manifest may claim network use; not sandboxed, shown in consent |
| `files.read` / `files.write` | rows and actions may touch those paths; `openPath`/`revealPath` require `files.read` |
| `secret.<key>` | `secret.get`/`set`/`delete` for that key only |

- First use shows the declared permissions in plain English with Allow / Allow
  once / Deny, stored per `(plugin id, version)`. A denied call returns
  `-32001`, is visible to the user, and is not retried on every query. No
  permission is implied by another.
- Secrets go through the host `secret` service; they are never passed in argv,
  row JSON or logs. `[env]` maps an environment name to a declared
  `secret.<key>`, and only granted keys reach the environment. A denied or
  missing grant is `-32001`, never an empty string.
- 3.0.0 has no secret editor in Settings → Plugins; plugins write secrets
  through `secret.set` after consent, and the example README shows seeding
  `api_token` in `plugins.db` for local testing. Do not put tokens in
  `plugin.toml`, shell profiles or dotfiles.
- Plugins are child processes with the user's privileges, not sandboxed. Say
  so in install copy; signing/content hashes are not implemented yet.

## Local dev loop

1. Scaffold a plugin directory whose name equals `id` (or create it manually):

   ```sh
   Palette.app/Contents/Helpers/palette plugins new com.example.hello \
     --name "Hello Plugin" --template python
   # --template swift, --dir PARENT_DIR (default: plugins dir), --force to replace
   ```

   `plugins new` writes a valid `plugin.toml`, executable `main.py` or Swift
   template wrapper and README, validates the manifest, defaults to the plugins
   directory and never installs or launches the plugin.
2. Validate locally (no app needed):

   ```sh
   Palette.app/Contents/Helpers/palette plugins validate ~/dev/my-plugin
   # from the repo:
   swift run PaletteCLI plugins validate ~/dev/my-plugin
   ```

   `validate` accepts a plugin directory, a `plugin.toml`, or a parent
   directory containing plugin directories. It prints one diagnostic per line
   with the field path and exits non-zero on any error.
3. Exercise the plugin with the local harness (no app needed):

   ```sh
   Palette.app/Contents/Helpers/palette plugins test ~/dev/my-plugin \
     --query "hello" [--action ID] [--allow clipboard]... [--timeout 5]
   ```

   `plugins test` validates the manifest, runs the handshake plus `search` and
   `invoke`, and reports declared versus granted permissions. Host service
   calls are denied by default (`-32001`); grant one for the run with
   `--allow PERM`. It uses a temporary `PALETTE_CONFIG_DIR` and never touches
   `plugins.db`, real config or secrets, with bounded output and timeout.
4. Smoke-test the wire protocol directly when needed: run the entry, send the
   plugin `initialize` notification, answer the host `initialize` request, then
   send a `search` request and check the response. Keep stdout free of anything
   except protocol lines.
5. Install:
   - Copy the directory to `$XDG_CONFIG_HOME/palette/plugins/<id>/` (default
     `~/.config/palette/plugins/<id>/`), keeping the directory name equal to
     `id`; or
   - `palette plugins install git+<url> [--ref <branch|tag|commit>] [--force]`
     (also `--rev`) runs locally: accepts `https://`, `ssh://`, `file://`,
     `git@host:path` or an absolute path after `git+`, validates the ref,
     shallow-clones branches/tags or clones and detaches a commit hash,
     rejects symlinks whose target escapes the plugin directory, validates,
     preserves executable bits, drops `.git`, atomically moves the tree to
     `plugins/<id>/`, and refuses an existing id unless `--force` is passed.
     The resolved commit is printed and recorded in
     `$XDG_STATE_HOME/palette/plugin-installs.json` (0600). Any failure leaves
     an existing install untouched. It never launches the plugin.
   - `palette plugins link <path> [--force]` validates a local plugin directory
     (name must equal `id`) and atomically symlinks it to `plugins/<id>/` so
     edits are live while developing.
   - `palette plugins doctor` checks offline: config.toml warnings/errors,
     invalid manifests, dangling plugin links, stale `.palette-*` staging
     entries, duplicate/conflicting triggers, missing `[capabilities]` targets,
     `plugins.db`/`plugins.db.key` permissions (expect 0600), the socket path
     type and install metadata. Errors exit 1; warnings exit 0.
   - `palette plugins test <path> --trigger hash --query abc --action copy`
     exercises a specific command trigger through the local harness.
6. Run Palette. The app watches the plugins directory, reloads manifests after
   a 300 ms debounce (sending `reload`), restarts only when `entry` or
   `version` changed, and discovers new plugins without a restart. Test the
   trigger (for example `/hello`), Settings → Plugins for status, permissions
   and diagnostics, `palette plugins list`, and
   `palette plugins enable|disable <id>` (requires the app; writes
   `[plugins] disabled` and takes effect without restart).
7. In the repo, run relevant tests such as
   `swift test --filter OnePasswordExamplePluginTests`,
   `swift test --filter PluginHostTests` and
   `swift test --filter PluginManifestTests`. Use
   `Resources/Examples/plugins/sh.1password/` as the complete reference for
   host secrets, permission denial, capability ops and custom actions.

## Minimal Python NDJSON skeleton

Save as `main.py` beside `plugin.toml` and `chmod +x main.py`:

```python
#!/usr/bin/env python3
import json, sys

PLUGIN = {"id": "example.hello", "name": "Hello", "version": "1.0.0"}

def send(msg):
    sys.stdout.write(json.dumps(msg, separators=(",", ":")) + "\n")
    sys.stdout.flush()

send({"jsonrpc": "2.0", "method": "initialize", "params": {
    "protocol": 1, "plugin": PLUGIN,
    "capabilities": ["passwords"],
    "triggers": [{"trigger": "hello", "capability": "passwords", "label": "Hello"}],
}})

ready = False
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
    except ValueError:
        send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "parse error"}})
        continue
    method, rid, params = msg.get("method"), msg.get("id"), msg.get("params") or {}
    if method is None:          # response to a host call we made
        continue
    if not ready:
        if method != "initialize" or rid is None:
            send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32006, "message": "initialize must be first"}})
            sys.exit(1)
        if params.get("protocol") != 1:
            send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32007, "message": "unsupported protocol"}})
            sys.exit(1)
        send({"jsonrpc": "2.0", "id": rid, "result": {"protocol": 1, "ok": True}})
        ready = True
    elif method == "search":
        rows = [{
            "id": "hello:1",
            "title": "Hello from " + PLUGIN["name"],
            "subtitle": str(params.get("query", "")),
            "icon": {"type": "symbol", "value": "hand.wave"},
            "actions": [{"id": "say", "title": "Say hello", "kind": "custom", "value": "say"}],
        }]
        send({"jsonrpc": "2.0", "id": rid, "result": {"items": rows, "partial": False}})
    elif method == "invoke":
        send({"jsonrpc": "2.0", "id": rid, "result": {"ok": True, "message": "Hello"}})
    elif method == "reload":
        send({"jsonrpc": "2.0", "id": rid, "result": {"ok": True}})
    elif method == "cancel":
        continue
    elif rid is not None:
        send({"jsonrpc": "2.0", "id": rid, "error": {"code": -32601, "message": "method not found: " + str(method)}})
```

To call a host service (for example `secret`, `writeClipboard` or `notify`),
send a JSON-RPC request with a unique plugin id such as `p1`, then read lines
until the matching response arrives; see
`Resources/Examples/plugins/sh.1password/main.py` for a threaded helper and
permission handling. Implement the capability ops your manifest declares (for
example `passwords.status`, `passwords.list`, `passwords.get`) in the same
request handler. Keep all diagnostics on stderr and never log secret values.
