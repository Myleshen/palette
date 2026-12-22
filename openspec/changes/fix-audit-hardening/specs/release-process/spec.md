## ADDED Requirements

### Requirement: CI changed-file detection

CI SHALL pass pull-request metadata to shell steps through quoted environment
variables and SHALL fail closed when the changed-file diff cannot be computed.
Changes under `packaging/` SHALL count as code, only docs/OpenSpec-only pull
requests SHALL skip the macOS smoke job, and the smoke filter SHALL include
the update, settings, menu, plugin and clipboard suites.

#### Scenario: Packaging change runs the build

- **WHEN** a pull request changes only `packaging/homebrew/palette.rb`
- **THEN** the changes job reports code and the required build runs

#### Scenario: Diff failure fails closed

- **WHEN** `git diff` against the base branch fails
- **THEN** the changes job exits non-zero with an error instead of setting code=false

#### Scenario: Crafted branch name is data

- **WHEN** a pull request branch or base ref contains shell metacharacters
- **THEN** the filter treats it as a quoted ref value and does not execute it

#### Scenario: Docs-only pull request

- **WHEN** a pull request changes only Markdown or `openspec/` files
- **THEN** the changes job reports code=false and skips the smoke build

### Requirement: Release version and track guards

A release tag SHALL be a semantic version matching `Resources/Info.plist` and a
`CHANGELOG.md` heading. Build metadata SHALL NOT make a version a prerelease.
An older track SHALL NOT overwrite a newer stable cask, a newer beta cask, or
GitHub's latest release.

#### Scenario: Build metadata is stable

- **WHEN** the tag is `v3.0.0+build.1` and the plist matches
- **THEN** the release is treated as stable, not a prerelease

#### Scenario: Invalid semantic version

- **WHEN** the tag is not a semantic version
- **THEN** the release workflow fails before building

#### Scenario: Missing changelog heading

- **WHEN** `CHANGELOG.md` has no `## <version>` section for the tag
- **THEN** the release workflow fails before building

#### Scenario: Older maintenance tag

- **WHEN** a `v2.26.0` tag is released while `origin/main` has `3.0.0-beta.1`
- **THEN** the release is marked `--latest=false` and the stable cask is not downgraded

### Requirement: Homebrew cask conflict and promotion

Both casks SHALL declare the conflict in both directions and SHALL contain one
`uninstall quit` block. A stable release SHALL seed `Casks/palette.rb` from the
repository template when missing, update it monotonically, and on `main` move
an older `palette@beta` cask to the stable version and checksum without
downgrading a newer prerelease.

#### Scenario: Stable cask missing

- **WHEN** a stable tag is released and `Casks/palette.rb` is absent
- **THEN** CI seeds it from `packaging/homebrew/palette.rb`, writes version and checksum, and commits it

#### Scenario: Stable promotion syncs beta

- **WHEN** `3.0.0` is released on `main` and `palette@beta` is at `3.0.0-beta.2`
- **THEN** both casks are updated to `3.0.0` with the stable checksum

#### Scenario: Newer beta is kept

- **WHEN** a stable tag is older than the beta cask's prerelease version
- **THEN** the beta cask version and checksum are not downgraded

#### Scenario: Legacy tap cask is repaired

- **WHEN** the tap's `Casks/palette.rb` lacks the reverse conflict or repeats the uninstall block
- **THEN** the next cask update adds `conflicts_with cask: "palette@beta"` and keeps one uninstall block

### Requirement: Release credentials and verification

The release workflow SHALL fail before building or publishing when
`TAP_DEPLOY_KEY` is missing, SHALL keep the key out of logs, remove temporary
key files on exit, and verify GitHub's pinned SSH host keys. The post-release
job SHALL verify checksum, code signature, app version and build provenance.

#### Scenario: Missing deploy key

- **WHEN** `TAP_DEPLOY_KEY` is empty
- **THEN** the release job fails before building and the error names the secret

#### Scenario: Strict host key checking

- **WHEN** the cask job connects to GitHub over SSH
- **THEN** SSH verifies the host against pinned GitHub keys with strict checking and the temp key is removed on exit

#### Scenario: Published artifact verification

- **WHEN** a release is published
- **THEN** the smoke job verifies checksums, `gh attestation verify`, deep code signature and the app version matching the tag

### Requirement: Release check tooling integrity

`Scripts/release-check.sh` SHALL use a locally installed `openspec` when
present and otherwise download the pinned `@fission-ai/openspec@2.2.0` tarball,
verify its SHA-512 SRI before installation, install it with scripts disabled,
and fail on mismatch or missing tools. It SHALL report incomplete changes and
validation failures without filtering config warnings.

#### Scenario: Tampered tarball

- **WHEN** the downloaded tarball's SHA-512 does not match the pinned SRI
- **THEN** the script exits non-zero before extracting or running it

#### Scenario: Local install offline

- **WHEN** an `openspec` executable is on `PATH`
- **THEN** the script uses it without downloading a tarball

#### Scenario: Incomplete change

- **WHEN** an active OpenSpec change has unchecked tasks
- **THEN** the script prints the change task count and exits non-zero

### Requirement: Release helper script hygiene

Local verification scripts SHALL clean up temporary directories and child
processes on exit and failure, SHALL guard recursive removal against empty
paths, and SHALL pass ShellCheck with no findings.

#### Scenario: Interrupted live harness

- **WHEN** the live harness exits through its finalizer or an error
- **THEN** it stops started processes, removes the temporary work directory unless kept, and runs cleanup once

#### Scenario: Evidence failure status

- **WHEN** the image variance checker exits non-zero
- **THEN** the evidence script marks the scenario failed using the command status directly

### Requirement: Detached update runner

Update and channel-switch commands SHALL run in a detached background script
under the state directory so Homebrew's cask uninstall cannot kill the update.
The script SHALL use the exact command from the update policy, reopen Palette on
success, post a failure notification naming the log path on failure, and remove
itself on exit.

#### Scenario: Homebrew quits Palette during update

- **WHEN** Homebrew uninstalls the cask while the update command is running
- **THEN** the detached script survives, finishes the install and reopens Palette

#### Scenario: Update failure

- **WHEN** the Homebrew command exits non-zero
- **THEN** the script posts a failure notification naming the update log and removes itself

#### Scenario: Copy command

- **WHEN** the user copies the update command
- **THEN** it remains the plain Homebrew command without the detached wrapper

### Requirement: Release approval policy

Prerelease and beta builds MAY be published automatically without prior
approval so Myleshen can test them. A stable release SHALL NOT be published or
promoted, even for a bug fix, without Myleshen's explicit approval in that
turn. New features and major rewrites SHALL go through beta first and reach
stable only after explicit approval. Bug fixes SHALL go straight to stable
only after explicit approval.

#### Scenario: Prerelease publishes automatically

- **WHEN** a prerelease tag such as `v3.1.0-beta.1` is pushed
- **THEN** the release workflow may publish it and update `palette@beta`
  without prior approval

#### Scenario: Stable requires approval

- **WHEN** a stable tag is pushed without Myleshen's explicit approval in that turn
- **THEN** the release is not published or promoted to the stable cask

#### Scenario: Feature or rewrite goes beta first

- **WHEN** a new feature or major rewrite is ready to ship
- **THEN** it is published to beta first and reaches stable only after explicit approval

#### Scenario: Bug fix goes to stable

- **WHEN** a bug fix is ready to ship to stable
- **THEN** it may go straight to stable only after Myleshen's explicit approval in that turn
