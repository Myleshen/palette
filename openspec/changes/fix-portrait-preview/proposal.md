# Fix portrait below-list preview

## Why

- On a portrait screen the launcher stacks the preview below the list at a
  fixed 220 pt height. Short text leaves a large empty card, while long text
  is cramped and sits against the card edge.
- The text preview scroll view has only a 2 pt horizontal and 4 pt vertical
  inset and does not fill the card, so the last line clips at the bottom.
- The image preview's flexible frame collapses around an intrinsic image size,
  leaving a tiny image centred in a large card instead of fitting the space.
- The preview card must share the list card's column exactly in below mode.

## What changes

- Below-list preview height becomes content-aware: text, images, files and
  documents compute a desired height from their content, clamped between a
  compact minimum and a cap that follows the available panel height so the
  list keeps usable room. Toggling preview focus still expands the card to
  the existing focused maximum without resizing the window.
- Images scale to fit the available preview area using both width and height,
  centred, with rounded clipping and the existing caption.
- Text previews scroll inside the full remaining card area with uniform inner
  padding on every side, including the bottom, so the last line never touches
  the card edge.
- Below-mode preview and list cards share the same full-width column; beside
  mode keeps its current layout.
- Pure preview metrics are unit-tested, controller sizing is covered through
  the existing integration suite, and portrait snapshots verify short text,
  long text/markdown and image entries.

## Out of scope

- Redesigning the beside-list preview or resizing the panel window.
- Changing clipboard history capture, storage or provider ranking.
- Version bump, CHANGELOG, PR, tag or release work.
