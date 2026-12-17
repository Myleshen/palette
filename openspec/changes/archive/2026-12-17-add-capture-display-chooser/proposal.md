# Capture display chooser

## Why

- Full-screen screenshots always capture the main monitor, wherever the pointer
  is, and there is no way to pick another display.
- Region and window captures also lack a display choice, and recording options
  default to display 1 (main) rather than the display under the pointer.

## What changes

- A capture that needs a display shows a small non-tracking chooser whenever
  more than one display is active: one row per display with a thumbnail and
  name, pointer display pre-selected.
- Return captures the highlighted display, Escape cancels with no capture, arrow
  keys and Tab move the highlight, and a click selects and captures.
- One display skips the chooser entirely and captures directly, preserving the
  old behaviour.
- Full-screen, region and window captures, `/shot`, and script hooks all route
  through the chooser; nothing is remembered between captures and no config key
  or setting is added.
- Recording options show displays as thumbnail-and-name cards and start on the
  pointer display instead of main.
- Thumbnails are captured per display off the main thread, cached for the
  chooser's lifetime, and replaced by a placeholder when generation fails.
- Script hooks allow a fake multi-display list plus chooser select, snapshot,
  confirm and cancel for verification on a single-display machine.

## Out of scope

- Remembering a chosen display, an "always use this display" setting, or any new
  config key.
- After-capture behaviour (HUD, annotator, pins, preview placement) which keeps
  using the pointer screen.
- Replacing the system region/window selection UI beyond restricting it to the
  chosen display.
- Version bump or CHANGELOG entry.
