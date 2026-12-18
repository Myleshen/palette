# Make Vivid wallpapers saturated and readable instead of pastel white

## Why

- Vivid routed through pywal's `--contrast 4.5`, which targets a luminance
  derived from the picture's average. On the dark `0-black-moon.jpg` wallpaper
  pywal's `contrastAdjusted` cannot reach that target at full saturation, so it
  drives saturation to zero and value to one. Slots 1–6 and 9–14 collapse into
  near-identical pale blue-white at ~14–15:1 against the background.
- On brighter pictures the same contrast target can exceed 1 and no-op, and the
  light appearance darkens inconsistently.
- Vivid is meant to make a wallpaper's own colours more saturated and readable,
  not replace them with near-white.

## What changes

- **Faithful** stays byte-identical to pywal's pipeline; the configured
  `saturation` and `contrast` still map to `--saturate` and `--contrast`.
- **Vivid** keeps the pywal extraction and saturation floor (`max(saturation,
  0.4)`) but no longer routes through pywal `--contrast`: an explicit user
  `contrast` drives Faithful only, while an explicit `saturation` above the
  floor still wins for Vivid.
- A Vivid ANSI transform keeps each hue slot's hue and HSL saturation and moves
  lightness only toward the readable extreme (lighter on dark backgrounds,
  darker on light ones) until slots 1–6 and 9–14 sit between 4.5:1 and 12:1
  against the actual extracted background. Bright slots 9–14 move a further
  lightness step away from the background so they stay distinct from their
  base slots.
- The existing `distinctANSI` collision pass runs after the transform and keeps
  the same contrast band while separating any remaining near-duplicates, so
  slots never collapse and no slot is pushed toward near-white.
- Foreground, accent, selection, muted and border roles stay on `extract`'s
  existing readability floors (selection background ≥ 2.0:1, foreground and
  selection text ≥ 4.5:1).

## Out of scope

- Changing the pywal pipeline, golden Faithful values or the Faithful variant
  defaults.
- Changing the variant chooser, `palette.json` metadata, config keys or storing
  a default variant.
- Changing theme-authoring ANSI handling or the curated theme catalogue.
