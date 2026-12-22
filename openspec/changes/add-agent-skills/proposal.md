# Add bundled agent skills and plugin authoring guide

## Why

Agents using Palette had to rediscover the CLI, socket, MCP server and plugin
protocol from long reference documents. Plugin authors also lacked a small
copy-paste starting point between the legacy command-provider example and the
full 1Password capability plugin.

## What changes

- The app bundle ships two bundled agent skills under `Resources/Skills/`:
  `palette` (CLI, socket and MCP usage) and `palette-plugin` (creating,
  validating and installing plugins).
- The `palette` helper gains `skills list`, `skills path` and `skills install
  <name>... [--dir <dir>] [--force]`, running locally without the app and
  defaulting to `~/.agents/skills` (or `PALETTE_AGENT_SKILLS_DIR` when set).
- README adds a copy-paste **Create a plugin** tutorial with a minimal
  `plugin.toml`, executable NDJSON JSON-RPC 2.0 entry, handshake, search/invoke
  loop, permissions/secrets guidance, validation, installation and Settings →
  Plugins diagnostics, plus agent skill and MCP configuration instructions.
- `ARCHITECTURE-PLUGINS.md`, `PROVIDERS.md`, `TESTING.md`, the Homebrew guide
  and `CHANGELOG.md` document the skills commands, plugin authoring pointers and
  web apps using the browser's normal profile.

## Out of scope

- Changing plugin protocol capabilities or the MCP tool set.
- Creating additional bundled skills beyond `palette` and `palette-plugin`.
- Editing the legacy command-provider protocol.

## Capabilities

### New Capabilities

- `skills`: bundled skill resources, the `palette skills` CLI commands, agent
  MCP setup and plugin authoring documentation.

### Modified Capabilities

- None.
