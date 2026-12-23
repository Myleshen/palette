# Homebrew

Palette ships as two Casks from the public tap
`https://github.com/Myleshen/homebrew-tap`:

- `palette` — stable releases (`main` stable tags and `release-2.x` 2.x releases)
- `palette@beta` — prereleases from `main` (versions with a hyphen, such as
  `3.0.0-beta.1`)

Both casks install the same `Palette.app` and share its data, so they conflict
and only one can be installed at a time. Each cask declares the conflict in both
directions (`conflicts_with cask: "palette"` in `palette@beta.rb` and
`conflicts_with cask: "palette@beta"` in `palette.rb`) and carries one
`uninstall quit` block. It is ad-hoc signed, not notarized, so there is no Apple
Developer subscription involved. Homebrew applies the quarantine flag to
downloads, so the cask removes it in `postflight`; otherwise Gatekeeper would
refuse the unnotarized app.

Homebrew treats third-party taps as untrusted: a first install may need
`brew trust --tap Myleshen/tap` before the cask will load.

Install stable or beta:

```sh
brew install --cask Myleshen/tap/palette
brew install --cask Myleshen/tap/palette@beta
```

Switch between channels by uninstalling one cask and installing the other:

```sh
brew uninstall --cask palette
brew install --cask Myleshen/tap/palette@beta

brew uninstall --cask palette@beta
brew install --cask Myleshen/tap/palette
```

Palette's Settings → General → **Updates** → **Release channel** picker runs the
same switch in a detached background script and never passes `--zap`. Because
both casks declare `uninstall quit: "dev.myleshen.palette"`, Homebrew's
uninstall quits Palette; the detached script survives that, finishes the
install or upgrade, and reopens Palette when Homebrew exits successfully. A
failure posts a notification naming the log at
`~/.local/state/palette/update.log` (the runner script is removed on exit). The
same runner handles same-channel updates from the menu and Settings, and Copy
Update Command still copies the plain command for manual use.

Remove completely (data plus a clean slate; the privacy grants still need the
two `tccutil reset` commands from the main README):

```sh
brew uninstall --cask --zap palette        # or palette@beta
```

Upgrades:

```sh
brew upgrade --cask palette        # stable
brew upgrade --cask palette@beta   # beta
```

The selected release channel follows the installed build by default and can be
changed in Settings → General → **Updates** → **Release channel**
(`[updates] channel = "stable"` or `"beta"`). Beta accepts prereleases and
chooses the highest semantic version from the releases list; stable checks
`/releases/latest` and rejects prereleases. When a target is on the other
channel, Palette offers a Switch action that runs
`brew uninstall --cask <installed> && brew install --cask Myleshen/tap/<target>`
without `--zap`; same-channel updates run `brew update && brew upgrade --cask
palette` or `palette@beta`, and copy variants omit `brew update && `.

## Publishing a release

Prerelease tags (`-beta.N`) may be published automatically without prior
approval so the maintainer can test them. Stable releases, and stable cask
updates, happen only with Myleshen's explicit approval in that turn — never
publish or promote stable without it, even for a bug fix. New features and
major rewrites always go through beta first, then stable only after explicit
approval; bug fixes may go straight to stable only after explicit approval.

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in
   `Resources/Info.plist`.
2. Add the release to `CHANGELOG.md`.
3. Merge the PR, then push a tag from `main` (3.x) or `release-2.x` (2.x
   patches and minor releases):

   ```sh
   git tag v<version>
   git push origin v<version>
   ```

4. CI does the rest: `swift test`, `make app`, `dist/Palette-<version>.zip`,
   the GitHub release (CHANGELOG entry as notes; prereleases are marked
   prerelease), the cask update, and a smoke job that verifies checksums,
   deep code signature, app version and build provenance.

Prerelease/beta builds may be published automatically without prior approval
so they can be tested. Stable cask updates (`Casks/palette.rb`) and stable
promotions happen only with Myleshen's explicit approval in that turn — never
automatically, even for bug fixes. New features and major rewrites go through
beta first and reach stable only after explicit approval; bug fixes may go
straight to stable only after explicit approval.

