# Fix recording region selection and boundary

## Why

- Choosing **Area = Selection** in the recording options panel shows a raw
  `x,y,w,h` text field instead of a way to pick the area on screen.
- Once recording starts, the selected region is invisible: there is no outline
  around what is being recorded, so it is easy to record the wrong area.

## What changes

- Selection uses an interactive on-screen drag selector: one borderless
  non-activating overlay per display, dimmed background, crosshair cursor,
  live `W × H` readout, drag normalisation, minimum size guard, Return/click-up
  confirm and Escape cancel. The options panel stays out of the way while
  selecting and returns with the result; an existing region is pre-filled.
- The chosen rectangle is stored in the existing `x,y,w,h` string format in
  global top-left points, mapped through a pure, tested helper so `-R` and
  config round-trip keep working. The panel shows the rectangle as a size and
  position summary plus a Choose/Change action; Record is disabled with a hint
  until a valid area exists.
- While recording, a click-through outline with a small REC corner badge stays
  around the recorded area: the selected region (split across displays when it
  spans them), or the selected display's frame. Whole-screen recordings have
  no smaller selected area and show no boundary. The overlay sets window
  sharing to none so it is excluded from the capture, and is dismissed when the
  recording stops, fails, or the app quits. Scripted runs never paint it.
- Minimal script hooks open the recording options panel, set its area and
  region, snapshot the panel and selector preview, and render the boundary.
- Unit tests pin coordinate math on primary and negative-origin secondary
  displays, drag normalisation, minimum size rejection, parse/format
  round-trip, `-R` arguments, the disabled-record rule, boundary frames and
  overlay lifecycle.

## Out of scope

- Changing the Settings → Recordings region field.
- A recording boundary for adopted recordings after relaunch; there is no
  in-process start to attach an overlay to.
- Version bump, CHANGELOG, PR or release work.
