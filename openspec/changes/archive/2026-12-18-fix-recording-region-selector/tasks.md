# Tasks

- [x] 1.1 Add pure region geometry: drag normalisation, local/AppKit/Quartz conversion, parse/format, summary.
- [x] 1.2 Add interactive drag-to-select region controller over every display with dimming, crosshair, size readout, pre-fill, Return/Escape and minimum-size guard.
- [x] 1.3 Replace the options panel coordinate text field with a Choose/Change area action, selected rectangle summary, and disabled Record with hint until valid.
- [x] 1.4 Add pure boundary frame calculation for region/display targets including cross-display splitting.
- [x] 1.5 Add click-through boundary overlay with outline and REC marker, sharing type none, and no boundary for whole-screen recordings.
- [x] 1.6 Wire overlay lifecycle to start success, stop, failure, quit and scripted suppression.
- [x] 1.7 Add script hooks for recording options, area/region changes, snapshots and region selector preview.
- [x] 1.8 Add unit tests for conversion, normalisation, minimum size, parse/format, `-R` arguments, disabled-record rule, boundary frames and lifecycle.
- [x] 1.9 Update README, TESTING and capture spec delta; verify snapshot render and OpenSpec strict validation.
- [x] 1.10 Run `swift build` (0 warnings) and `swift test`.
- [x] Manual verification with Screen Recording TCC and multiple displays on real
      hardware is the remaining user check; scripted selector/boundary previews
      and geometry/lifecycle tests are verified here.
- [x] Included in the single 2.23.0 release PR; tag and release after CI.
