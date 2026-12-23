# Release Process Specification

## MODIFIED Requirements

### Requirement: Tag must be on main

The release workflow SHALL refuse a stable tag whose commit is not an ancestor
of `origin/main` or `origin/release-2.x`. A prerelease tag (containing `-`
after stripping `+build` metadata) SHALL be allowed when its commit is an
ancestor of any branch pushed to `origin`, so an unmerged beta PR branch can be
released; a prerelease commit that is on no pushed `origin` branch SHALL be
refused before building.

#### Scenario: Tag on a branch

- **WHEN** a stable `v*` tag is pushed on a feature branch
- **THEN** the release job fails before building

#### Scenario: Prerelease tag on a pushed beta branch

- **WHEN** `v3.1.0-beta.1` is pushed on an unmerged branch that exists on `origin`
- **THEN** the ancestry check passes and the release job continues

#### Scenario: Prerelease tag not on a pushed branch

- **WHEN** a prerelease tag points at a commit that is not an ancestor of any `origin/*` branch
- **THEN** the release job fails before building

## ADDED Requirements

### Requirement: Prerelease release track

The release workflow SHALL record track `beta` for prerelease tags, distinct
from `main` and `release-2.x`. A prerelease SHALL update only the
`palette@beta` Homebrew cask and SHALL NOT be marked as GitHub's latest
release. Existing SemVer, changelog, cask monotonicity, deploy-key,
attestation and post-release smoke checks SHALL remain in force.

#### Scenario: Prerelease updates only beta

- **WHEN** a prerelease tag publishes successfully
- **THEN** the GitHub release is a prerelease with `--latest=false` and only `Casks/palette@beta.rb` is updated

#### Scenario: Stable release guards unchanged

- **WHEN** a stable tag is pushed from `main` or `release-2.x`
- **THEN** the cask monotonic checks, stable promotion sync and build attestation still run

### Requirement: Prerelease publishing

Prerelease builds SHALL be publishable automatically with no prior approval so
the maintainer can test them. A prerelease tag SHALL carry a SemVer `-`
prerelease part; publishing it SHALL create a GitHub prerelease and update only
the `palette@beta` cask.

#### Scenario: Automatic beta publish

- **WHEN** a prerelease tag is pushed
- **THEN** the release publishes automatically as a GitHub prerelease to `palette@beta` without prior approval

### Requirement: Stable release approval

Stable releases SHALL NOT be published or promoted without Myleshen's explicit
approval in that same turn, including bug fixes. A stable tag SHALL NOT be
pushed and a prerelease SHALL NOT be promoted to stable without that approval.

#### Scenario: Stable without approval

- **WHEN** a stable release is proposed without Myleshen's approval in that turn
- **THEN** it is not published or promoted

#### Scenario: Stable with approval

- **WHEN** Myleshen gives explicit approval in that turn
- **THEN** the stable release may be published

### Requirement: Beta-first release sequencing

New features and major rewrites SHALL always ship through a beta first, then
stable only after explicit approval. Bug fixes MAY go straight to stable only
after explicit approval; without it they SHALL go through beta first.

#### Scenario: New feature or rewrite

- **WHEN** a new feature or major rewrite is ready
- **THEN** it ships as a prerelease first, and stable only after explicit approval

#### Scenario: Bug fix

- **WHEN** a bug fix is ready
- **THEN** it goes to stable only with explicit approval in that turn, otherwise through beta
