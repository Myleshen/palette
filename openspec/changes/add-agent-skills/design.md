# Design: bundled agent skills and plugin authoring

## Context

The `palette` helper already exposes search, action, watch, plugins and MCP over
the app socket. Agent skills are plain directories with a `SKILL.md` front
matter that describe how to use those tools; bundling them in the app lets a
fresh install teach an agent without network access. The README previously
jumped from a prose protocol summary to the full 1Password example, so a
minimal runnable tutorial fills the gap.

## Goals / Non-Goals

**Goals:**

- Ship `palette` and `palette-plugin` skills in the app bundle.
- List, locate and install them locally with predictable, safe CLI behavior.
- Make MCP setup and plugin authoring copy-paste runnable.
- Document the WebAppLauncher normal-profile change accurately.

**Non-Goals:**

- Downloading skills from the network or managing remote skill registries.
- Adding a skill editor or changing the plugin wire protocol.

## Decisions

1. **Skills as bundled resource directories.** `Resources/Skills/<name>/SKILL.md`
   holds YAML front matter (`name`, `description`) and instructions; the build
   copies `Resources/Skills` into `Palette.app/Contents/Resources/Skills`.
   `palette skills list` prints `name - description` lines, and `palette skills
   path` prints the resolved bundled directory. Resolution checks the helper's
   sibling resources, the app bundle, the current directory and repository
   resources.

2. **Explicit named installation.** `palette skills install <name>...` requires
   at least one skill name, accepts directory or front-matter names, and copies
   into `--dir` (default `~/.agents/skills`, or `PALETTE_AGENT_SKILLS_DIR`).
   Existing targets are refused unless `--force` is passed; staging directories
   are cleaned on failure. All skills commands run locally without the app.

3. **MCP as a stdio server.** Agents configure a stdio server whose command is
   `Palette.app/Contents/Helpers/palette` with args `["mcp"]`; the four tools
   map onto existing socket methods, and Palette must be running for them.

4. **Minimal plugin tutorial.** README shows a complete `com.example.hello`
   plugin: manifest, executable Python entry, plugin-to-host `initialize`
   notification, host-to-plugin `initialize` request/response, `search` and
   `invoke` requests, permissions and secret guidance, validation, copy/git
   install, trigger use and Settings → Plugins diagnostics. It links the full
   1Password example and protocol references instead of duplicating them.

## Risks / Trade-offs

- [A skill name could escape the target directory] → CLI rejects names that are
  not safe single path components.
- [Installing over a customized skill could lose edits] → overwrite requires
  `--force`.
- [The tutorial drifts from the protocol] → it uses the same handshake and
  request shapes as the conformance tests and links the canonical references.

## Links

- [skills spec](../../../openspec/specs/skills/spec.md)
- [tasks.md](tasks.md)
