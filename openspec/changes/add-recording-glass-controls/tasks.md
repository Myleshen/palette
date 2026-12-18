# Tasks

- [x] 1.1 Add `CaptureMode.usesDisplayChooser` and route only `.screen` through the display chooser; region/window call the capture engine directly with `display: nil`.
- [x] 1.2 Make `ShotProvider.activate` skip `chooseDisplay` for region/window and keep the chooser for screen.
- [x] 1.3 Replace the centered titled options window with a borderless non-activating bottom-center glass bar (`RecordingOptionsBarView`) using `GlassSurface`/`GlassBackdrop`, target icon segments, audio toggle, microphone picker, display thumbnail cards, selection summary with Choose area/Change, red Record and Cancel.
- [x] 1.4 Keep `RecordingOptionsModel`/`RecordingOptions` and all `recording_options` script hooks working; add keyboard arrows/Return/Esc and script key routing.
- [x] 1.5 Add `RecordingControlCoordinator` and `RecordingControlBar`: clickable borderless non-activating glass capsule bottom-center, elapsed `m:ss`, red indicator, Stop only (no Pause), `sharingType = .none`, lifecycle wiring on start/stop/failure/quit.
- [x] 1.6 Add `recording_control_show`, `recording_control_hide`, `recording_control_elapsed=<s>` and `recording_control_snapshot=<path>` script hooks.
- [x] 1.7 Add pure status-item recording title/tooltip/click rules and wire the status item red dot + elapsed timer, left-click stop and right-click panel behaviour while keeping the panel's Stop row.
- [x] 1.8 Add unit tests for region/window chooser skip (AppDelegate and ShotProvider), control coordinator lifecycle and panel properties, options bar scripts/keyboard/anchor, and status item title/click rules.
- [x] 1.9 Update `Scripts/e2e.sh` and `TESTING.md` with the glass bar/control bar flows and script vocabulary.
- [x] 1.10 Add OpenSpec change proposal, tasks and capture delta (including the display-scope conflict); validate `openspec validate --all --strict`.
- [x] 1.11 Run `swift build` (0 warnings), `swift test`, `make e2e`, and render/read snapshots for screen/display/selection (empty and valid) and the control bar.
- [x] Scripted snapshots of every options state + the control bar inspected, and
      lifecycle/chooser-skip tests pass. Real TCC recording on multiple physical
      displays remains a user check on hardware.
