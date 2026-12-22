# Design: beta release channel and 2.x maintenance

## Context

The release workflow is triggered by `v*` tags, checks that the tag commit is
an ancestor of `origin/main`, publishes a GitHub release from a draft with the
matching `CHANGELOG.md` section, and updates `Casks/palette.rb` in
`Myleshen/homebrew-tap`. The app checks
`https://api.github.com/repos/Myleshen/palette/releases/latest` once a day and
offers `brew update && brew upgrade --cask palette`.

With 3.0.0 ready to try, the release needs two channels and a 2.x maintenance
line without changing the Homebrew tap's trust or deployment model.

## Goals / Non-Goals

**Goals:**

- A tag on `origin/main` can publish a prerelease to `palette@beta` or a stable
  release to `palette`.
- A tag on `origin/release-2.x` can publish a 2.x stable release to `palette`.
- A tag on any other commit is still refused before building.
- Beta installs discover newer prereleases (and a newer stable release), while
  stable installs keep checking only stable releases.
- Switching between casks is explicit and documented; both casks cannot be
  installed at once.

**Non-Goals:**

- A separate beta app bundle, bundle identifier, or settings/state directory.
  The same `Palette.app` / `dev.myleshen.palette` is installed by either cask.
- A channel picker in Settings.
- Automating branch creation or git/GitHub operations from the change.

## Decisions

1. **Channel is derived from the semver tag, not a separate input.** A version
   containing `-` (for example `3.0.0-beta.1`) is a prerelease; `3.0.0` is
   stable. The workflow computes this from the plist-matched version and passes
   `--prerelease` to `gh release create`. `gh release edit --draft=false`
   publishes the draft without clearing the prerelease flag. The same rule
   selects the Homebrew cask and the app's update channel.

2. **Two allowed release branches.** The ancestry check fetches `main` and
   `release-2.x` and accepts the tag commit if it is an ancestor of either;
   otherwise it fails with an error naming both branches. A 2.x tag on
   `release-2.x` is a stable release because its version has no hyphen.

3. **Homebrew casks split by channel.** Stable tags update `Casks/palette.rb`;
   prerelease tags update `Casks/palette@beta.rb`. If the beta cask is missing
   in the tap, the workflow seeds it from
   `packaging/homebrew/palette@beta.rb` and then replaces version and sha256.
   The beta cask declares `conflicts_with cask: "palette"` because both install
   the same app bundle and share its data. Switching means uninstalling one
   cask and installing the other. The deploy-key warning and behavior remain
   unchanged; `git add` stages new or modified cask files before checking the
   staged diff and committing `palette@beta: <version>` or
   `palette: <version>`.

4. **Update endpoint chosen by the running build's version.** Stable builds
   keep `/releases/latest` and ignore prereleases. Prerelease builds call
   `/releases?per_page=30`, filter drafts, and pick the highest semantic
   version including prereleases, so a final 3.0.0 supersedes 3.0.0-beta.1.
   Daily throttling, failure backoff, notification-once-per-version and cached
   availability stay as they are.

5. **One command rule in `PaletteCore`.** `UpdatePolicy.brewCommand(for:)` and
   a short copy command return `palette@beta` for prerelease versions and
   `palette` otherwise. `UpdateService` exposes the command for the installed
   version so the menu update action always uses the matching cask.

## Risks / Trade-offs

- [A prerelease tag on `main` could accidentally ship as stable if the version
  lacks a hyphen] → the version coming from the tag must match
  `Resources/Info.plist`, and `CHANGELOG.md` uses the same heading; the beta
  version always includes `-beta.N`.
- [Users with both casks installed get a conflict] → the beta cask declares
  `conflicts_with cask: "palette"` and caveats explain how to switch.
- [The `/releases` list is paginated and only the latest 30 are checked] →
  palette releases are far below that limit; 30 covers all active channels.
- [`release-2.x` missing on the remote breaks all release tags] → the branch is
  created before the workflow change is relied on; a missing branch fails
  closed rather than allowing an unintended side branch.

## Migration Plan

1. Merge the change to `main` and create `release-2.x` at the last 2.x commit.
2. Tag `v3.0.0-beta.1` on `main`; the workflow creates the GitHub prerelease and
   seeds/bumps `palette@beta` in the tap.
3. Users install `palette@beta`; stable users stay on `palette`.
4. Later 2.x fixes go to `release-2.x`, tagged `v2.26.0` etc., updating
   `palette`. Stable 3.0.0 is tagged on `main` without a hyphen and updates
   `palette`.

## Links

- [release-process spec](../../../openspec/specs/release-process/spec.md)
- [tasks.md](tasks.md)
