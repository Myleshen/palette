## MODIFIED Requirements

### Requirement: Wallpaper palette extraction

Wallpaper palettes SHALL use pywal's pipeline: quantise the picture to sixteen
colours, order dark to light, fill `color0`…`color15`, with `color0` as
background and `color15` as foreground. Faithful SHALL map `saturation` and
`contrast` to pywal's `--saturate` and `--contrast`; Vivid SHALL keep the
extraction and saturation lift but replace `--contrast` with its variant
transform. Slots 1–14 SHALL be the image's own colours. See
[ADR 0004](../../decisions/0004-pywal-wallpaper-extraction.md).

#### Scenario: Light picture

- **WHEN** `source = "wallpaper"` and the desktop picture is light
- **THEN** the extracted palette uses the light variant's slot ordering

#### Scenario: Adjustments

- **WHEN** `saturation = 0.4` and `contrast = 3.0` are configured and the user
  applies Faithful
- **THEN** those pywal adjustments are applied to the extracted palette

#### Scenario: Vivid adjustments

- **WHEN** `saturation = 0.2` and `contrast = 3.0` are configured and the user
  applies Vivid
- **THEN** Vivid uses the 0.4 saturation floor and its background-based ANSI
  transform instead of pywal `--contrast`

### Requirement: Wallpaper palette variants

A wallpaper SHALL be extractable in two variants and the variant SHALL NOT be
stored in config or remembered per wallpaper. Faithful SHALL use the configured
`saturation` and `contrast` unchanged and SHALL remain byte-identical to
pywal's pipeline. Vivid SHALL keep the extraction with `saturation` raised to
at least 0.4; an explicit saturation above the floor SHALL win, and an explicit
`contrast` SHALL apply to Faithful only and SHALL NOT be routed through pywal
`--contrast` for Vivid.

#### Scenario: Vivid on a smoked-black picture

- **WHEN** the user applies a near-monochrome wallpaper with Vivid
- **THEN** the ANSI slots come from that picture with more saturation than
  Faithful, sit in the readable contrast band and stay pairwise distinct, and
  the UI roles keep their readability floors

#### Scenario: Explicit settings win

- **WHEN** `saturation = 0.8` and `contrast = 6` are configured
- **THEN** Faithful uses both values while Vivid uses saturation 0.8 above its
  floor and its background contrast band

#### Scenario: Explicit contrast stays

- **WHEN** `contrast = 3` is configured and the user applies Faithful or Vivid
- **THEN** Faithful uses pywal `--contrast = 3` while Vivid uses its background
  contrast band and ignores pywal `--contrast`

#### Scenario: Faithful is unchanged

- **WHEN** the user applies Faithful
- **THEN** the palette is byte-identical to the output before variants existed

## ADDED Requirements

### Requirement: Vivid ANSI contrast band

Vivid SHALL preserve each ANSI hue slot 1–6 and 9–14's hue and saturation while
moving HSL lightness only toward the readable extreme (lighter on dark
backgrounds, darker on light ones) until the slot sits between 4.5:1 and 12:1
against the actual extracted background. Bright slots 9–14 SHALL move a further
lightness step from their base slot so they never collapse. Vivid SHALL NOT
desaturate or wash colours out to near-white.

#### Scenario: Vivid on a dark picture

- **WHEN** the user applies a dark picture with Vivid
- **THEN** ANSI hue slots 1–6 and 9–14 clear 4.5:1 and stay at or below 12:1
  against the background, stay saturated and differ from Faithful

#### Scenario: Vivid on a light picture

- **WHEN** the user applies a light picture with Vivid
- **THEN** ANSI hue slots 1–6 and 9–14 darken, stay saturated and clear the
  same contrast band against the light background

#### Scenario: Monochrome picture

- **WHEN** the user applies a greyscale or near-monochrome picture with Vivid
- **THEN** the ANSI slots gain saturation over Faithful while staying inside
  the contrast band, never washing out to near-white

#### Scenario: Vivid slot separation

- **WHEN** two Vivid ANSI slots collide or a bright slot matches its base
- **THEN** the collision pass separates them while keeping the contrast band,
  and bright slots 9–14 stay visibly distinct from base slots 1–6

### Requirement: Vivid readability roles

Vivid SHALL leave foreground, accent, selection, muted and border derivation to
the existing readability rules: selection background SHALL clear 2.0:1 against
the background, and foreground, selection text and accent text SHALL clear
4.5:1 on their backdrops.

#### Scenario: Vivid selection and text floors

- **WHEN** a dark, light or monochrome picture is extracted with Vivid
- **THEN** `selection_bg` clears 2.0:1 against `bg`, `selection_fg` clears
  4.5:1 against `selection_bg`, and `fg` clears 4.5:1 against `bg`
