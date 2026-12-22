---
name: palette
description: Use Palette, the macOS launcher, from an AI agent. Covers the bundled `palette` helper (search, action, watch, snippets, bookmarks, webapps, cron, agent policy/audit, plugins, skills), the agent operations approval and audit rules, the stdio MCP server (`palette mcp` with `palette_search`, `palette_action`, `palette_clipboard`, `palette_theme`, `palette_snippets`, `palette_bookmarks`, `palette_webapps`, `palette_cron`, read-only `palette_agent`), config snippets for OpenCode, Claude Code, Codex and generic MCP clients, safety rules and troubleshooting. Use when asked to find, open, copy or act on something through Palette, manage Palette snippets/bookmarks/web apps/cron, inspect agent policy or audit, query Palette results, or connect an agent to Palette.
---

# Palette agent skill

Palette is a macOS launcher. The app exposes a local Unix-socket JSON-RPC API;
the bundled `palette` helper and MCP server are thin adapters over it. Palette
must be running for `search`, `action`, `watch`, `snippets`, `bookmarks`,
`webapps`, `cron`, `agent list/audit`, `plugins list|enable|disable` and `mcp`.
`plugins validate`, `plugins install`, `plugins new`, `plugins test`, the local
policy mutation commands (`agent allow|deny|revoke`) and the `skills` commands
work locally without the app.

## Locate the helper

```sh
HELPER=/Applications/Palette.app/Contents/Helpers/palette
# Dev/repo build:
# HELPER=build/Palette.app/Contents/Helpers/palette
# Or from source: swift run PaletteCLI ...
```

The helper is packaged at `Palette.app/Contents/Helpers/palette`. Run
`$HELPER --help` for the current usage text.

## CLI quick reference

```sh
$HELPER search "github pr" [--json] [--limit 20] [--trigger ghp]
$HELPER action "<item-id-or-row-json>" [--action ID]
$HELPER watch "github pr"
$HELPER plugins list
$HELPER plugins validate [path]
$HELPER plugins enable <id>
$HELPER plugins disable <id>
$HELPER plugins install git+<url> [--ref <branch|tag>] [--force]
$HELPER plugins new <id> [--name NAME] [--template python|swift] [--dir PARENT_DIR] [--force]
$HELPER plugins test <path> [--query TEXT] [--action ID] [--allow PERM]... [--timeout SECONDS]
$HELPER snippets list [--json]
$HELPER snippets get <id>
$HELPER snippets save [--id ID] --title TITLE (--text TEXT | --text-file PATH) [--keywords CSV] [--language LANG] [--json]
$HELPER snippets delete <id>
$HELPER bookmarks list
$HELPER bookmarks add <name> <url> [--browser B] [--keywords CSV]
$HELPER bookmarks remove <url>
$HELPER webapps list
$HELPER webapps add <url> [--name NAME] [--shortcut SHORTCUT]
$HELPER webapps remove <id>
$HELPER cron list | run <id> | enable <id> | disable <id> | remove <id>
$HELPER agent list [--json]
$HELPER agent allow|deny|revoke <capability>...
$HELPER agent audit [--limit N] [--json]
$HELPER skills list
$HELPER skills path
$HELPER skills install <name>... [--dir <target-dir>] [--force]
$HELPER mcp
```

- `search` returns the same rows in the same order as the panel. `--json`
  prints `{items, parsed}` on one line; the default prints one readable row per
  line. `--trigger` binds a provider trigger (a leading `/` is optional);
  `--limit` must be a positive integer.
- `action` accepts a stable item id or a full row object; omit `--action` for
  the primary action. Row objects resolve only against rows in the host cache
  or panel, caller-supplied actions are ignored, and executing actions (`run`,
  or `openPathWith` with `create`) are refused over the socket. Success prints
  the action message (or `ok`) and exits 0; failure prints the message to
  stderr and exits 1.
- `watch` prints JSON updates (`partial: true` then `partial: false`) until the
  final update or Ctrl-C; Ctrl-C sends `cancel`.
- `plugins validate` and `plugins install` run locally. `plugins list`,
  `enable` and `disable` need the running app; `enable`/`disable` write
  `[plugins] disabled` and take effect without restart.
- `plugins new` and `plugins test` run locally. `plugins new` scaffolds a
  plugin directory with a valid `plugin.toml`, executable entry and README
  (default parent: plugins directory), validates the manifest and never
  installs or launches it. `plugins test` validates the manifest, runs the
  handshake plus search/invoke, reports declared versus granted permissions,
  denies host service calls by default (`-32001`), uses a temporary
  `PALETTE_CONFIG_DIR` without touching `plugins.db`, real config or secrets,
  and bounds output and runtime.
