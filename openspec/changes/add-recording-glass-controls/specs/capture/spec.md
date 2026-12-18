## ADDED Requirements

### Requirement: Recording control bar

While a recording runs, Palette SHALL show a borderless, non-activating glass control bar bottom-center on the pointer display. It SHALL show a red recording indicator, elapsed time as m:ss, and a Stop control; it SHALL NOT offer a Pause control. The bar SHALL be clickable and excluded from the capture, and SHALL be dismissed on stop, failure or quit. Scripted runs SHALL not paint it over the desktop.

#### Scenario: Control bar appears when recording starts

- **WHEN** a recording starts successfully
- **THEN** the glass control bar appears bottom-center with the red indicator, elapsed timer and Stop button, with no Pause control

#### Scenario: Stop from the control bar

- **WHEN** the user clicks Stop in the control bar
- **THEN** the recording stops through the normal completion path

#### Scenario: Control bar is excluded from the recording

- **WHEN** the control bar is visible while screencapture records
- **THEN** its window is excluded from sharing so it never appears in the video

#### Scenario: Control bar hides on stop, failure or quit

- **WHEN** the recording stops, the recorder fails, or Palette quits
- **THEN** the control bar is dismissed

### Requirement: Menu bar recording control

While a recording runs, the menu-bar status item SHALL show a red recording indicator and elapsed time as m:ss, refreshing at least once per second. Left-clicking the status item while recording SHALL stop the recording directly. Right-clicking while recording and any click while idle SHALL open the status panel as before, and the status panel SHALL keep its Stop Recording row.

#### Scenario: Menu bar shows elapsed time while recording

- **WHEN** a recording has run for twelve seconds
- **THEN** the status item shows a red indicator with 0:12 and refreshes every second

#### Scenario: Left click stops the recording

- **WHEN** the user left-clicks the status item while recording
- **THEN** the recording stops without opening the status panel

#### Scenario: Right click keeps the panel

- **WHEN** the user right-clicks the status item while recording
- **THEN** the status panel opens as before with its Stop Recording row available

## MODIFIED Requirements

### Requirement: Capture display scope and memory

Full-screen screenshots, including command-driven ones, SHALL ask for a display when more than one is active. Region and window screenshots SHALL skip the chooser and call the capture engine directly with no display flag so the system interactive selection runs where the user drags or clicks. The launcher SHALL stay hidden while the chooser is shown and restore afterwards. No display choice SHALL be remembered between captures, and no setting or config key SHALL store an always-use display.

#### Scenario: Region and window captures ask too

- **WHEN** more than one display is active and a region or window capture is triggered
- **THEN** the chooser is skipped and the capture engine runs directly with no display flag so the system drag or click happens where the user is pointing

#### Scenario: Full-screen capture still asks

- **WHEN** more than one display is active and a full-screen capture is triggered
- **THEN** the chooser appears and the chosen display is passed to the capture engine

#### Scenario: Choice is not remembered

- **WHEN** the user captures display 2 and later triggers another capture with the pointer on display 1
- **THEN** display 1 is pre-selected again and no display preference is written to config

### Requirement: Recording options

Recording starts SHALL show a borderless non-activating bottom-center glass bar for target, audio, microphone and area, remember the last choices, and stay out of the recording. Targets SHALL be labelled Full Screen, Display and Selection icons with keyboard control. Display SHALL show thumbnail cards preselecting the pointer display. Selection SHALL show its region with Choose/Change and disable Record with a reason until valid. `recording_target` SHALL be `screen`, `display` or `region`.

#### Scenario: Recording a display

- **WHEN** the user starts a recording and picks display 2
- **THEN** only display 2 is recorded

#### Scenario: Pointer display default

- **WHEN** the pointer is on display 2 and the recording options bar opens on a display target
- **THEN** display 2 is preselected and shown with its thumbnail and name

#### Scenario: Microphone choice

- **WHEN** audio is on and the user picks an input
- **THEN** that microphone is used and remembered next time

#### Scenario: Selection requires an area

- **WHEN** Selection is chosen and no valid rectangle has been chosen
- **THEN** the bar says no area is selected, Record is disabled with a reason, and Choose area opens the region selector

#### Scenario: Chosen rectangle reaches capture

- **WHEN** the user confirms a dragged rectangle and starts recording
- **THEN** the stored `x,y,w,h` string is passed to `screencapture -R`

#### Scenario: Keyboard controls the bar

- **WHEN** the bar is open and the user presses arrow keys, Return or Escape
- **THEN** arrows change the target, Return records when allowed, and Escape cancels
