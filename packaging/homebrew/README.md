# Homebrew

Palette ships as two Casks from the public tap
`https://github.com/Myleshen/homebrew-tap`:

- `palette` — stable releases (`main` stable tags and `release-2.x` 2.x releases)
- `palette@beta` — prereleases from `main` (versions with a hyphen, such as
  `3.0.0-beta.1`)

Both casks install the same `Palette.app` and share its data, so they conflict
and only one can be installed at a time. It is ad-hoc signed, not notarized, so
there is no Apple Developer subscription involved. Homebrew applies the
quarantine flag to downloads, so the cask removes it in `postflight`; otherwise
Gatekeeper would refuse the unnotarized app.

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

Beta builds check the GitHub releases list for a newer prerelease or stable
release and offer `brew update && brew upgrade --cask palette@beta`; stable
builds check `/releases/latest` and offer `brew update && brew upgrade --cask
palette`.

## Publishing a release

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
   prerelease), and the cask update.

The workflow selects the cask from the version: a version containing `-` is a
prerelease and updates `Casks/palette@beta.rb` (committed as
`palette@beta: <version>`); a stable version updates `Casks/palette.rb`
(committed as `palette: <version>`). Both files are written in the tap only.
The beta cask template lives in this repo at
`packaging/homebrew/palette@beta.rb`; if `Casks/palette@beta.rb` is missing in
the tap, CI seeds it from that template before replacing the `version` and
`sha256` placeholders. Only CI writes the tap casks and
`brew install --cask Myleshen/tap/<cask>` reads them. For a local unsigned
build use `make app`; the release zip is built in CI.

## Why a Cask instead of a Formula

The product is a GUI `.app` bundle, so a Cask is the right Homebrew shape.
A source-building Formula was considered, but it would make every user install
Xcode Command Line Tools and build Swift for several minutes. A Cask download
is faster and matches how other launchers are distributed.

## Signing

The app is signed with `codesign --sign -` because notarization requires a paid
Apple Developer account. The tap's `postflight` clears the download quarantine
so the app opens normally. A manual zip download may still be quarantined; allow
it in System Settings > Privacy & Security.

Notarization can be added later without changing the Cask: sign with a Developer
ID, notarize, and upload the stapled zip. The Cask's `sha256` then changes and
nothing else does.

## Dependencies

`fd` and `fzf` are declared as Cask dependencies because `/neo` and `/neof` need
them. `zellij`, `kitty`, and `bw` stay optional: the relevant providers show an
install row if they are missing.
