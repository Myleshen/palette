# Add provider 1000-entry scale tests

## Why

- No test exercises providers at 1000 entries, so rankings, caps, caches and
  shell-out parsing are only checked on tiny fixtures.
- `TESTING.md` referenced a non-existent `PerformanceTests` target and stale
  5k clipboard and `/neo` budgets, so the documented budgets did not match what
  `swift test` runs.
- Several providers had no seam for isolated high-volume testing: git roots and
  repo cap were hard-coded, ports always spawned `/usr/sbin/lsof`, the app
  index roots were fixed, SSH read the real `~/.ssh/config` and Bitwarden had no
  session injection.

## What changes

- Add minimal injectable seams with unchanged defaults: `GitProvider` roots and
  `maxRepos`, `PortProvider` command runner plus PATH-resolved `lsof`,
  `AppIndex` roots, `SSHProvider` config URL, and an optional initial Bitwarden
  session. Atlas defaults follow `PALETTE_HOME` through `PalettePaths`.
- Add shared `ScaleFixtures` that build one temp workspace with 1000-entry
  fixtures for every provider (1000 files, 60 real git repos with 1020 dirty
  files, a 10-worktree repo, 1000 clipboard rows via `insertClipboard`, fake
  tool payloads, 1000 apps, 1000 Atlas entries, theme TOMLs, TOMLs, SSH hosts,
  cheatsheets, screenshots, emoji catalog and external NDJSON provider) and
  clean it up after the run.
- Add `ProviderScaleTests` covering result counts, ranking paths, cold/warm
  cache timing, registry 300 ms global search with zero timed-out providers,
  and bound `/trigger` searches under 10 s, with loose CI-safe budgets.
- Add local-only `make e2e-scale` / `Scripts/e2e-scale.sh`: sandbox home,
  `CFFIXED_USER_HOME`, `PALETTE_*` dirs and fake binaries on `PATH`; seed the
  same scale data; launch `build/Palette.app` per provider with `PALETTE_SCRIPT`
  assertions and dumps/snapshots; print a PASS/FAIL/SKIP table with timings;
  verify no surviving process, unchanged real configs and sandbox cleanup.
- Update `TESTING.md`: remove the stale `PerformanceTests` and 5k claims,
  document the shared fixtures, measured budgets and `make e2e-scale`.

## Out of scope

- Fixing performance regressions found by the suite; budgets are loose and
  results are reported, not tuned.
- Running `e2e-scale` in CI or adding new production settings.
- Version bump, CHANGELOG entry, PR, tag or release work.

## Capabilities

- `e2e-testing`: provider 1000-entry scale suite and local app-level scale
  harness.
