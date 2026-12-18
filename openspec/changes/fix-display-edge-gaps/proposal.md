# Fix display edge gaps

## Why

- The capture display chooser renders every display in a plain stack; with
  many displays (3+/10+) the panel grows past a small screen and rows get
  clamped or overflow with no way to scroll.
- The chooser, recording options panel, region selector and recording boundary
  overlay read `NSScreen.screens` only when opened or started. Hot-unplugging a
  display or changing screen parameters while one of these UIs is open leaves
  stale rows, stale frames, an orphaned boundary or a selection pointing at a
  display that no longer exists.

## What changes

- The chooser wraps its rows in a vertical ScrollView with a capped height
  (`CaptureDisplayChooserView.maxHeight`), keeping the natural height for
  small lists and scrolling the highlighted row into view as arrows/Tab move.
- All four display-aware UIs observe
  `NSApplication.didChangeScreenParametersNotification` and refresh while
  active:
  - the chooser reloads active displays, preserves a still-connected
    selection or falls back to the pointer default, and cancels cleanly when
    fewer than two displays remain;
  - recording options refresh the display list, keep a connected selection or
    fall back to pointer/first, and re-layout the bar;
  - the region selector rebuilds per-screen panels from the new screens,
    resets an in-progress drag, and cancels when no screens remain;
  - the recording boundary coordinator republishes its active options so the
    overlay recomputes `RecordingBoundary.windows` for the new screens.
- Notification observers are removed when the UI finishes, is discarded,
  cancels, stops or quits, and registration is idempotent.
- Pure helpers cover chooser height/reload, recording-options display
  resolution, three-screen boundary computation and recompute after a screen
  disappears.

## Out of scope

- Remembering a chosen display or adding any config key or setting.
- Changing after-capture placement or the recorder's own arguments.
- Version bump, CHANGELOG entry or real multi-monitor hot-unplug automation.
