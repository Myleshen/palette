# Keep selection visible against the background

## Why

In Neovide, Visual and Visual-line selections are nearly invisible: the
reported wallpaper palette has a selection band at 1.25:1 against its
background, and many bundled themes are below 2:1. Only the text on the band
was checked at 4.5:1, so a band the same shade as the background still passed.
Fish's pager search match also used the raised surface colour instead of the
selection pair.

## What changes

- Wallpaper-derived and theme palettes guarantee the selection background
  contrasts with the body background at 2.0:1 or more, and the selection
  foreground contrasts with the selection band at 4.5:1 or more.
- Theme repair lifts a low selection band clear of the background first, then
  repairs its foreground against the repaired band, keeping hue and idempotence.
  Theme validation warns when the band is below the floor.
- The bundled catalogue files are regenerated through the shared repair and the
  built-in themes carry the repaired values; user themes are repaired at load
  with a diagnostic.
- The generated fish theme paints `fish_color_search_match` with the selection
  background and foreground instead of `elevated`.
- Every renderer and the launcher continue to read the palette's selection
  roles; Neovim's Visual and VisualNOS stay opaque under transparency.

## Out of scope

- Changing selection style options (`fill`, `bar`, `outline`, `none`) or the
  separate selected-row state pair's design.
- Changing renderer layouts or adding new palette roles.
- Version bump or CHANGELOG entry.
