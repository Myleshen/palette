# Tasks

- [x] 1.1 Cap `CaptureDisplayChooserView.height(displayCount:)` and wrap the chooser rows in a scrolling viewport that scrolls the highlighted row into view.
- [x] 1.2 On screen parameter changes, reload the visible chooser's displays, keep a connected selection or fall back to pointer/first, resize/reposition, and cancel when fewer than two displays remain.
- [x] 1.3 Observe screen parameter changes in the recording options panel, refresh displays and selection, re-layout, and remove the observer on record/cancel/discard/close.
- [x] 1.4 Observe screen parameter changes in the region selector, rebuild panels for the new screens, reset any drag, cancel when none remain, and remove the observer on finish.
- [x] 1.5 Observe screen parameter changes in the recording boundary coordinator, recompute the overlay windows for the active options, and stop observing on stop/failure/quit.
- [x] 1.6 Add tests for chooser height/reload across many displays, recording options display refresh, three-screen region/display boundaries, boundary recompute after screen removal, and coordinator republish lifecycle.
- [x] 1.7 Add the OpenSpec capture delta and validate strictly.
- [x] 1.8 Run `swift build` with 0 warnings and `swift test` for the affected filters plus the full suite.
