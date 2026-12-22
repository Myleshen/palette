## ADDED Requirements

### Requirement: Update channel setting

Settings → General → Updates SHALL offer a Release channel picker with Stable
and Beta, persisted as `[updates] channel = "stable"|"beta"` (case-insensitive).
When unset, the selected channel SHALL follow the installed build: prerelease
versions use Beta and stable versions use Stable. An unknown channel SHALL warn
and follow the installed build. General reset SHALL unset the channel, and
Settings search SHALL reach it by release channel, stable and beta.

#### Scenario: Default follows the installed build

- **WHEN** `[updates] channel` is unset and the installed version is `3.0.0-beta.1`
- **THEN** the picker shows Beta and update checks use the Beta channel

#### Scenario: Selecting a channel persists

- **WHEN** the user selects Stable in the Release channel picker
- **THEN** `[updates] channel = "stable"` is written and update checks use the
  Stable channel

#### Scenario: Unknown channel

- **WHEN** `config.toml` contains `[updates] channel = "nightly"`
- **THEN** Palette warns, follows the installed build's channel and leaves the
  channel unset

#### Scenario: Reset clears the channel

- **WHEN** the user resets the General pane
- **THEN** the release channel returns to unset and follows the installed build

#### Scenario: Search reaches the setting

- **WHEN** the user searches Settings for stable or beta
- **THEN** the Release channel control is listed
