# Contributing

Palette is a SwiftPM macOS app: SwiftUI shell, one package, no Xcode project.

## Build and test

```sh
make test     # swift test
make          # release .app bundle at build/Palette.app
make run      # build and launch it
```

`swift test` runs the whole suite. Provider tests skip themselves when their
own external tool (`python3`, `bw`, `gh`) is missing, so a green run locally
does not prove the provider works; the manual checks for that are in
`TESTING.md`. The files plugins index and rank natively and need no tools.

## Where things live

| Path | What it is |
| --- | --- |
| `Sources/PaletteApp` | App shell: delegate, launcher window, settings, onboarding |
| `Sources/PaletteCore` | Parsing, ranking, calculator, snippets, themes, config |
| `Sources/PalettePlatform` | macOS pieces: hotkey, pasteboard, database, icons, keep-awake |
| `Sources/PaletteProviders` | One file per `/slash` provider |
| `Sources/PaletteRuntime` | External provider process, NDJSON protocol |
| `Tests/PaletteTests` | The test suite |
| `Resources/` | Info.plist, app icon, bundled themes, providers, examples |
| `Scripts/` | Icon generation |

Deeper notes: `ARCHITECTURE.md`, `PROVIDERS.md`, `THEMING.md`, `TESTING.md`,
`ARCHITECTURE-PLUGINS.md`, and the bundled agent skills under `Resources/Skills/`
(`palette` and `palette-plugin`).

## Rules of the road

- `main` takes pull requests only: a PR and a green `build` check are required,
  and force-pushes and deletions are blocked. There are no bypass actors.
  `main` carries 3.x; `release-2.x` is the maintenance branch for 2.x patches
  and minor releases. Release tags must point at a commit on `main` or
  `release-2.x`; a tag on any other branch is refused before building.
- Behaviour lives in `openspec/specs/` and is the source of truth. A code change
  — feature, fix, refactor or test-only — needs a kebab-case OpenSpec change
  under `openspec/changes/` before implementation; pure documentation edits are
  the only exception. `make specs` must pass.
- PRs do not bump the version. The maintainer sets
  `CFBundleShortVersionString`/`CFBundleVersion` and the `CHANGELOG.md` entry
  for a release before tagging it.
- User-visible changes get a `CHANGELOG.md` entry: a `## x.y.z — YYYY-MM-DD`
  heading (prereleases use `## x.y.z-beta.N — YYYY-MM-DD`) with `Added` /
  `Changed` / `Fixed` / `Verified` sections.
- New behaviour gets a test. Prefer a unit test in `Tests/PaletteTests`; the
  fake-based patterns in `KeepAwakeTests` are the model for anything touching
  system services.
- No new dependencies without a reason. The package stays small on purpose.

## Pull requests

CI runs `Scripts/release-check.sh` on every PR (incomplete OpenSpec changes
fail the check, and the pinned OpenSpec CLI tarball is integrity-checked).
Code PRs also run the `build` job: a macOS smoke subset of `swift test`
(parsing, search, updates, settings, menu, plugin and clipboard suites), not the
full suite or e2e. Docs/OpenSpec-only PRs skip `build`; full `swift test` and
`make e2e` run on release tags. Fix the red check rather than admin-merging; the
`build` check is what stands between a merge and a release.

## Releasing

**Release approval policy:**

- Prerelease builds (`-beta.N` tags) may be published automatically without
  prior approval, so Myleshen can test them.
- Stable releases are never published or promoted without Myleshen's explicit
  approval in that turn — not even for bug fixes. Do not push a stable tag, or
  promote a prerelease to stable, without it.
- New features and major rewrites always go through beta first, then stable
  only after explicit approval.
- Bug fixes may go straight to stable only after explicit approval.

1. On `main` for 3.x releases, or on `release-2.x` for 2.x patches and minor
   releases, bump `CFBundleShortVersionString` in `Resources/Info.plist` (and
   `CFBundleVersion`, which Settings shows alongside it).
2. Add the `CHANGELOG.md` entry. Its text becomes the release body.
3. Run `make specs` (`openspec validate --all --strict`) and fix anything it
   reports. Merge the PR.
4. Tag and push from `main` or `release-2.x`:

   ```sh
   git tag v3.0.0
   git push origin v3.0.0
   ```

Tagging is the release. A prerelease tag may be pushed automatically; a stable
tag may be pushed only with Myleshen's explicit approval in that turn.
`.github/workflows/release.yml` refuses a tag that is
not a semantic version matching `Resources/Info.plist` and a `CHANGELOG.md`
heading, or whose commit is not an ancestor of `origin/main` or
`origin/release-2.x`. It runs the tests, builds the app, and publishes
`Palette-<version>.zip` with the CHANGELOG entry as notes. A smoke job then
verifies the checksum, code signature, app version and build provenance.

Build metadata (`+build`) does not make a version a prerelease; a SemVer
prerelease (`-beta.1`) does. Release approval depends on the channel.
Prerelease/beta builds may be published automatically, without prior
approval, so Myleshen can test them. Stable releases must never be published
or promoted without Myleshen's explicit approval in that turn — not even for
a bug fix. New features and major rewrites always go through beta first, and
reach stable only after explicit approval. Bug fixes may go straight to
stable only after explicit approval. A prerelease publishes as a GitHub
prerelease and seeds/updates `Casks/palette@beta.rb` in
[Myleshen/homebrew-tap](https://github.com/Myleshen/homebrew-tap), committed as
`palette@beta: <version>`. A stable version publishes a normal release and
updates `Casks/palette.rb`, committed as `palette: <version>`. Both casks
declare the conflict in both directions and carry one uninstall block. On a
stable release from `main`, an older `palette@beta` cask is moved to the stable
version and checksum; a newer prerelease and a newer stable cask are never
downgraded, and an older track (for example a `2.x` tag) is marked
`--latest=false` so GitHub's latest release does not regress. Users get the
matching cask with `brew upgrade --cask palette` or
`brew upgrade --cask palette@beta`.

If the run fails before publishing, delete the tag, fix, and tag again — no
release number is burned, because nothing was published. The release job
requires the `TAP_DEPLOY_KEY` secret (the private half of an SSH deploy key with
write access to the tap) and fails before building when it is missing; the key
is written `0600` to a temporary file removed on exit, and SSH verifies GitHub's
published host keys strictly.
