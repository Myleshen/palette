# Tasks

- [x] 1.1 Add the `add-beta-release-channel` OpenSpec change and update the
      release-process delta spec for channel rules, tag ancestry, casks and
      prerelease update checks.
- [x] 1.2 Update `.github/workflows/release.yml`: allow tags on `origin/main`
      or `origin/release-2.x`, detect prerelease versions, publish with
      `--prerelease`, select `Casks/palette@beta.rb` or `Casks/palette.rb`, seed
      the beta cask from the repo template when missing, and stage the target
      before the diff check.
- [x] 1.3 Add `packaging/homebrew/palette@beta.rb` with matching template
      placeholders, `conflicts_with cask: "palette"`, beta caveats and the same
      app/postflight/uninstall/zap as the stable cask.
- [x] 1.4 Add release-channel helpers and releases-array parsing to
      `Sources/PaletteCore/Updates.swift`, wire prerelease checks into
      `Sources/PaletteApp/UpdateService.swift`, and use the channel-appropriate
      command in `AppDelegate` copy/update actions.
- [x] 1.5 Add focused `UpdateTests` for stable vs beta commands, releases-array
      parsing and prerelease channel decisions.
- [x] 1.6 Bump `Resources/Info.plist` to `3.0.0-beta.1` (build `103`) and update
      `CHANGELOG.md`, `README.md`, `CONTRIBUTING.md`,
      `packaging/homebrew/README.md` and stale release-state claims in
      `ARCHITECTURE-PLUGINS.md`.
- [x] 1.7 Verify with `swift build`, `swift test --filter UpdateTests`,
      `make specs`, `Scripts/release-check.sh`, Ruby syntax, plist lint,
      workflow YAML parsing and local CHANGELOG notes extraction.
