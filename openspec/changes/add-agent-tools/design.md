# Design: agent tools, plugin authoring and prerelease branch tags

## Context

Palette 3.0.0 shipped a `palette` CLI, Unix socket and MCP server with search,
action, clipboard and theme tools, plus plugins that speak JSON-RPC over stdio.
The 3.1.0-beta.1 work adds managed app surfaces for agents, a trust boundary
for mutations, plugin authoring helpers, and a way to release an unmerged beta
PR branch without weakening stable release checks.

## Goals / Non-Goals

**Goals:**

- Let agents read and mutate snippets, bookmarks, web apps and cron through
  one policy with visible approvals and an audit trail.
- Keep policy mutation strictly local so an agent cannot escalate itself.
- Make plugin creation and testing fast without touching real user data.
- Release prerelease tags from pushed branches while keeping stable tags
  restricted to `main` and `release-2.x`.

**Non-Goals:**

- Sandboxing plugins or adding new plugin capabilities.
- Changing stable cask promotion, `--latest` rules for stable releases, build
  attestation or smoke verification.
- Exposing policy mutation over the socket or MCP.

## Decisions

1. **Local policy with default read-only access.** `agent-policy.json` and
   `agent-audit.jsonl` live in the Palette state directory (`0600` files in a
   `0700` directory); the audit rotates at 1 MiB to `.1`. Read-only
   capabilities are allowed by default; mutating and `cron.run` capabilities
   require an approval prompt (Allow Once / Always Allow / Deny / Always Deny)
   or a local `palette agent allow <capability>` grant. `deny` forces denial
   and `revoke` clears a grant or deny. `palette agent list` and
   `palette agent audit` are read-only; only the local CLI mutates policy.

2. **Denial and audit semantics.** Denied calls return JSON-RPC `-32001`.
   Approval prompts show the self-reported client label and a warning. Every
   tool call is audited with client label/version (an audit label, not
   identity), method, capability, decision, outcome and target or error.

3. **App-surface CLI and MCP.** `snippets`, `bookmarks`, `webapps` and `cron`
   commands operate through the running app on `snippets.toml`,
   `bookmarks.toml`, web apps in SQLite and `cron.toml`; each prints its
   `--json` option in usage. MCP adds `palette_snippets`, `palette_bookmarks`,
   `palette_webapps`, `palette_cron` and read-only `palette_agent`
   (`op: list|audit`, optional `limit`). Policy mutation is not an MCP tool.

4. **Plugin authoring helpers.** `palette plugins new` scaffolds a valid plugin
   directory (`plugin.toml`, executable `main.py` or Swift template wrapper,
   README), validates the manifest, defaults to the plugins directory, supports
   `--name`, `--template`, `--dir` and `--force`, and never installs or launches
   the plugin. `palette plugins test` validates the manifest, runs the handshake
   plus search/invoke, reports declared versus granted permissions, denies host
   service calls by default (`-32001`), uses a temporary `PALETTE_CONFIG_DIR`
   without touching `plugins.db`, real config or secrets, and bounds output and
   timeout. Existing `validate` and `install` stay unchanged.

5. **Prerelease tags on pushed branches.** The release workflow classifies a tag
   as prerelease when it contains `-` after stripping `+build`. Stable tags
   still must be ancestors of `origin/main` or `origin/release-2.x`. Prerelease
   tags fetch all `origin` heads and pass when the tag commit is an ancestor of
   any pushed `origin/*` branch. Version resolution records `track=beta` for
   prereleases; they continue to update only `palette@beta` and never mark a
   release latest. Existing SemVer, changelog, cask monotonicity, deploy-key,
   attestation and smoke checks are preserved. The release approval policy
   allows prereleases to publish automatically without prior approval; stable
   releases are never published or promoted without Myleshen's explicit
   approval in that turn, including bug fixes; new features and major rewrites
   always ship through beta first, then stable only after explicit approval;
   bug fixes may go straight to stable only after explicit approval. CI's smoke
   filter adds `AgentPolicyTests`, `SnippetStoreTests`, `PluginAuthoringTests`,
   `AppAgentToolsTests`, `PaletteCLITests` and `PaletteMCPTests`.

6. **Version and docs.** `Resources/Info.plist` moves to `3.1.0-beta.1`
   (`CFBundleVersion` 105), the plugin host fallback version matches, and
   `CHANGELOG.md`, `README.md`, `PROVIDERS.md` and the bundled skills describe
   the new surfaces and the `-32001` recovery path.

## Risks / Trade-offs

- [An agent could self-escalate if policy were socket-accessible] → policy
  mutation exists only in the local CLI; socket and MCP expose only read-only
  `agent list|audit`.
- [Audit labels are self-reported, not identity] → audit entries and approval
  prompts say so; the local user remains the authority for grants.
- [A prerelease tag could be pushed from an arbitrary stale branch] → the tag
  commit must still be an ancestor of a pushed `origin` branch, and
  prereleases only update `palette@beta` and never `latest`.
- [Test harness could touch real plugin data] → it uses a temporary
  `PALETTE_CONFIG_DIR`, default-denies host calls and never opens `plugins.db`
  or real config/secrets.

## Links

- [agent-tools spec](specs/agent-tools/spec.md)
- [plugin-authoring spec](specs/plugin-authoring/spec.md)
- [release-process spec](specs/release-process/spec.md)
- [tasks.md](tasks.md)
