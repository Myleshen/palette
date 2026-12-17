## ADDED Requirements

### Requirement: Recording area selector

Recording area selection SHALL use an on-screen drag selector instead of
coordinate text. It SHALL cover each display with a non-activating dimmed
overlay, show a crosshair and live size readout, clamp drags to the dragged
display, reject drags below the minimum size, pre-fill an existing region,
confirm on Return or a valid mouse-up, and cancel on Escape leaving the stored
region unchanged. The options panel SHALL be ordered out while selecting and
return with the result.

#### Scenario: Dragging a region

- **WHEN** the user chooses Selection, drags a rectangle on screen and releases
- **THEN** the selector closes and the options panel returns showing the rectangle's size and position

#### Scenario: Cancel keeps the previous region

- **WHEN** the selector is open and the user presses Escape
- **THEN** the options panel returns and the previously stored region is unchanged

#### Scenario: Tiny drag is ignored

- **WHEN** the user releases a drag smaller than the minimum size
- **THEN** the selector stays open and does not confirm a region

#### Scenario: Existing region is pre-filled

- **WHEN** a region is already stored and the user opens the selector again
- **THEN** the existing rectangle is highlighted and Return confirms it

### Requirement: Recording boundary overlay

While a recording runs, Palette SHALL show a click-through outline with a small
REC marker around the selected region, split across intersecting displays, or
around the selected display's full frame. Whole-screen recordings SHALL show no
boundary. The outline SHALL not dim or cover its interior and SHALL be excluded
from the recording.

#### Scenario: Region boundary stays visible

- **WHEN** a region recording starts
- **THEN** an outline with a REC marker appears around the chosen rectangle and remains until the recording stops

#### Scenario: Display boundary

- **WHEN** a recording starts for display 2
- **THEN** the outline covers display 2's full frame

#### Scenario: Overlay excluded from recording

- **WHEN** the boundary overlay is on screen while `screencapture` records
- **THEN** the overlay window is excluded from window sharing so it does not appear in the video

### Requirement: Recording boundary lifecycle

The boundary SHALL appear only after recording starts successfully and SHALL be
dismissed when the recording stops, fails, or the app quits. Scripted runs
SHALL never show it. Recordings adopted after relaunch have no in-process
boundary.

#### Scenario: Boundary hides on stop

- **WHEN** a recording stops normally
- **THEN** the boundary overlay is dismissed

#### Scenario: Boundary hides on failure or quit

- **WHEN** the recorder fails or Palette quits during a recording
- **THEN** the boundary overlay is dismissed before the app exits

## MODIFIED Requirements

### Requirement: Recording options

Every recording start SHALL show a compact options panel for audio, microphone,
display and area, remember the last choices, and keep the panel out of the
recording. `recording_target` SHALL accept `screen`, `display` or `region`.
Display targets SHALL list displays with a thumbnail and name and preselect the
pointer display. Selection SHALL summarise the rectangle with Choose/Change and
disable Record until a valid `x,y,w,h` exists, which maps to `-R`.

#### Scenario: Recording a display

- **WHEN** the user starts a recording and picks display 2
- **THEN** only display 2 is recorded

#### Scenario: Pointer display default

- **WHEN** the pointer is on display 2 and the recording options panel opens on a display target
- **THEN** display 2 is preselected and shown with its thumbnail and name

#### Scenario: Microphone choice

- **WHEN** audio is on and the user picks an input
- **THEN** that microphone is used and remembered next time

#### Scenario: Selection requires an area

- **WHEN** Area is Selection and no valid rectangle has been chosen
- **THEN** the Record button is disabled and a hint says to choose an area

#### Scenario: Chosen rectangle reaches capture

- **WHEN** the user confirms a dragged rectangle and starts recording
- **THEN** the stored `x,y,w,h` string is passed to `screencapture -R`
