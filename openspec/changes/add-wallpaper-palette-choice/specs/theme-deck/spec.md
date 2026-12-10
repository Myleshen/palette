## MODIFIED Requirements

### Requirement: Applying a wallpaper card

Choosing a picture card SHALL set it on every screen first, record
`source = "wallpaper"` and apply the picked palette variant to Palette itself;
the generated app files SHALL follow only when cross-app theming is enabled.
Every picture card apply SHALL pass through the variant chooser first. The
card's own dots SHALL stay Faithful, and the current-desktop marker SHALL be
unchanged.

#### Scenario: Theming off

- **WHEN** a wallpaper card is applied with cross-app theming off
- **THEN** the desktop picture and Palette change and the status line says the
  other apps were left alone

#### Scenario: Wallpaper source

- **WHEN** a wallpaper card is applied with theming on
- **THEN** the picture, the launcher palette and the generated app files move
  together

## ADDED Requirements

### Requirement: Wallpaper palette chooser

Pressing Apply on a wallpaper card SHALL show a chooser with that picture's
Faithful and Vivid palettes instead of applying immediately. The chooser SHALL
open with Faithful focused for every card and every open. Left/right and Tab
SHALL move between the two palettes, Return SHALL apply the focused one, and
Escape SHALL return to the cards without applying.

#### Scenario: Chooser opens on Faithful

- **WHEN** the user presses Return on a wallpaper card after picking Vivid last
  time
- **THEN** the chooser shows both palettes with Faithful focused

#### Scenario: Keyboard apply

- **WHEN** the chooser is open and the user presses Tab then Return
- **THEN** the Vivid palette is applied and the deck shows the result

#### Scenario: Escape cancels

- **WHEN** the chooser is open and the user presses Escape
- **THEN** the deck returns to the cards and neither the picture nor the palette
  changed
