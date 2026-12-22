---
name: palette
description: Use Palette, the macOS launcher, from an AI agent. Covers the bundled `palette` helper (search, action, watch, plugins, skills), the stdio MCP server (`palette mcp` with `palette_search`, `palette_action`, `palette_clipboard`, `palette_theme`), config snippets for OpenCode, Claude Code, Codex and generic MCP clients, safety rules and troubleshooting. Use when asked to find, open, copy or act on something through Palette, query Palette results, or connect an agent to Palette.
---

# Palette agent skill

Palette is a macOS launcher. The app exposes a local Unix-socket JSON-RPC API;
the bundled `palette` helper and MCP server are thin adapters over it. Palette
must be running for `search`, `action`, `watch`, `plugins list|enable|disable`
and `mcp`. `plugins validate`, `plugins install` and the `skills` commands work
locally without the app.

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

## MCP server

`$HELPER mcp` runs an MCP server on stdio (newline-delimited JSON-RPC 2.0)
against the running Palette app. It supports MCP protocol versions
`2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05`, and exposes four
tools:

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

Tool failures come back as MCP tool results with `isError: true`; an unknown
tool is an invalid-params JSON-RPC error. Only protocol frames go to stdout;
diagnostics go to stderr.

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
  `run`/`openPathWith` actions, deleting or clearing data, installing,
  enabling or disabling plugins, or changing config. Respect the answer; do
  not retry a denied action through another route.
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
  running before it starts serving.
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
