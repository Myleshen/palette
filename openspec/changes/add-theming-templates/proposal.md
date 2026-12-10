# User-editable theming templates

## Why

- Every generated file is overwritten on Apply, so a user who wants a kitty
  font size, an extra comment or a different zellij key has to re-apply the
  edit after each palette change.
- The renderers already own the content; expressing that content as placeholder
  templates lets structure be edited while the palette stays live.

## What changes

- Ten templates live in `~/.config/palette/templates/`, one per generated
  artifact. They are seeded on the first Apply and when Settings → Theming →
  Templates opens; an existing template is never overwritten and a missing one
  falls back to the built-in.
- Templates use literal `{{token}}` placeholders. The render path reads the
  user copy (or built-in), substitutes the current palette, prepends Palette's
  metadata header, validates the target format and writes atomically.
- `palette.json`, `palette.yaml`, `palette.terminal-sexy.json` and the Starship
  copy are not templated: the first three are data exports, and Starship is
  derived from the user's own config.
- Settings gets a Templates card with Open folder and Reset all (confirmed).
  Search indexes "templates", "customise" and "reset".
- Invalid output keeps the previous generated file, does not advance the Revert
  snapshot, and reports the template and error. Unknown tokens fail with the
  token and file name.
- Built-in rendering is byte-identical to the pre-template renderer.

## Out of scope

- Extraction, the theme deck, wallpaper variants, kitty live reload, Starship
  behaviour and the generated include/backup semantics.
- A new Settings pane or per-target template editing UI.
