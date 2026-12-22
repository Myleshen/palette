# Design: audit hardening sweep

## Context

Palette releases from `v*` tags on `main` (3.x) or `release-2.x` (2.x), updates
two Homebrew casks in `Myleshen/homebrew-tap`, and gates PRs on a `build` check
that skips docs/OpenSpec-only changes. The audit found edge cases where the
gates could be bypassed, downgraded or silently skipped, plus runtime trust
boundaries that were either implicit or undocumented.

## Goals / Non-Goals

**Goals:**

- Make CI change detection injection-safe and fail closed.
- Keep GitHub releases and both Homebrew casks monotonic and mutually
  conflicting.
- Fail release credentials early and verify SSH host keys and published
  artifacts.
- Remove unpinned tool execution from the release check.
- Make OpenSpec validation, scripts and dead-file cleanup reliable.
- Harden runtime security, data integrity, concurrency and performance across
  the app, plugins, providers, CLI and skills.

**Non-Goals:**

- Adding new release channels, changing cask names, or rewriting the tap.
- Replacing ad-hoc signing or notarization.

## Decisions

1. **CI metadata as data.** `github.base_ref` and `github.event_name` enter
   the filter step through `env:` and are quoted in bash. A failed
   `git diff --name-only` exits non-zero instead of defaulting to `code=false`,
   so the required `build` check cannot be skipped by a diff error. The code
   filter includes `packaging/` and the smoke filter includes the update,
   settings, menu, plugin and clipboard suites.

2. **SemVer and track guards.** The release version must match a SemVer regex
   and `Resources/Info.plist`, and `CHANGELOG.md` must have a matching `##`
   heading. Prerelease detection strips `+build` metadata first. Before
   publishing, the workflow compares the tag with the other branch's plist and
   passes `--latest=false` for prereleases or when another branch has a newer
   version, on both create and edit.

3. **Monotonic casks and promotion sync.** `packaging/homebrew/palette.rb`
   mirrors the beta template with `conflicts_with cask: "palette@beta"` and a
   single uninstall block. The workflow seeds missing casks from templates,
   patches legacy tap casks (reverse conflict, duplicate `uninstall quit`),
   skips any cask whose current version is newer than the tag, and on a stable
   release from `main` moves an older beta cask to the stable version/checksum
   while leaving a newer prerelease untouched. No automated command uses
   `--zap`.

4. **Fail-fast credentials and pinned SSH.** A preflight step after version
   resolution fails when `TAP_DEPLOY_KEY` is absent, before building or
   publishing. The key is written `0600` to a temp file removed by a trap, and
   SSH uses a temp `known_hosts` containing GitHub's published ed25519, ECDSA
   and RSA host keys with `StrictHostKeyChecking=yes`.

5. **Verify published artifacts.** The smoke job gets `attestations: read`,
   verifies `SHA256SUMS`, runs `gh attestation verify` on the zip, checks
   `codesign --verify --deep --strict`, and confirms the app's
   `CFBundleShortVersionString` matches the tag.

6. **Integrity-checked release tooling.** `Scripts/release-check.sh` keeps
   using a locally installed `openspec` when present; otherwise it downloads
   the pinned 2.2.0 tarball, checks its embedded SHA-512 SRI, and installs it
   with `npm install --ignore-scripts` in a temp directory. Validation output
   is no longer filtered for config warnings.

7. **Runtime hardening boundaries.** Socket actions resolve rows only from the
   host cache or panel state, reject caller-supplied row fields and refuse
   executing actions. Plugin rows drop `run`/`openPathWith` actions unless the
   plugin declared and was granted `terminal`. Plugin secrets are AES-GCM
   sealed with a `0600` key beside `plugins.db` (legacy plaintext migrates on
   read). Clipboard defaults ignore 1Password, Bitwarden desktop, Apple
   Passwords and Keychain Access. Update and switch commands launch a detached
   `0700` zsh runner under the state directory, which logs to `update.log`,
   removes itself on exit, reopens Palette on success and posts a failure
   notification otherwise.

## Risks / Trade-offs

- [A tag on an older commit can be refused or marked non-latest] → comparing
  against both branch plists is intentional; a newer version must stay latest.
- [A missing deploy key now blocks a release] → fail-fast happens before build
  and publish so no half-released tag is left behind.
- [Local `openspec` version may differ from the pinned CI version] → local
  installs remain the offline path; CI always verifies the pinned tarball.
- [Legacy plugin secrets are plaintext until read] → reads migrate them in
  place; deleting the key file makes existing sealed values unreadable.

## Links

- [release-process spec](../../../openspec/specs/release-process/spec.md)
- [security spec](../../../openspec/specs/security/spec.md)
- [clipboard spec](../../../openspec/specs/clipboard/spec.md)
- [tasks.md](tasks.md)
