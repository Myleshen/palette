## MODIFIED Requirements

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

## ADDED Requirements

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