- `snippets`, `bookmarks`, `webapps` and `cron` edit `snippets.toml`,
  `bookmarks.toml`, web apps in SQLite and `cron.toml` through the running app.
  Each prints its `--json` option in usage; `snippets save` takes either
  `--text` or `--text-file`.
- `skills list` lists bundled skills (`name - description`), `skills path`
  prints the bundled `Resources/Skills` directory, and `skills install
  <name>... [--dir <target-dir>] [--force]` copies the named skills into a
  skills directory (default `~/.agents/skills`, or `$PALETTE_AGENT_SKILLS_DIR`;
  `--force` replaces an existing skill directory). These commands work without
  the app.
- Exit codes: `0` success, `2` usage error or `Palette is not running`, `1`
  other failure.
- Environment overrides (same for app and helper): `XDG_CONFIG_HOME`,
  `XDG_STATE_HOME`, `PALETTE_HOME`, `PALETTE_CONFIG_DIR`, `PALETTE_STATE_DIR`.

## Agent operations policy and audit

Palette gates agent tool calls with a local policy. Capabilities are
`snippets.read`, `snippets.write`, `bookmarks.read`, `bookmarks.write`,
`webapps.read`, `webapps.write`, `cron.read`, `cron.write` and `cron.run`.
Read-only capabilities are allowed by default; mutating and `cron.run`
capabilities require explicit approval (Allow Once / Always Allow / Deny /
Always Deny) in the app unless granted locally with
`palette agent allow <capability>`. `deny` forces denial and `revoke` clears a
grant or deny; `palette agent list [--json]` shows current decisions and
`palette agent audit [--limit N] [--json]` shows the log.

- Policy and audit files live under the Palette state directory as
  `agent-policy.json` and `agent-audit.jsonl` (0600 in a 0700 directory; the
  audit rotates at 1 MiB to `.1`).
- Policy mutation is local CLI only and is never exposed over the socket or
  MCP, preventing an agent from escalating its own permissions.
- Every tool call is audited with the self-reported client label and version
  (an audit label, not identity), method, capability, decision, outcome and
  target or error. Approval prompts show the client label and a warning.
- Denied calls return JSON-RPC `-32001`. On `-32001`, stop and ask the user to
  approve in the app or run local `palette agent allow <capability>`; never
  edit `agent-policy.json`, disable the policy or retry through another route.

## MCP server

`$HELPER mcp` runs an MCP server on stdio (newline-delimited JSON-RPC 2.0)
against the running Palette app. It supports MCP protocol versions
`2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`, and exposes:

- `palette_search` — `query` (required), `limit` (positive integer),
  `bound` (provider trigger). Returns the same rows in the same order as the
  panel.
- `palette_action` — `item` (required: stable item id or a row object from
  `palette_search`), `action` (optional action id; omit for primary). Same
  socket rules as the CLI: host-cached rows only, caller-supplied actions
  ignored, executing actions refused.
- `palette_clipboard` — `op` (`read` or `write`):
  - `read`: `kind` `text` (default) or `image`, `concealedOk` boolean.
  - `write`: exactly one of `text` or `base64`; optional `concealed` boolean
    and `clearAfterMs` (non-negative integer).
- `palette_theme` — `op` (`current`, `list` or `apply`); `id` required for
  `apply`.
- `palette_snippets`, `palette_bookmarks`, `palette_webapps` and
  `palette_cron` — operations matching the CLI (`list`, `get`, `save`,
  `delete` for snippets; `list`, `add`, `remove` for bookmarks and web apps;
  `list`, `run`, `enable`, `disable`, `remove` for cron).
- `palette_agent` — read-only `op` (`list` or `audit`), optional `limit` for
  `audit`. Policy mutation is not an MCP tool.

Tool failures come back as MCP tool results with `isError: true`; an unknown
tool is an invalid-params JSON-RPC error. Denied operations return JSON-RPC
`-32001` after the policy denies or the user declines approval. Only protocol
frames go to stdout; diagnostics go to stderr.

### Add the MCP server to agent configs

Use the absolute helper path. Examples assume
`/Applications/Palette.app/Contents/Helpers/palette`.

**OpenCode** (`~/.config/opencode/opencode.jsonc` or project `opencode.json`):

```json
{
  "mcp": {
    "palette": {
      "type": "local",
      "command": ["/Applications/Palette.app/Contents/Helpers/palette", "mcp"],
      "enabled": true
    }
  }
}
```

**Claude Code** (project `.mcp.json`, or user scope with
`claude mcp add --scope user palette -- /Applications/Palette.app/Contents/Helpers/palette mcp`):

