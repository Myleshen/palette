# Tasks

- [x] 1.1 Implement the local agent operations policy, approval prompt and
      rotating audit log (`agent-policy.json`, `agent-audit.jsonl`; 0600 in
      0700; 1 MiB rotation to `.1`) with `palette agent list|allow|deny|revoke|audit`
      and `-32001` denial semantics, keeping policy mutation local CLI only.
- [x] 1.2 Add socket/CLI app surfaces for snippets (`snippets.toml`), bookmarks
      (`bookmarks.toml`), web apps (SQLite) and cron (`cron.toml`), with
      `--json` usage and Palette-not-running exit behaviour.
- [x] 1.3 Add MCP tools `palette_snippets`, `palette_bookmarks`,
      `palette_webapps`, `palette_cron` and read-only `palette_agent`
      (`op: list|audit`, optional `limit`); do not expose policy mutation.
- [x] 1.4 Add `palette plugins new` scaffolding (`--name`, `--template
      python|swift`, `--dir`, `--force`) and `palette plugins test` harness
      (`--query`, `--action`, `--allow`, `--timeout`) with isolated temporary
      config and default-denied host calls; keep validate/install unchanged.
- [x] 1.5 Bump `Resources/Info.plist` to `3.1.0-beta.1` / build 105 and update
      the plugin host version fallback.
- [x] 1.6 Update `.github/workflows/release.yml` so prerelease tags pass on any
      pushed `origin/*` branch, stable tags still require `main`/`release-2.x`,
      track `beta` is distinct, prereleases update only `palette@beta` and
      never latest, and all existing monotonic/attestation/smoke checks remain.
- [x] 1.7 Add the new agent, snippet, plugin authoring, app tools, CLI and MCP
      suites to the CI smoke filter without regressing existing fixes.
- [x] 1.8 Update `CHANGELOG.md`, `README.md`, `PROVIDERS.md`,
      `Resources/Skills/README.md`, `Resources/Skills/palette/SKILL.md` and
      `Resources/Skills/palette-plugin/SKILL.md`.
- [x] 1.9 Run `openspec validate --all --strict`, YAML syntax checks for both
      workflows and `plutil -lint Resources/Info.plist`.
- [x] 1.10 Orchestrator: run Swift build/tests and end-to-end checks, mark tasks
      checked after verification, open the PR, push the beta tag and verify the
      beta release.
