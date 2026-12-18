## ADDED Requirements

### Requirement: Display chooser scrolling for many displays

The capture display chooser SHALL keep its natural height for a small number of
displays and cap its height for many displays, scrolling the row list inside
that cap and keeping the highlighted row in view as keyboard navigation moves.

#### Scenario: Many displays scroll

- **WHEN** 12 displays are active and the capture display chooser opens
- **THEN** the chooser height is capped below its natural 12-row height, the rows scroll inside the capped viewport, and moving the highlight with arrows or Tab scrolls the highlighted row into view

#### Scenario: Small lists stay unchanged

- **WHEN** one to five displays are active
- **THEN** the chooser keeps its natural height for those rows

### Requirement: Capture UIs follow screen changes

While a display-aware capture UI is open or active, it SHALL observe screen
parameter changes and refresh against the current screens, removing its
observer when it closes, stops, fails or quits.

#### Scenario: Chooser refreshes while open

- **WHEN** screen parameters change while the chooser is open
- **THEN** it reloads the active displays, keeps a still-connected highlighted display or falls back to the pointer default, resizes and repositions, and cancels without capturing when fewer than two displays remain

#### Scenario: Recording options refresh while open

- **WHEN** the selected display disappears while the recording options panel is open
- **THEN** the panel refreshes its display list, keeps a connected selection or selects the pointer default then the first display, and remains sized and positioned on a current screen

#### Scenario: Region selector rebuilds after a display disappears

- **WHEN** a display is disconnected while the interactive region selector is open
- **THEN** it rebuilds one panel per current screen, resets any in-progress drag, and cancels if no screens remain

#### Scenario: Recording boundary follows screen changes

- **WHEN** screen parameters change while a recording boundary is shown
- **THEN** the overlay recomputes its boundary windows for the current screens, dropping pieces on removed displays and following a remaining display for a display target

#### Scenario: Observers stop with the UI

- **WHEN** the chooser closes, the options panel is discarded, the region selector finishes, or the recording stops, fails or quits
- **THEN** its screen-change observer is removed and no further refreshes run

### Requirement: Three-screen recording boundary

The recording boundary SHALL split a region spanning three or more displays
into one clipped panel per intersected screen and SHALL support display targets
with three or more screens.

#### Scenario: Region spanning three displays

- **WHEN** a region recording rectangle crosses a left secondary, main and right secondary display
- **THEN** the boundary overlay produces three clipped windows whose frames and local outlines match each screen's portion

#### Scenario: Display target with three screens

- **WHEN** a display recording targets the third of three connected displays
- **THEN** the boundary shows one window matching that display's frame and full local outline

#### Scenario: Removed screen drops its window

- **WHEN** the boundary is recomputed after one of the three intersected displays disappears
- **THEN** only the two remaining windows are produced
