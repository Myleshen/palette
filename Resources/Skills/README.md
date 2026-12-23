# Palette agent skills

Bundled agent skills for working with Palette, the macOS launcher. They ship
with the app at `Palette.app/Contents/Resources/Skills/` (in the repo:
`Resources/Skills/`).

| Skill | What it covers |
|---|---|
| [`palette`](palette/SKILL.md) | Using Palette from an AI agent: the bundled `palette` helper, app-surface commands (snippets, bookmarks, web apps, cron), the agent operations policy/approvals/audit, the stdio MCP server (`palette mcp`), agent config snippets, safety rules and troubleshooting. |
| [`palette-plugin`](palette-plugin/SKILL.md) | Scaffolding, testing, validating, creating and installing a Palette v3 plugin: `palette plugins new`/`test`, `plugin.toml`, the NDJSON JSON-RPC 2.0 handshake, capability contracts, permissions and secrets. |

## Install

The bundled helper can list, locate and install the skills:

```sh
HELPER=/Applications/Palette.app/Contents/Helpers/palette
$HELPER skills list
$HELPER skills path
$HELPER skills install palette palette-plugin --dir ~/.config/opencode/skills
```

`skills list` prints each bundled skill (`name - description`); `skills path`
prints the directory containing `palette/` and `palette-plugin/`. `skills
install` requires one or more skill names, copies them into `--dir <dir>` (or
`$PALETTE_AGENT_SKILLS_DIR`, default `~/.agents/skills`), and refuses to
replace an existing skill directory unless `--force` is passed. The `skills`
commands do not need the running app. The same `--dir PARENT_DIR`/`--force`
conventions apply to `palette plugins new`, which defaults to the plugins
directory.

Common targets:

| Agent | Install command |
|---|---|
| Codex / generic agents | `$HELPER skills install palette palette-plugin` (defaults to `~/.agents/skills`) |
| OpenCode | `$HELPER skills install palette palette-plugin --dir ~/.config/opencode/skills` |
| Claude Code | `$HELPER skills install palette palette-plugin --dir ~/.claude/skills` |

You can also copy the skill folders from `skills path` into your agent's skills
directory manually:

| Agent | User skills directory |
|---|---|
| OpenCode | `~/.config/opencode/skills/<name>/SKILL.md` |
| Claude Code | `~/.claude/skills/<name>/SKILL.md` |
| Codex | `~/.agents/skills/<name>/SKILL.md` (older `~/.codex/skills/`) |
| Generic | any directory your agent scans for `<name>/SKILL.md` |

Each skill is a folder containing `SKILL.md` (YAML front matter with `name` and
`description`) plus any supporting files. Keep the folder name equal to the
skill `name`: `palette` and `palette-plugin`.

## Wiring Palette into an agent

- **MCP server:** `palette mcp` speaks MCP on stdio against the running Palette
  app and exposes `palette_search`, `palette_action`, `palette_clipboard`,
  `palette_theme`, `palette_snippets`, `palette_bookmarks`, `palette_webapps`,
  `palette_cron` and read-only `palette_agent` (`op: list|audit`, optional
  `limit`). Policy mutation is never an MCP tool. See
  [`palette/SKILL.md`](palette/SKILL.md) for OpenCode, Claude Code, Codex and
  generic config snippets.
- **CLI:** `Palette.app/Contents/Helpers/palette search|action|watch|snippets|bookmarks|webapps|cron|agent|plugins|skills|mcp`.
  See [`palette/SKILL.md`](palette/SKILL.md) and the main `README.md`.
- **Agent operations policy:** read-only capabilities are allowed by default;
  mutating and `cron.run` calls need explicit approval in the app or a local
  `palette agent allow <capability>` (local CLI only, never over socket/MCP).
  Policy and audit files are `agent-policy.json` and `agent-audit.jsonl` (0600
  in a 0700 state directory; audit rotates at 1 MiB to `.1`). Denied calls
  return JSON-RPC `-32001`; ask the user to approve or grant locally rather
  than bypassing the policy.
- **Plugin authoring:** see [`palette-plugin/SKILL.md`](palette-plugin/SKILL.md),
  `ARCHITECTURE-PLUGINS.md`, `PROVIDERS.md`, and the complete example in
  `Resources/Examples/plugins/sh.1password/`.

The helper connects to the socket at `$XDG_STATE_HOME/palette/palette.sock`
(default `~/.local/state/palette/palette.sock`) and exits 2 with
`Palette is not running` when the app is closed. The app and helper must use
the same build and the same `PALETTE_*`/`XDG_*` environment overrides.
