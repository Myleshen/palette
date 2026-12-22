# Tasks

- [x] 1.1 Quote the `rules.specs` scalar in `openspec/config.yaml` and confirm
      the YAML parses as an array of strings.
- [x] 1.2 Harden `.github/workflows/ci.yml`: pass ref and event through env,
      fail closed on diff errors, include `packaging/` in the code filter, and
      expand the smoke test filter.
- [x] 1.3 Harden `.github/workflows/release.yml`: SemVer and changelog
      validation, `--latest=false` for older tracks and prereleases, stable and
      beta cask monotonic guards, promotion sync, deploy-key preflight, strict
      pinned GitHub SSH host keys with key cleanup, and signature/version/
      provenance verification in the smoke job.
- [x] 1.4 Add `packaging/homebrew/palette.rb` with the reverse conflict and
      single uninstall block; patch existing tap casks safely in the workflow.
- [x] 1.5 Pin the `@fission-ai/openspec@2.2.0` tarball SHA-512 SRI in
      `Scripts/release-check.sh`, verify before a script-disabled npm install,
      and stop filtering config warnings.
- [x] 1.6 Fix ShellCheck findings in `Scripts/e2e-live.sh` and
      `Scripts/evidence.sh`; confirm `Scripts/layout-check.sh` is clean.
- [x] 1.7 Extend `.gitignore`, delete verified empty `Placeholder.swift` files,
      and verify `Tests/Evidence` is not a byte-for-byte duplicate before
      leaving it in place.
- [x] 1.8 Update `README.md`, `PROVIDERS.md`, `ARCHITECTURE-PLUGINS.md`,
      `TESTING.md`, `CONTRIBUTING.md`, `packaging/homebrew/README.md` and
      `CHANGELOG.md` for the hardening and runtime changes.
- [x] 1.9 Verify the parallel runtime hardening changes (default clipboard
      exclusions, config diagnostics, socket action trust, plugin action
      permissions, encrypted plugin secrets, detached update runner, URL/Ask
      safety) with the Swift build and tests; the orchestrator owns this
      verification.
- [x] 1.10 Run full `swift test`, `make specs`, `Scripts/release-check.sh`,
      layout checks (including refreshing stale `Tests/Snapshots/settings-14.png`),
      and mark the remaining tasks `[x]` after verification.
