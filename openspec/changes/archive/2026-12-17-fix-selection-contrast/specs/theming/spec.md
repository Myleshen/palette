## ADDED Requirements

### Requirement: Selection contrast

The selection background SHALL contrast with the body background at 2.0:1 or
more, and the selection foreground SHALL contrast with the selection background
at 4.5:1 or more, for wallpaper-derived palettes and resolved themes. Theme
loading SHALL repair a low selection background before repairing its foreground
against it, keeping hue, reporting the change and leaving passing palettes
untouched. Generated targets and the launcher SHALL use the palette selection
pair.

#### Scenario: Wallpaper selection band

- **WHEN** a dark wallpaper extracts a selection background only 1.25:1 against the background
- **THEN** the palette mixes the selection background toward the foreground until it reaches 2.0:1, and the selection foreground clears 4.5:1 on the repaired band

#### Scenario: Curated theme selection band

- **WHEN** a bundled theme's authored selection background is below 2.0:1 against its background
- **THEN** loading or repository repair moves it clear of the background and repairs its foreground on the new band

#### Scenario: Validation warns

- **WHEN** a theme's selection background is below 2.0:1 against its background
- **THEN** validation records a warning naming the selection background

#### Scenario: Idempotent repair

- **WHEN** repair runs on a palette whose selection pair already clears both floors
- **THEN** no colour changes

#### Scenario: Fish search match

- **WHEN** the fish theme is generated
- **THEN** `fish_color_search_match` uses the palette's selection foreground and background, not `elevated`

#### Scenario: Neovim Visual with transparency

- **WHEN** the nvim theme is generated with transparent backgrounds
- **THEN** Visual and VisualNOS use the selection foreground and keep the selection background, while panels stay transparent

#### Scenario: Neovim selection pair

- **WHEN** a low-contrast selection theme is repaired and rendered for nvim
- **THEN** the generated file carries the repaired selection background and foreground as the Visual pair
