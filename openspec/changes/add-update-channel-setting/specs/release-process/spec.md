## ADDED Requirements

### Requirement: Channel-aware update checks

The selected channel SHALL drive update checks. Stable SHALL query
`/releases/latest` and reject prerelease targets. Beta SHALL query the releases
list, accept prereleases and select the highest semantic version. Cache restore
SHALL keep only cached answers that fit the selected channel and current offer
rule; failure backoff SHALL stay unchanged.

#### Scenario: Stable rejects a prerelease response

- **WHEN** Stable is selected and GitHub returns `3.0.0-beta.2`
- **THEN** the check reports up to date and offers nothing

#### Scenario: Beta accepts a prerelease

- **WHEN** Beta is selected for `3.0.0-beta.1` and the list has `3.0.0-beta.2`
- **THEN** `3.0.0-beta.2` is offered as an update

#### Scenario: Cache from the other channel is ignored

- **WHEN** the cached version is a prerelease and Stable is selected
- **THEN** the cached release is not restored as available

### Requirement: Update offer rules

A release SHALL be offered when it is newer than the installed version, or when
it is on the selected channel and differs from the installed build's channel,
even if same or older. Stable SHALL never offer a prerelease.

#### Scenario: Stable ignores a newer prerelease

- **WHEN** Stable is selected for `2.25.0` and a prerelease `3.0.0-beta.2` exists
- **THEN** no update or switch is offered

#### Scenario: Older cross-channel switch is offered

- **WHEN** Stable is selected on `3.0.0-beta.1` and the stable release is `2.26.0`
- **THEN** a switch to Stable `2.26.0` is offered

#### Scenario: Older same-channel target is not offered

- **WHEN** Beta is selected on `3.0.0-beta.2` and the target is `3.0.0-beta.1`
- **THEN** no update or switch is offered

### Requirement: Channel-aware update commands

Same-channel targets SHALL use `brew update && brew upgrade --cask <cask>`.
Cross-channel targets SHALL use `brew update && brew uninstall --cask
<installedCask> && brew install --cask Myleshen/tap/<targetCask>` with no
`--zap`. Copy commands SHALL omit the leading `brew update && `. With no
available release, the command SHALL address the selected channel.

#### Scenario: Stable to beta switch

- **WHEN** `2.25.0` targets `3.0.0-beta.1`
- **THEN** the command uninstalls `palette` and installs
  `Myleshen/tap/palette@beta` without `--zap`

#### Scenario: Beta to stable switch

- **WHEN** `3.0.0-beta.1` targets `2.26.0`
- **THEN** the command uninstalls `palette@beta` and installs
  `Myleshen/tap/palette`

#### Scenario: Copy variant

- **WHEN** the user copies the switch command
- **THEN** it starts with `brew uninstall` and has no `brew update`

### Requirement: Channel switching

Changing to a different effective channel SHALL discard in-flight checks and
cached answers, reset status, re-check the selected channel immediately and
ignore stale responses. Switching SHALL run Homebrew in the embedded terminal
with a relaunch note in the status message, and notifications SHALL describe a
switch as well as an update once per version.

#### Scenario: Switching while a check is in flight

- **WHEN** the channel changes before an old request returns
- **THEN** the old response does not replace the new channel's result

#### Scenario: Switch action from Settings

- **WHEN** an available release is on the other channel
- **THEN** Settings offers Switch to Beta or Switch to Stable and running it
  opens the embedded terminal with the switch command and a relaunch note

#### Scenario: Switch notification

- **WHEN** Beta is selected on a stable build and a beta release is offered
- **THEN** the notification names the channel and says to relaunch after
  Homebrew finishes, and repeats are suppressed for that version
