# Tasks

- [x] 1.1 Add the `add-update-channel-setting` OpenSpec change with proposal,
      design, tasks and delta specs for settings and release-process.
- [x] 1.2 Add `UpdateChannel` and channel-aware helpers (`installedChannel`,
      `effectiveChannel`, `caskName`, target-aware `command`, `shouldOffer`,
      `isChannelSwitch`) to `PaletteCore/Updates.swift`, keeping the existing
      command and parsing APIs compatible and rejecting prereleases on stable.
- [x] 1.3 Persist `[updates] channel` in `UpdateConfig` with case-insensitive
      parsing, warning on invalid values, conditional rendering and a commented
      default-template hint; General reset restores the unset default.
- [x] 1.4 Make `UpdateService` channel-aware: expose current/installed/selected
      channel, target channel and switch state on `Release`, select stable/beta
      endpoints, filter offers and cache restore with `shouldOffer`, add
      `setChannel` with generation/cancellation guards, target-aware commands
      and channel-aware notifications, keeping backoff behaviour.
- [x] 1.5 Wire `AppDelegate` to start with the configured channel, apply
      channel changes from Settings, pass `onUpdatePalette`, and use the
      target-aware command with switch/upgrade status and relaunch messaging.
- [x] 1.6 Add the Release channel picker and contextual action button to the
      Settings Updates card, update footer/status/reset copy and Settings search
      coverage without changing tab indices or existing init callers.
- [x] 1.7 Extend `UpdateTests`/`UpdateChannelTests` and settings search/reset
      tests for config round-trip, channel defaults, stable/beta parsing,
      command variants, offer rules, cache restore, channel switching, stale
      request rejection, notifications and wiring.
- [x] 1.8 Update `README.md`, `packaging/homebrew/README.md` and `CHANGELOG.md`
      for the Settings release channel and switching flow.
- [x] 1.9 Verify with targeted and full `swift test`, `make specs`,
      `Scripts/release-check.sh`, `git diff --check`, `make app` and
      `Scripts/layout-check.sh` (recording changed snapshots and rerunning until
      all tabs pass).
