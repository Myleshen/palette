# Harden release, CI, packaging and audit findings

## Why

The audit found release and CI paths that could be skipped or abused: CI
interpolated untrusted pull-request metadata into a shell command, ignored
`packaging/` changes and treated a failed diff as "no code changed"; the
release workflow could downgrade the stable cask and GitHub latest release from
an older maintenance tag, failed to seed or reconcile the stable cask, treated
build metadata as a prerelease, and silently skipped the tap update when the
deploy key was missing. The release check also ran an unpinned `npx` package,
the OpenSpec config silently dropped its spec rules, local scripts left
ShellCheck findings and dead placeholder files remained. Parallel runtime
hardening also needs documented trust boundaries for socket actions, plugin
actions, plugin secrets and default clipboard exclusions.

## What changes

- CI passes `github.base_ref` and `github.event_name` through step environment
  variables, fails closed when the changed-file diff cannot be computed,
  treats `packaging/` changes as code, and expands the smoke test filter for
  the update, settings, menu, plugin and clipboard suites.
- The release workflow validates SemVer (build metadata does not make a
  prerelease), requires a matching `CHANGELOG.md` heading, refuses to downgrade
  the stable or beta cask, marks older-track releases `--latest=false`, fails
  fast when `TAP_DEPLOY_KEY` is missing, pins GitHub's SSH host keys, cleans up
  temporary key files, and verifies checksum, signature, app version and build
  provenance after publishing.
- A stable cask template is added; both casks declare the conflict in both
  directions with one `uninstall quit` block; existing tap casks are patched
  safely; stable promotion on `main` moves an older beta cask to the stable
  version and checksum without downgrading a newer prerelease.
- `Scripts/release-check.sh` uses a local `openspec` when present, otherwise
  downloads the pinned `@fission-ai/openspec@2.2.0` tarball, verifies its
  SHA-512 SRI and installs it with scripts disabled; config warnings are no
  longer filtered.
- `openspec/config.yaml` quotes the `rules.specs` scalar so the rules apply.
  `Scripts/e2e-live.sh` and `Scripts/evidence.sh` are ShellCheck clean, empty
  placeholder files are deleted, `.gitignore` covers local databases and build
  artifacts, and docs/changelog describe the hardening and runtime changes.
- Update and channel-switch commands run in a detached background script that
  survives Homebrew's cask quit, reopens Palette on success and logs failures.
- Runtime hardening covers socket and plugin action permissions, encrypted
  plugin secrets, safe URL and Ask image handling, bounded provider buffers and
  caches, default clipboard exclusions, safer settings/cron/theme data writes,
  and off-main work for layout, preview, annotation and update flows.

## Out of scope

- Regenerating layout snapshots (including the stale `settings-14.png`) or
  editing the external `homebrew-tap` repository.
- Archiving existing OpenSpec changes or altering prior update-channel work.

## Capabilities

### Modified Capabilities

- `release-process`: fail-closed CI change detection, SemVer/track guards,
  cask conflict and promotion rules, release credential and verification
  requirements, and integrity-checked release tooling.
- `security`: CI/release trust boundaries, socket action trust, plugin
  executing-action permissions, encrypted plugin secrets and default clipboard
  exclusions.
- `clipboard`: default ignored password-manager apps and invalid
  `ignored_apps` diagnostics.
