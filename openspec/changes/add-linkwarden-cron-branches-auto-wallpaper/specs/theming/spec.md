## MODIFIED Requirements

### Requirement: System appearance follows the palette

`[theming] dark_mode` SHALL be the single Appearance setting. `auto` SHALL
follow the applied palette's own appearance, while `dark` and `light` SHALL
force both the derived palette variant and the macOS appearance when a palette
applies. A legacy `system_appearance` key SHALL load without a diagnostic and
be dropped on the next save. A denied System Events permission SHALL be
reported visibly without failing the palette apply.

#### Scenario: Light palette while macOS is dark

- **WHEN** `dark_mode = "auto"` and a light palette is applied while macOS is dark
- **THEN** macOS switches to light and the apply reports it

#### Scenario: Forced appearance

- **WHEN** `dark_mode = "dark"` or `"light"` is applied to an opposite-appearance palette
- **THEN** the palette variant and macOS both use the forced appearance

#### Scenario: Legacy key ignored

- **WHEN** config.toml still contains `system_appearance = "off"`
- **THEN** the key is ignored without diagnostics and is absent after the next save

#### Scenario: Off

- **WHEN** `dark_mode = "dark"` is applied while a light palette would otherwise be used
- **THEN** the palette stays dark and macOS is asked for dark

#### Scenario: Permission denied

- **WHEN** System Events automation is denied
- **THEN** the palette still applies and the result reports that macOS appearance was unchanged

## ADDED Requirements

### Requirement: Auto wallpaper rotation

With `auto_wallpaper = true`, Palette SHALL rotate image files from
`wallpaper_directory` every `auto_wallpaper_interval` minutes (clamped to
10...1440) in `sequential`, `shuffled` or `shuffle_each_cycle` order. Each
rotation SHALL set the picture on every display and Space before applying its
palette. Enabling auto wallpaper SHALL force `source = "wallpaper"`; choosing
Theme SHALL turn auto wallpaper off.

#### Scenario: Sequential rotation

- **WHEN** auto wallpaper is due in sequential order
- **THEN** the next image in folder order is set on every display and Space and its palette is applied

#### Scenario: Shuffled order

- **WHEN** the order is shuffled
- **THEN** every image appears once in one seeded order before repeating

#### Scenario: Shuffle each cycle

- **WHEN** the order is shuffle_each_cycle and the current order wraps
- **THEN** a new seeded shuffle replaces the order

#### Scenario: Source coupling

- **WHEN** the user enables auto wallpaper or picks Theme
- **THEN** the palette source becomes wallpaper on enable and auto wallpaper turns off on Theme

### Requirement: Auto wallpaper persistence and reset

Rotation state SHALL be stored per wallpaper folder in SQLite with the current
file, mode, order, seed and next-due time. Restarts SHALL resume the interval
instead of rotating early. Manual wallpaper picks SHALL reseed and restart the
rotation from the picked image; an external desktop change SHALL reset the
rotation at the actual desktop image and report missing files without crashing.

#### Scenario: Relaunch resumes timing

- **WHEN** Palette quits before next_due and relaunches
- **THEN** no early rotation occurs and the stored order continues when due

#### Scenario: Manual pick resets

- **WHEN** the user manually applies a wallpaper image
- **THEN** the rotation state reseeds with that image as current and a fresh interval

#### Scenario: External desktop change

- **WHEN** the desktop picture changes outside Palette
- **THEN** the rotation resets at the real desktop image and its palette is applied

#### Scenario: Missing image

- **WHEN** the next scheduled file is missing from the folder
- **THEN** the rotation is retried at the next interval and a visible status explains it

### Requirement: Single Appearance control

Settings SHALL present one Auto / Dark / Light Appearance control for palette
and macOS appearance instead of separate `system_appearance` controls, and
SHALL keep auto wallpaper, template, zsh and transparency controls together in
Theming.

#### Scenario: Appearance control location

- **WHEN** the user opens Settings → Theming with cross-app theming enabled
- **THEN** the single Appearance control is visible and the system_appearance picker is absent
