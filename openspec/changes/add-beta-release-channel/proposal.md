# Add beta release channel and 2.x maintenance branch

## Why

Palette 3.0.0 is a large feature release (provider/plugin platform, CLI,
socket, MCP) and the maintainer wants users to try it as a beta before it
becomes the stable cask. At the same time, 2.x users still need patches and
minor releases from a maintained branch.

Today the release workflow only publishes from `main`, always updates the
stable `palette` Homebrew cask, and the app only checks GitHub's
`/releases/latest` endpoint, which ignores prereleases. That leaves no way to
publish 3.0.0-beta.1 without shipping it as stable, no way to cut 2.x releases
after `main` moves to 3.x, and no way for a beta install to discover newer beta
or stable updates.

## What changes

- `main` carries 3.x development; prerelease tags from `main` publish GitHub
  prereleases and update the `palette@beta` cask. Stable tags publish normal
  releases and update `palette`.
- A `release-2.x` maintenance branch carries 2.x patches and minor releases;
  tags pushed from it publish normal releases and update the stable `palette`
  cask. The release workflow accepts a tag whose commit is on `main` or
  `release-2.x` and refuses side branches.
- A new `packaging/homebrew/palette@beta.rb` template seeds the beta cask in the
  tap when missing. The cask token is `palette@beta`, it conflicts with the
  stable `palette` cask, and it is updated only by prerelease tags.
- Prerelease builds (installed version contains a semver prerelease part) check
  GitHub's releases list for the highest non-draft version, including
  prereleases and newer stable releases, and offer the `palette@beta` upgrade
  command. Stable builds keep the `/releases/latest` endpoint and the
  `palette` cask.
- Version and docs move to `3.0.0-beta.1` (build 103), with README,
  CONTRIBUTING, Homebrew packaging notes and CHANGELOG explaining both
  channels, how to switch, and the `release-2.x` maintenance branch.

## Out of scope

- Changing the Settings UI text or snapshot files.
- Automating creation of the `release-2.x` branch, merging PR #73, tagging, or
  updating the Homebrew tap from this change.
- Historical release processes or 2.x feature work.
- Migrating or archiving existing active OpenSpec changes.

## Capabilities

### Modified Capabilities

- `release-process`: release tag ancestry allows `main` or `release-2.x`;
  prerelease tags publish GitHub prereleases and update `palette@beta` while
  stable tags update `palette`; prerelease app builds check the releases list
  and use the beta cask upgrade command.
