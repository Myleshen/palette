# Capture Specification

## Purpose

Screenshots and screen recordings: shortcuts, capture options, storage and
gallery, on-device OCR, the annotator, pins, and permission failures.

## Requirements

### Requirement: Capture shortcuts

`⌘⇧3`, `⌘⇧4` and `⌘⇧6` SHALL capture the full screen, a region and a window
from anywhere, replacing the macOS shortcuts while Palette runs. `⌘⇧5` SHALL
start or stop a recording. All four SHALL be editable or clearable in Settings →
Shortcuts. A cleared shortcut SHALL return that key to macOS.

#### Scenario: Global screenshot

- **WHEN** Palette runs and the user presses `⌘⇧4` in another app
- **THEN** a region capture starts without showing the launcher

#### Scenario: Cleared shortcut

- **WHEN** the screenshot shortcut is cleared
- **THEN** Palette registers nothing for it and macOS handles the key

### Requirement: Capture options

`[capture]` SHALL control `directory` (default `~/Pictures/Palette`),
`screenshot_format` (`png`/`jpg`), `recording_format` (`mov`/`mp4`), `delay`,
`hide_palette`, `capture_cursor`, `show_clicks`, `sound` and `thumbnail`.
`hide_palette = true` SHALL keep the panel out of the capture.

#### Scenario: JPG format

- **WHEN** `screenshot_format = "jpg"`
- **THEN** the system capture engine is asked for JPEG and the file ends `.jpg`

#### Scenario: Delay

- **WHEN** `delay = 3`
- **THEN** the capture waits three seconds before taking the picture

### Requirement: Capture action

`screenshot_action` and `recording_action` SHALL accept `save`, `copy`,
`save-copy` or `preview`. A copy-only action SHALL put the file on the
pasteboard without saving it in the capture directory.

#### Scenario: Save and copy

- **WHEN** the action is `save-copy`
- **THEN** the file lands in the capture directory and is also on the pasteboard

### Requirement: Storage and naming

Captures SHALL be written into the configured directory with millisecond
resolution and a free-name check, as `shot-*` or `rec-*` plus the format
extension. An existing capture SHALL never be overwritten by a new one in the
same second. Palette SHALL NOT prune the directory; only the user removes
captures.

#### Scenario: Two captures in one second

- **WHEN** two screenshots are taken within the same second
- **THEN** both files exist with distinct names

#### Scenario: Missing directory

- **WHEN** the capture directory does not exist
- **THEN** it is created, and a creation failure is reported before capturing

### Requirement: Gallery

`/shots` SHALL list the capture directory newest first, grouped by day, with a
thumbnail for images and a poster frame for videos. `[capture] gallery` SHALL
accept `all` or `palette`; `palette` SHALL list only Palette's own `shot-*` and
`rec-*` files. Thumbnails SHALL be cached by path and modification date.

#### Scenario: Palette-only gallery

- **WHEN** `gallery = "palette"` and the folder holds other images
- **THEN** `/shots` lists only Palette's captures

#### Scenario: Empty gallery

- **WHEN** the directory has no captures
- **THEN** a row says so and names the capture keys and folder

#### Scenario: No matches

- **WHEN** the query matches no capture
- **THEN** the card reports the query and the number of captures in the folder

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

### Requirement: Recording completion

When a recording stops, the file SHALL be finalised and offered the configured
action. When `recording_format = "mp4"`, conversion SHALL remux with a
passthrough export, falling back to a transcode only if passthrough fails. The
`.mov` SHALL be removed only after a successful conversion and kept with the
error reported on failure. `recording_action = "copy"` SHALL copy the final
file (mp4 on success, otherwise the recording). A cancelled recording SHALL
leave no file.

#### Scenario: Stopping a recording

- **WHEN** the user stops a recording with `recording_format = "mp4"` and
  preview on
- **THEN** the player opens on the `.mov` immediately, swaps to the `.mp4` when
  conversion succeeds, and the clipboard references the final mp4

#### Scenario: MP4 conversion uses passthrough

- **WHEN** a `.mov` recording is converted to mp4 and the passthrough remux
  succeeds
- **THEN** the mp4 is produced without a full re-encode and the `.mov` is
  removed only after conversion succeeds

#### Scenario: MP4 conversion fails

- **WHEN** `recording_format = "mp4"` and both passthrough and fallback fail
- **THEN** the original recording is kept and reported as the failed conversion

### Requirement: Capture feedback

