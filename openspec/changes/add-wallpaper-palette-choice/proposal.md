# Wallpaper palette choice: Faithful or Vivid

## Why

- pywal's pipeline is faithful, and on a smoked-black or near-monochrome
  wallpaper "faithful" is a grey wash: the terminal, the launcher and the UI
  roles all land within a few percent of each other.
- The user has `saturation`/`contrast` in config, but tuning them means
  editing a file and re-applying; the interesting choice is per picture, not
  once for every wallpaper.
- The pipeline already has both knobs. The missing piece is a second preset and
  a place to pick it at apply time.

## What changes

- Two apply-time variants: **Faithful** (today's output, unchanged) and
  **Vivid** (same pipeline with `saturation = max(config, 0.4)` and
  `contrast = 4.5` when the user set none). No config key, no stored mode, no
  per-wallpaper memory.
- Settings → Theming's wallpaper card shows both 16-colour palettes side by
  side with "Apply Faithful" and "Apply Vivid".
- A wallpaper card in the deck opens the same two-palette chooser before
  applying; Escape returns to the cards.
- `palette.json` records the variant for diagnostics; follow, launch
  re-derive, repair and every internal caller keep using Faithful.

## Out of scope

- Storing a default variant or remembering one per wallpaper.
- Changing the card dots (they stay Faithful) or the current-desktop marker.
- Video cards, which still refuse to apply.
