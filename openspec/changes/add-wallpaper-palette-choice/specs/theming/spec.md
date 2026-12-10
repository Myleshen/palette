## ADDED Requirements

### Requirement: Wallpaper palette variants

A wallpaper SHALL be extractable in two variants. **Faithful** SHALL use the
configured `saturation` and `contrast` unchanged. **Vivid** SHALL use the same
pipeline with `saturation` raised to at least 0.4 and `contrast` set to 4.5 when
the user set none; an explicit saturation above the floor and an explicit
contrast SHALL win. The variant SHALL NOT be stored in config and SHALL NOT be
remembered per wallpaper.

#### Scenario: Vivid on a smoked-black picture

- **WHEN** the user applies a near-monochrome wallpaper with Vivid
- **THEN** the ANSI slots come from that picture with more saturation and
  contrast than Faithful, and the UI roles keep their readability floors

#### Scenario: Explicit settings win

- **WHEN** `saturation = 0.8` and `contrast = 6` are configured
- **THEN** Vivid uses those values instead of its own floors

#### Scenario: Explicit contrast stays

- **WHEN** `contrast = 3` is configured and the user applies Vivid
- **THEN** the palette uses `contrast = 3`, not 4.5

#### Scenario: Faithful is unchanged

- **WHEN** the user applies Faithful
- **THEN** the palette is byte-identical to the output before variants existed

### Requirement: Variant is recorded for diagnostics only

`palette.json` SHALL record which variant produced the file. Nothing SHALL read
that value back to choose a later apply, and the follow-wallpaper, launch
re-derive and repair paths SHALL always use Faithful.

#### Scenario: Recorded variant

- **WHEN** a wallpaper is applied with Vivid
- **THEN** `palette.json` records `wallpaper_variant = "vivid"`

#### Scenario: Next apply is independent

- **WHEN** Vivid was applied and a follow-wallpaper tick or launch repair runs
- **THEN** the new palette is Faithful, regardless of the recorded value

### Requirement: Settings offers both palettes

The Settings wallpaper card SHALL show both palettes' sixteen colours with an
"Apply Faithful" and an "Apply Vivid" action. Either action SHALL extract from
the desktop picture with that variant, apply the palette to Palette and the
selected targets, and record `source = "wallpaper"`. The two actions SHALL stay
available while the source is Theme, and a failure SHALL be shown next to the
card.

#### Scenario: Apply Vivid from Settings

- **WHEN** the user presses "Apply Vivid" on the wallpaper card
- **THEN** the palette is extracted with Vivid, applied, `palette.json` records
  Vivid and the source becomes wallpaper

#### Scenario: Failure is inline

- **WHEN** the desktop picture cannot be read
- **THEN** the card shows the error instead of a success message

#### Scenario: Source is Theme

- **WHEN** `source = "theme"` and the wallpaper card is shown
- **THEN** both Apply actions are still pressable and switch the source
