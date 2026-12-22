## RENAMED Requirements

- FROM: `### Requirement: Tag must be on main`
- TO: `### Requirement: Release tag ancestry`

## MODIFIED Requirements

### Requirement: Release tag ancestry

The release workflow SHALL refuse a tag whose commit is not an ancestor of
`origin/main` or `origin/release-2.x`. `main` carries 3.x changes and
`release-2.x` carries 2.x patches and minor releases, so a tag on either branch
may publish while a tag on any other commit SHALL fail before building. The
failure message SHALL name both accepted branches.

#### Scenario: Tag on main

- **WHEN** a `v*` tag points at a commit that is an ancestor of `origin/main`
- **THEN** the release job proceeds

#### Scenario: Tag on release-2.x

- **WHEN** a `v2.26.0` tag points at a commit that is an ancestor of
  `origin/release-2.x`
- **THEN** the release job proceeds

#### Scenario: Tag on a branch

- **WHEN** a `v*` tag is pushed on a feature branch that is not on `main` or
  `release-2.x`
- **THEN** the release job fails before building and the error names `main` and
  `release-2.x`

### Requirement: Version and changelog

A release SHALL bump `CFBundleShortVersionString` and `CFBundleVersion` in
`Resources/Info.plist` and add a `CHANGELOG.md` entry before the tag. The tag
SHALL be `v<version>` and SHALL match the plist exactly. A version containing a
hyphen (for example `3.0.0-beta.1`) SHALL be treated as a prerelease; a version
without one SHALL be treated as stable.

#### Scenario: Version mismatch

- **WHEN** the tag is `v2.21.0` and the plist says `2.20.0`
- **THEN** the release workflow refuses to publish

#### Scenario: Prerelease version

- **WHEN** the tag is `v3.0.0-beta.1` and the plist says `3.0.0-beta.1`
- **THEN** the release is published as a prerelease

### Requirement: Release artefacts

The release workflow SHALL run the tests, build the app bundle, publish
`Palette-<version>.zip` and `SHA256SUMS` as a GitHub release with the CHANGELOG
entry as notes, publish prerelease versions as prereleases while preserving that
state through the draft-then-publish flow, attach GitHub build provenance, and
verify the assets after publishing.

#### Scenario: Successful release

- **WHEN** a valid stable tag is pushed
- **THEN** a published non-prerelease release holds the zip, checksums and
  provenance
- **AND** the verification job confirms checksum and signature

#### Scenario: Successful prerelease

- **WHEN** a valid prerelease tag such as `v3.0.0-beta.1` is pushed
- **THEN** the published GitHub release is marked prerelease and keeps the same
  assets and verification

### Requirement: Homebrew tap

The release SHALL update the tap cask's version and checksum: prerelease
versions update `Casks/palette@beta.rb`, seeded from the repository template
when missing; stable versions update `Casks/palette.rb`. The beta cask SHALL
use token `palette@beta` and conflict with `palette`. Installing SHALL require
one `brew trust --tap Myleshen/tap` and clear quarantine for the ad-hoc signed
app.

#### Scenario: First install

- **WHEN** a user runs `brew install --cask Myleshen/tap/palette` for the first
  time
- **THEN** Homebrew may ask to trust the tap, then installs and clears quarantine

#### Scenario: Beta cask published

- **WHEN** a prerelease tag is released and the beta cask is missing in the tap
- **THEN** CI seeds `Casks/palette@beta.rb` from the repository template, writes
  the release version and checksum, and commits `palette@beta: <version>`

#### Scenario: Stable cask published

- **WHEN** a stable tag is released
- **THEN** CI updates `version` and `sha256` in `Casks/palette.rb` and commits
  `palette: <version>`

## ADDED Requirements

### Requirement: Prerelease update channel

A prerelease build SHALL check GitHub's releases list for the highest non-draft
semantic version, including prereleases and newer stable versions, and offer an
update when newer. A stable build SHALL keep the latest stable release
endpoint. Prerelease builds SHALL use the `palette@beta` cask commands; stable
builds SHALL keep the `palette` commands. Throttling, backoff, notifications and
caching SHALL match on both channels.

#### Scenario: Beta build finds newer beta

- **WHEN** `3.0.0-beta.1` is installed and the releases list contains
  `3.0.0-beta.2`
- **THEN** the update check offers `3.0.0-beta.2`, runs
  `brew update && brew upgrade --cask palette@beta`, and copies
  `brew upgrade --cask palette@beta`

#### Scenario: Beta build finds stable release

- **WHEN** `3.0.0-beta.1` is installed and the releases list contains `3.0.0`
- **THEN** the update check offers `3.0.0` and the beta cask installs it

#### Scenario: Stable build ignores prereleases

- **WHEN** `2.25.0` is installed and only newer updates are prereleases
- **THEN** the stable build does not offer the prerelease and keeps
  `brew update && brew upgrade --cask palette` and
  `brew upgrade --cask palette`

#### Scenario: Drafts and malformed entries

- **WHEN** the releases list contains drafts or malformed entries
- **THEN** drafts are ignored, malformed entries are skipped, and the highest
  valid non-draft version is selected
