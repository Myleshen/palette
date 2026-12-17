# Fix recording preview latency and copy-path feedback

## Why

- Recording previews appear late when `recording_format = "mp4"`: Palette waits
  for `avconvert --preset PresetHighestQuality` to re-encode the whole recording
  before opening the player, while `.mov` recordings preview immediately.
- Copy Path in the recording preview reports through the global panel/notification
  feedback and leaves the window open, instead of confirming in-window and
  closing like the screenshot annotator's copy action.

## What changes

- Mp4 conversion remuxes with an AVFoundation passthrough export first; only a
  passthrough failure falls back to the existing `avconvert` transcode. The raw
  `.mov` is deleted only after a successful conversion, and the clipboard copy
  references the final file (mp4 on success, mov on failure).
- The preview opens and plays the `.mov` as soon as `screencapture` exits and
  the file exists, with a subtle "Converting to MP4…" status. When conversion
  finishes the player swaps to the final mp4; on failure it keeps the `.mov`
  playable and shows the error. `preview_recording` still controls whether a
  window opens.
- The stop wait polls `isAlive` every 25 ms instead of 100 ms, keeping the same
  overall timeouts and SIGTERM timing so `screencapture` still has time to
  finalise the container.
- The recording preview handles its own feedback in-window: Copy Path shows a
  "Path copied" toast, auto-clears it, then closes the window after the same
  delay as the screenshot preview, without using the global capture feedback
  path. Reveal in Finder uses the same in-window toast.

## Out of scope

- Changing the fallback transcode preset or conversion timeout.
- Re-encoding recordings that use unsupported codecs outside the passthrough
  attempt and avconvert fallback.
- Version bump, CHANGELOG entry or release tooling.