```json
{
  "mcpServers": {
    "palette": {
      "type": "stdio",
      "command": "/Applications/Palette.app/Contents/Helpers/palette",
      "args": ["mcp"]
    }
  }
}
```

**Codex** (`~/.codex/config.toml` or a trusted project `.codex/config.toml`):

```toml
[mcp_servers.palette]
command = "/Applications/Palette.app/Contents/Helpers/palette"
args = ["mcp"]
```

**Generic stdio MCP client:** command
`/Applications/Palette.app/Contents/Helpers/palette`, args `["mcp"]`,
transport stdio, newline-delimited JSON-RPC 2.0.

## Install these skills

```sh
$HELPER skills list
$HELPER skills path
# default target: ~/.agents/skills (or $PALETTE_AGENT_SKILLS_DIR)
$HELPER skills install palette palette-plugin
# or target a specific agent's skills directory:
$HELPER skills install palette palette-plugin --dir ~/.config/opencode/skills   # OpenCode
$HELPER skills install palette palette-plugin --dir ~/.claude/skills            # Claude Code
```

`skills install` requires at least one skill name, refuses to overwrite an
existing skill directory unless `--force` is passed, and prints `Installed
skill <name> at <path>`. To install manually, copy `palette/` and
`palette-plugin/` from the directory printed by `skills path` into:

- OpenCode: `~/.config/opencode/skills/`
- Claude Code: `~/.claude/skills/`
- Codex: `~/.agents/skills/` (older `~/.codex/skills/`)

Keep the folder names `palette` and `palette-plugin`.

## Safety rules

- **Never echo concealed values.** Do not repeat, log, summarise or persist
  passwords, TOTP codes, API keys, secrets or clipboard content read with
  `concealedOk: true`. Only set `concealedOk: true` when the user explicitly
  asks for concealed content, and never print the value back unless asked.
- **Confirm destructive or state-changing actions** with the user before
  running them: clipboard writes that overwrite the user's clipboard,
  `run`/`openPathWith` actions, snippet/bookmark/web-app/cron edits or
  removals, cron runs, deleting or clearing data, installing, enabling or
  disabling plugins, or changing config. Respect the answer; do not retry a
  denied action through another route.
- **Respect the agent operations policy.** A `-32001` denial means the policy
  or user refused; report it and ask the user to approve or run local
  `palette agent allow <capability>`. Never edit `agent-policy.json` or the
  audit log, never claim an audit label proves identity, and never try to
  mutate policy over the socket or MCP.
- **Respect consent and permissions.** Do not bypass Palette's permission
  prompts, edit `plugins.db`, or seed secrets unless the user asked. Plugins
  are child processes with the user's privileges, not sandboxed.
- **Action semantics.** Use an exact item id from a fresh search result or the
  full row object; do not invent ids or custom actions. Prefer the primary
  action when it matches the user's intent; ask if an action id is ambiguous.
- If a command fails, report stderr and the exit code and stop; do not fall
  back to UI automation or bypass the socket.

## Troubleshooting

- `Palette is not running` (exit 2): launch Palette and retry; the helper and
  MCP server never auto-launch the GUI. `palette mcp` also needs the app
  running before it starts serving. Socket-backed `snippets`, `bookmarks`,
  `webapps`, `cron` and `agent list/audit` commands also need the app.
- JSON-RPC `-32001` (permission denied): the agent policy or user denied the
  capability. Ask the user to approve in the app or run local
  `palette agent allow <capability>`, then retry once if they agree. Check
  `palette agent list` and `palette agent audit --limit 20` for the decision
  and recorded client label/version (an audit label, not identity).
- Socket path: default `~/.local/state/palette/palette.sock`
  (`$XDG_STATE_HOME/palette/palette.sock`), overridden by
  `PALETTE_STATE_DIR`; mode 0600 in a 0700 directory. The app and helper must
  resolve the same path and see the same environment overrides. The app
  removes a stale socket and refuses a second server instance.
- A debug build (`Palette Debug.app`) uses separate config/state paths under
  `~/Library/Application Support/Palette Debug` and `~/Library/Caches/Palette Debug`
  unless `PALETTE_*` overrides are set; point the helper at the same app.
- Usage errors print the usage text and exit 2; run `$HELPER --help`.
- Plugin problems: `$HELPER plugins list` shows live status, triggers and
  diagnostics; `$HELPER plugins validate <dir>` validates
  locally; Settings → Plugins shows permission decisions and status. The app
  log is `$XDG_STATE_HOME/palette/logs/palette.log` (default
  `~/.local/state/palette/logs/palette.log`).
- An MCP client sees the server exit immediately: check Palette is running and
  the helper path is absolute and executable. Helper errors go to stderr; only
  protocol frames go to stdout.
