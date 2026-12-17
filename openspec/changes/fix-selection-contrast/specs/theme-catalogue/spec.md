## MODIFIED Requirements

### Requirement: Contrast gates

A resolved theme SHALL clear: `fg` on `bg` 7.0:1; `fg_muted` on `bg` 4.5:1;
`accent` on `bg`, `surface` and `elevated` 4.5:1; `accent`/`accent_fg`,
`selection_bg`/`selection_fg`, `badge_bg`/`badge_fg` and
`states.selected.bg`/`states.selected.fg` 4.5:1; `selection_bg` on `bg` 2.0:1;
`danger`, `warning`, `success` and `info` on `bg` 3.0:1.

#### Scenario: Derived accent text

- **WHEN** `accent_fg` is omitted
- **THEN** it is computed from accent contrast and then measured against the table

#### Scenario: Selected state

- **WHEN** `states.selected` sets a background and foreground
- **THEN** that pair takes part in both the check and the repair

#### Scenario: Selection band

- **WHEN** a bundled theme's `selection_bg` measures 1.25:1 on `bg`
- **THEN** the theme is repaired before shipping so the band clears 2.0:1

### Requirement: Contrast repair

A failing colour SHALL be repaired rather than shipped: only lightness moves in
OKLab, hue stays fixed, and chroma is reduced only when sRGB requires it. The
repair SHALL take the smallest lightness change that clears the bar. `bg` SHALL
never change, and every adjustment SHALL be recorded as a warning diagnostic
for user themes. A low selection background SHALL be repaired against `bg`
first, then the selection foreground against the repaired band.

#### Scenario: Muted text too dim

- **WHEN** `fg_muted` measures 3.9:1 on `bg`
- **THEN** its lightness is raised until it reaches 4.5:1 with the hue unchanged

#### Scenario: Mid-tone background

- **WHEN** `bg` is mid-grey and limits the best possible ratio
- **THEN** the theme keeps the best reachable ratio and the diagnostic says so

#### Scenario: Selection band too close to background

- **WHEN** `selection_bg` closely matches `bg` in a dark or light theme
- **THEN** it moves away from `bg` until it clears 2.0:1, and `selection_fg` is then repaired against it to 4.5:1
