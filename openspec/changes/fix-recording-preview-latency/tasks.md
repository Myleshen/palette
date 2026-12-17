# Tasks

- [x] 1.1 Add `RecordingConverter` with an injectable backend: AVFoundation passthrough remux first, `avconvert` fallback on failure, partial-output cleanup.
- [x] 1.2 Open the preview as soon as the recording file exists, play while mp4 conversion is pending, swap to the mp4 on success, keep the mov and show the error on failure.
- [x] 1.3 Defer the clipboard file copy to the final file and delete the `.mov` only after a successful conversion.
- [x] 1.4 Reduce the stop `isAlive` poll interval to 25 ms with unchanged timeouts.
- [x] 1.5 Move recording-preview feedback in-window: "Path copied" toast, auto-clear, close after the same 700 ms delay as the screenshot preview; share the toast view and timing.
- [x] 1.6 Add tests for converter selection/fallback/destination cleanup, stop ordering, clipboard target, preview swap/failure, copy-path toast/close and the stop poll interval.
- [x] 1.7 Add capture spec delta and verify OpenSpec strict validation.
- [x] 1.8 Run `swift build` (0 warnings) and `swift test`.
