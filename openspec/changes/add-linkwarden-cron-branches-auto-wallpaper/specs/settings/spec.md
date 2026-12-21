## MODIFIED Requirements

### Requirement: Pane structure

Settings SHALL have twenty-two panes in five sidebar groups: Basics (General,
Launcher, Appearance, Shortcuts), Features (Search, Ask, Linkwarden, Embedded
Terminal, Bookmarks, Cheatsheets, Web Apps, Screenshots, After a capture,
Recordings, Captures, Scheduled scripts), Theming, Advanced (Provider Files,
Config Files, Diagnostics) and System (About, Providers).

#### Scenario: Opening Settings

- **WHEN** the user presses `⌘,`
- **THEN** the Settings window opens with the pane groups in the sidebar

#### Scenario: New feature panes

- **WHEN** the user selects Linkwarden or Scheduled scripts in the sidebar
- **THEN** the matching server/token or cron.toml editor pane is shown

## ADDED Requirements

### Requirement: Linkwarden settings

Settings SHALL have a Linkwarden pane that edits `[linkwarden] base_url` in
config.toml and saves the API token through the encrypted local secret store.
The saved token SHALL never be shown again; clearing it SHALL delete it and ask
for confirmation, and save failures SHALL be visible.

#### Scenario: Saving server and token

- **WHEN** the user edits the server URL and saves a token
- **THEN** config.toml stores the normalized URL and the encrypted token file stores the token

#### Scenario: Clearing token

- **WHEN** the user confirms clearing the token
- **THEN** the stored token is deleted and the stored indicator turns off

### Requirement: Scheduled scripts settings

Settings SHALL edit `cron.toml` scripts with name, command, schedule, shell,
working directory, keep count and enabled rows, add/delete with confirmation,
show validation issues and the latest saved run output, present an unreadable
cron.toml without overwriting it, and reload the scheduler after a save.

#### Scenario: Saving a valid script

- **WHEN** the user enables and edits a scheduled script
- **THEN** cron.toml is written and the scheduler reloads immediately

#### Scenario: Parse error is preserved

- **WHEN** cron.toml cannot be parsed
- **THEN** Settings shows the error and reveal action and refuses to overwrite the file

### Requirement: Appearance and auto wallpaper settings

Settings SHALL expose the auto wallpaper toggle, preset/custom interval in
minutes or hours, rotation order and the single Appearance picker, preserving
the template, zsh target and transparency controls in the merged Theming pane.

#### Scenario: Auto wallpaper controls

- **WHEN** auto wallpaper is enabled
- **THEN** rotation interval presets plus custom minutes/hours and rotation order are editable

#### Scenario: Templates preserved

- **WHEN** the Theming pane is shown
- **THEN** templates open/reset controls, zsh target and terminal transparency remain available

### Requirement: Config compatibility

Config loading SHALL merge `[theming] auto_wallpaper*` and `[linkwarden]
base_url` with main's `[plugins]`, `[capabilities]` and theming keys, ignore
unknown legacy keys, report invalid auto wallpaper values and keep
`config_version = 2`.

#### Scenario: Invalid interval

- **WHEN** `auto_wallpaper_interval` is outside 10...1440 or not numeric
- **THEN** it is clamped or defaulted with a diagnostic

#### Scenario: Legacy system appearance

- **WHEN** config.toml contains `system_appearance`
- **THEN** it parses without error and is not rendered on the next save

## MODIFIED Requirements

### Requirement: Backup export

The Advanced panes SHALL export a backup of config, providers, themes,
bookmarks and `cron.toml`, SHALL write it with user-only permissions, and SHALL
NOT include API keys, the Linkwarden token or key file, the Bitwarden session
or clipboard history.

#### Scenario: Exporting

- **WHEN** the user exports a backup
- **THEN** the archive contains config, providers, themes, bookmarks and cron scripts but no secret material

#### Scenario: Cron scripts included

- **WHEN** cron.toml exists and the user exports a backup
- **THEN** the archive contains cron.toml alongside config.toml

#### Scenario: Linkwarden token excluded

- **WHEN** a Linkwarden token is saved and the user exports a backup
- **THEN** neither the token nor its encrypted key file appears in the archive
