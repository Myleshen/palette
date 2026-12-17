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
