## ADDED Requirements

### Requirement: Capture display chooser

When a screenshot needs a display and more than one display is active, Palette
SHALL show a small non-tracking chooser with one row per display showing a
thumbnail and name, pre-selecting the display under the mouse pointer. Return
SHALL capture the highlighted display, Escape SHALL cancel without capturing,
arrow keys and Tab SHALL move, and a click SHALL select and capture. With one
display the chooser SHALL be skipped and that display captured directly.

#### Scenario: Pointer display preselected

- **WHEN** more than one display is active and a screenshot is triggered while the pointer is on display 2
- **THEN** the chooser lists every active display with a thumbnail and name and highlights display 2

#### Scenario: Return captures the highlighted display

- **WHEN** the chooser is open and the user presses Return
- **THEN** only the highlighted display is captured

#### Scenario: Escape cancels cleanly

- **WHEN** the chooser is open and the user presses Escape
- **THEN** the chooser closes with no capture file, no clipboard change and no confirmation HUD

#### Scenario: Keyboard and pointer navigation

- **WHEN** the chooser is open and the user presses arrows, Tab or clicks another row
- **THEN** the highlight moves with arrows and Tab, and a click selects that display and captures it

#### Scenario: Single display skips the chooser

- **WHEN** only one display is active and a screenshot is triggered
- **THEN** no chooser appears and that display is captured directly

### Requirement: Capture display scope and memory

The chooser SHALL apply to full-screen, region, window and command-driven
screenshots. The launcher SHALL stay hidden while the chooser is shown and
restore afterwards. No display choice SHALL be remembered between captures, and
no setting or config key SHALL store an always-use display.

#### Scenario: Region and window captures ask too

- **WHEN** more than one display is active and a region or window capture is triggered
- **THEN** the chooser appears before the capture and the chosen display is passed to the capture engine

#### Scenario: Choice is not remembered

- **WHEN** the user captures display 2 and later triggers another capture with the pointer on display 1
- **THEN** display 1 is pre-selected again and no display preference is written to config

### Requirement: Capture display thumbnails

Chooser and recording display entries SHALL show a thumbnail of that display
generated off the main thread and cached for the chooser's lifetime. When
thumbnail generation fails, the entry SHALL show a placeholder and the chooser
SHALL remain usable.

#### Scenario: Thumbnail unavailable

- **WHEN** display thumbnail generation fails
- **THEN** the row shows a placeholder and the display can still be selected and captured

## MODIFIED Requirements

### Requirement: Recording options

Every recording start SHALL show a compact options panel for audio, microphone,
display and area, remember the last audio, microphone and area choice, and keep
the panel out of the recording. `recording_target` SHALL accept `screen`,
`display` or `region`. For display recordings the panel SHALL list each display
with a thumbnail and name and SHALL preselect the pointer display instead of
main, per recording.

#### Scenario: Recording a display

- **WHEN** the user starts a recording and picks display 2
- **THEN** only display 2 is recorded

#### Scenario: Pointer display default

- **WHEN** the pointer is on display 2 and the recording options panel opens on a display target
- **THEN** display 2 is preselected and shown with its thumbnail and name

#### Scenario: Microphone choice

- **WHEN** audio is on and the user picks an input
- **THEN** that microphone is used and remembered next time