The workflow validates the version as SemVer and against
`Resources/Info.plist` and `CHANGELOG.md`. Build metadata (`+build`) does not
make a prerelease; a version with a SemVer prerelease part (`-beta.1`) updates
`Casks/palette@beta.rb` (committed as `palette@beta: <version>`), and a stable
version updates `Casks/palette.rb` (committed as `palette: <version>`). Both
files are written in the tap only. The templates live in this repo at
`packaging/homebrew/palette.rb` and `packaging/homebrew/palette@beta.rb`; if a
cask is missing in the tap, CI seeds it from its template before replacing the
`version` and `sha256` placeholders. Existing tap casks are patched to carry
the reverse `conflicts_with` and a single `uninstall quit` block.

The workflow never downgrades a cask or GitHub's latest release: a stable tag
older than the current stable cask is skipped, a prerelease older than the
current beta cask is skipped, and an older track (for example a `2.x` tag while
`main` is on 3.x) is published with `--latest=false`. When a stable release is
tagged on `main` and `palette@beta` is older than the stable version, CI moves
the beta cask to the new stable version and checksum; a newer beta prerelease is
left alone.

The release job requires the `TAP_DEPLOY_KEY` secret (the private half of an
SSH deploy key with write access to the tap) and fails before building or
publishing when it is missing. The key is written `0600` to a temporary file
removed by a trap, and SSH verifies GitHub's published host keys against a
temporary `known_hosts` with strict host-key checking. `Scripts/release-check.sh`
uses a local `openspec` when present and otherwise verifies the pinned
`@fission-ai/openspec@2.2.0` tarball's SHA-512 SRI before a script-disabled
install. For a local unsigned build use `make app`; the release zip is built in
CI.

### Tap follow-up

The already-onboarded tap `Casks/palette.rb` predates the reverse conflict and
still contains a duplicate `uninstall quit` block. The next stable release's
workflow patches both automatically. If the tap must be repaired before the next
release, edit `Casks/palette.rb` in `Myleshen/homebrew-tap` (outside this repo)
to add `conflicts_with cask: "palette@beta"` and keep only one `uninstall quit:
"dev.myleshen.palette", login_item: "Palette"` block.

## Why a Cask instead of a Formula

The product is a GUI `.app` bundle, so a Cask is the right Homebrew shape.
A source-building Formula was considered, but it would make every user install
Xcode Command Line Tools and build Swift for several minutes. A Cask download
is faster and matches how other launchers are distributed.

## Signing

By default the app is signed with `codesign --sign -` because notarization
requires a paid Apple Developer account. The tap's `postflight` clears the
download quarantine so the app opens normally. A manual zip download may still
be quarantined; allow it in System Settings > Privacy & Security.

Release CI can instead sign with a Developer ID, notarize and staple when the
five secrets documented in README → Publishing a release → **Optional Developer
ID signing and notarization** are configured (see ADR 0013). Without them the
ad-hoc fallback above is unchanged. If a notarized release ships, update the
cask caveats and `postflight` manually to stop clearing quarantine and stop
calling the app ad-hoc.

Each cask installs the full app bundle, including the `palette` helper at
`Palette.app/Contents/Helpers/palette` and the bundled agent skills under
`Palette.app/Contents/Resources/Skills/` (`palette` and `palette-plugin`).
After installing, run the helper's `skills install palette palette-plugin`
command (defaults to `~/.agents/skills`; use `--dir` or `--force` as needed),
or point the agent at the bundle with `palette skills path`. The same helper
exposes Palette's MCP server with `palette mcp`.

Notarization can be added later without changing the Cask: sign with a Developer
ID, notarize, and upload the stapled zip. The Cask's `sha256` then changes and
nothing else does.

## Dependencies

Palette has no Cask formula dependencies: `/neo` and `/neof` use the built-in
file indexer and ranker. `zellij`, `kitty`, `gh`, `devx`, and `bw` stay
optional: the relevant providers show an install row if they are missing.