A capture SHALL report the same way everywhere: in the panel when it is open,
otherwise a Notification Center banner plus a brief menu-bar flash. A
screenshot SHALL play the shutter sound and show a brief thumbnail when those
toggles are on. The status menu SHALL show a live **Stop recording · m:ss**
item while a recording runs.

#### Scenario: Capture with the panel hidden

- **WHEN** a screenshot completes while the panel is closed
- **THEN** a banner and menu-bar flash report it

### Requirement: Capture failure and permission

A capture that cannot run SHALL report the reason and preserve the panel. A
failed recording SHALL name Screen Recording permission and the Settings path
when the system capture engine exits non-zero for lack of TCC. Screen
Recording SHALL be requested once per build, not once per capture.

#### Scenario: Permission missing

- **WHEN** Screen Recording is not granted
- **THEN** the failure message names System Settings → Privacy & Security and the capture is not marked successful

#### Scenario: Empty capture

- **WHEN** a full-screen capture produces no file
- **THEN** the capture is reported as failed rather than saved empty

### Requirement: OCR and codes

Clipboard images, the last screenshot, pins and the annotator SHALL offer Copy
Text through on-device Vision OCR, and Open Detected Link for QR, EAN and
Code128 codes. `/ocr` SHALL list the text found in a clipboard image or a given
path. No image SHALL leave the Mac.

#### Scenario: QR code

- **WHEN** the user chooses Copy Text on a screenshot containing a QR code
- **THEN** the decoded link is offered and no network request is made

### Requirement: Annotator

The annotator SHALL offer pointer, arrow, rectangle, text and crop, six colours,
`⌘Z` undo, `⌘C` copy, `⌘S` save over the original and `⌘⇧S` save as a copy.
Marks SHALL be stored as fractions of the image so they survive resizing, and
cropping SHALL remap marks instead of dropping them.

#### Scenario: Crop after drawing

- **WHEN** the user draws an arrow and then crops the image
- **THEN** the arrow keeps its position relative to the cropped content

#### Scenario: Undo

- **WHEN** the user presses `⌘Z`
- **THEN** the last mark or move is undone

### Requirement: Pins

A pinned screenshot SHALL float above other apps and pass clicks through. Up to
8 pins SHALL exist at once, cascading down and right from the previous one; the
oldest SHALL close when a ninth is pinned. Holding `⌥` SHALL show the grip for
drag, resize and zoom.

#### Scenario: Ninth pin

- **WHEN** eight pins are open and the user pins another
- **THEN** the oldest pin closes and the new one appears in the cascade

#### Scenario: Click through

- **WHEN** the user clicks a pin without holding `⌥`
- **THEN** the click reaches the app underneath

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

### Requirement: Capture display thumbnails

Chooser and recording display entries SHALL show a thumbnail of that display
generated off the main thread and cached for the chooser's lifetime. When
thumbnail generation fails, the entry SHALL show a placeholder and the chooser
SHALL remain usable.

#### Scenario: Thumbnail unavailable

- **WHEN** display thumbnail generation fails
- **THEN** the row shows a placeholder and the display can still be selected and captured

### Requirement: Recording preview timing

With `preview_recording = true`, the player window SHALL open with play, scrub,
reveal and copy path as soon as the recording engine exits and the file exists,
without waiting for mp4 conversion. While conversion is pending the preview
SHALL play the `.mov` with a subtle "Converting to MP4…" status; when
conversion succeeds it SHALL switch playback to the final mp4; when it fails it
SHALL keep the `.mov` playable and show the error.

#### Scenario: Preview before conversion finishes

- **WHEN** the user stops an mp4 recording with preview on
- **THEN** the player opens on the `.mov` with a "Converting to MP4…" status
  and switches to the `.mp4` on completion

#### Scenario: Conversion failure keeps the preview playable

- **WHEN** mp4 conversion fails while the preview is open
- **THEN** the `.mov` keeps playing and the conversion error is shown in the
  preview

### Requirement: Recording preview copy feedback

Copy Path in the recording preview SHALL copy the path of the file currently
displayed, show an in-window "Path copied" toast, auto-clear it, and close the
window after the same short delay as the screenshot preview. This feedback
SHALL be handled by the preview itself, not the global panel or notification
capture feedback.

#### Scenario: Copy path closes the preview

- **WHEN** the user clicks Copy Path in the recording preview
- **THEN** the displayed file's path is copied, an in-window "Path copied" toast
  shows, and the window closes after the toast delay without global feedback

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
