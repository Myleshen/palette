## ADDED Requirements

### Requirement: Bundled agent skills

The app bundle SHALL ship two agent skills, `palette` and `palette-plugin`, as
directories with a `SKILL.md` under `Resources/Skills/` (packaged at
`Palette.app/Contents/Resources/Skills/`). The `palette` skill SHALL document
the CLI, socket and MCP tools; the `palette-plugin` skill SHALL document plugin
authoring, validation and installation.

#### Scenario: Both skills are bundled

- **WHEN** the app bundle is assembled
- **THEN** `Contents/Resources/Skills/palette/SKILL.md` and `Contents/Resources/Skills/palette-plugin/SKILL.md` are present

#### Scenario: Skill front matter

- **WHEN** `palette skills list` reads the bundled skills
- **THEN** each skill has a `name` and `description` in its `SKILL.md` front matter

### Requirement: Skills listing and location

`palette skills list` SHALL print each bundled skill as `name - description`,
one per line, and `palette skills path` SHALL print the bundled skills
directory path. Both SHALL run locally without a running app and SHALL exit
non-zero when the bundled skills directory is missing.

#### Scenario: Listing bundled skills

- **WHEN** the user runs `palette skills list`
- **THEN** the output includes `palette` and `palette-plugin` with their descriptions

#### Scenario: Locating bundled skills

- **WHEN** the user runs `palette skills path`
- **THEN** the output is the absolute path of the bundled skills directory

#### Scenario: Missing bundled skills

- **WHEN** the bundled skills directory cannot be found
- **THEN** `skills list` and `skills path` print an error and exit non-zero

### Requirement: Skills installation

`palette skills install <name>... [--dir <dir>] [--force]` SHALL copy the named
bundled skills into the target directory, defaulting to `~/.agents/skills` or
`PALETTE_AGENT_SKILLS_DIR` when set. It SHALL require at least one name, reject
unknown or invalid names, refuse to overwrite an existing skill unless
`--force` is passed, and run locally without the app.

#### Scenario: Install named skills

- **WHEN** the user runs `palette skills install palette palette-plugin --dir /tmp/skills`
- **THEN** both skill directories are copied under `/tmp/skills`

#### Scenario: Default target

- **WHEN** `--dir` and `PALETTE_AGENT_SKILLS_DIR` are unset
- **THEN** skills are installed under `~/.agents/skills`

#### Scenario: Existing skill without force

- **WHEN** the target skill directory already exists and `--force` is absent
- **THEN** the command prints an error and exits non-zero without replacing it

#### Scenario: Force replaces a skill

- **WHEN** the target exists and `--force` is passed
- **THEN** the target is replaced with the bundled skill directory

#### Scenario: Unknown or invalid name

- **WHEN** a name is not bundled or is not a safe path component
- **THEN** the command prints an error and exits non-zero without copying anything

#### Scenario: No skill names

- **WHEN** `palette skills install` is run without a name
- **THEN** the command prints a usage error and exits non-zero

### Requirement: Agent MCP setup documentation

The bundled `palette` skill and README SHALL document adding Palette's MCP
server to agent configs as a stdio server whose command is
`Palette.app/Contents/Helpers/palette` and whose args are `["mcp"]`, listing
the `palette_search`, `palette_action`, `palette_clipboard` and
`palette_theme` tools and noting that Palette must be running for them.

#### Scenario: Agent config example

- **WHEN** a user reads the skill or README MCP section
- **THEN** it shows a stdio `mcpServers` entry with the helper path and `mcp` argument

#### Scenario: Socket tools require the app

- **WHEN** the MCP server is used while Palette is not running
- **THEN** the socket-backed tool reports that Palette is not running

### Requirement: Plugin authoring documentation

README SHALL provide a copy-paste **Create a plugin** tutorial covering a minimal
`plugin.toml`, executable entry, NDJSON JSON-RPC 2.0 `initialize` handshake,
`search` and `invoke` loop, permissions and secrets, local
`palette plugins validate`, copy/git install, trigger use and Settings →
Plugins diagnostics. It SHALL link the 1Password example,
`ARCHITECTURE-PLUGINS.md` and `PROVIDERS.md`; those guides and `TESTING.md`
SHALL document the `palette skills` commands and authoring pointers.

#### Scenario: Tutorial is runnable

- **WHEN** a reader follows the Create a plugin steps
- **THEN** the manifest and entry validate with `palette plugins validate` and `/hello` returns the plugin row

#### Scenario: Guides point to authoring references

- **WHEN** a reader opens `ARCHITECTURE-PLUGINS.md`, `PROVIDERS.md` or `TESTING.md`
- **THEN** it links the tutorial, the 1Password example and the `palette skills` commands

#### Scenario: Web app profile history is accurate

- **WHEN** a reader checks the historical web app example in `TESTING.md`
- **THEN** it shows `--app=<url>` without `--user-data-dir` and notes the browser's normal profile
