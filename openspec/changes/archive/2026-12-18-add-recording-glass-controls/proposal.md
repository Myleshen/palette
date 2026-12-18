# Add recording glass controls

## Why

- Region and window screenshots are interactive drags/clicks on whichever
  display the user is already pointing at. Asking for a display first adds a
  chooser step that gets in the way, and the resulting `-D` flag can force the
  capture onto the wrong display.
- The recording options window is a centred 420×300 titled dialog out of step
  with the launcher's liquid-glass look and with the macOS screenshot toolbar.
- Once recording starts, the boundary outline is click-through and there is no
  in-context way to stop: the user has to remember the hotkey or reach for the
  menu bar.
- The status item looks identical while recording, so a glance at the menu bar
  gives no elapsed time and no hint that clicking it will stop the recording.

## What changes

- **Capture display scope**: only full-screen screenshots (⌘⇧3, the `shot`
  provider's screen row, annotate-screen) go through the display chooser.
  Region and window captures call the system capture engine directly with no
  display flag so `screencapture -x -i` / `-x -i -w` handles the drag or window
  click on the display where it happens.
- **Recording options glass bar**: the options window becomes a borderless,
  non-activating bottom-center glass bar anchored to the pointer screen's
  visible frame. One compact bar holds the Full Screen / Display / Selection
  target icons (labels, tooltips, arrows/Return/Escape), audio toggle,
  microphone picker, region summary with Choose area/Change, disabled-record
  reason, red Record and Cancel. Display target shows the existing 160×90
  thumbnail cards; Selection keeps the interactive region selector flow.
- **Recording control bar**: while recording, a clickable glass capsule
  bottom-center shows the red recording indicator, elapsed `m:ss` timer and a
  Stop button only — no Pause control anywhere. It is excluded from the
  capture (`sharingType = .none`) and shares the boundary overlay's
  start/stop/failure/quit lifecycle. The existing boundary outline and REC
  badge stay as they are.
- **Menu bar recording control**: while recording, the status item shows a red
  dot plus elapsed `m:ss`, updating every second. Left-clicking it stops the
  recording directly; right-click and idle clicks still toggle the status
  panel, which keeps its Stop Recording row.
- **Scripts and tests**: new script hooks render the control bar and the three
  options-bar states; pure tests pin the chooser skip at both the app and
  provider layers, the control-bar lifecycle, options-bar scripts/keyboard,
  and the menu-bar title/click rules. OpenSpec captures the new behaviour in a
  capture delta.

## Out of scope

- Pause/resume or any other in-recording controls beyond Stop.
- Changing the region selector's rendering, dimming or cutout.
- Changing the boundary overlay's outline/REC rendering.
- Settings for the new bars; they are always on while used.
- Version bump, CHANGELOG, PR, tag or release work.
- Real multi-display and Screen Recording TCC verification on hardware.
