# Tasks

- [x] 1.1 Add injectable seams with unchanged defaults: `GitProvider` roots and
      `maxRepos`, `PortProvider` command runner and PATH-resolved `lsof`,
      `AppIndex` roots, `SSHProvider` config URL, optional initial Bitwarden
      session, and `PALETTE_HOME`-aware Atlas defaults.
- [x] 1.2 Add shared `ScaleFixtures` with 1000-entry fixtures for every
      provider, built once per run and cleaned up after the class.
- [x] 1.3 Add CI-safe `ProviderScaleTests`: per-provider counts and cold/warm
      timings, paths fd+fzf/ranking, clipboard, git, GitHub JSON, Atlas, emoji,
      themes, bookmarks/snippets/commands, external NDJSON, apps, SSH,
      cheatsheets, screenshots, port/docker/zellij/Bitwarden/project fakes and
      registry 300 ms/10 s budgets.
- [x] 1.4 Add `Scripts/e2e-scale.sh` and `make e2e-scale`: sandboxed app launch
      per provider, seeded 1000-entry fixtures, fake binaries on `PATH`,
      PASS/FAIL/SKIP table with timings, leak/real-config/cleanup checks.
- [x] 1.5 Update `TESTING.md`: remove stale `PerformanceTests`/5k claims,
      document fixtures, budgets, measured results and `make e2e-scale`.
- [x] 1.6 Add the `e2e-testing` spec delta and validate with
      `openspec validate --all --strict`.
- [x] 1.7 Run `swift build` (0 warnings), `swift test`, and `make e2e-scale`;
      report the actual results and commit locally.
