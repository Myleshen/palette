# Tasks

- [x] 1.1 Add pointer-display default resolution and chooser state/plan decisions to `CaptureDisplays`.
- [x] 1.2 Pass a chosen display to `screencapture -D` for screen, region and window captures.
- [x] 1.3 Build the non-tracking, non-activating chooser panel with thumbnail+name rows, pointer default, Return/Esc/arrows/Tab/click and clean cancel.
- [x] 1.4 Route hotkeys, `/shot` providers and script hooks through the chooser; skip on a single display; hide and restore the launcher panel around it.
- [x] 1.5 Give recording options thumbnail+name display cards and the pointer display default.
- [x] 1.6 Generate display thumbnails off-main with an in-lifetime cache and placeholder fallback.
- [x] 1.7 Add script hooks for fake displays, chooser select/snapshot/confirm/cancel and e2e coverage.
- [x] 1.8 Add unit tests for pointer default, single-display skip, args, chooser wrapping, cancel and recording default.
- [x] 1.9 Update README, TESTING and capture spec delta; verify snapshot and OpenSpec strict validation.
- [x] 1.10 Run `swift build` (0 warnings) and `swift test`.
