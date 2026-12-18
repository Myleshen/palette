# Nvim snap keeps palette roles and unedited templates upgrade

## Why

- `palette_theme_snap` only treated the sixteen ANSI slots as palette
  colours, so it snapped role-coloured groups (`Normal.bg`, `Comment`, and
  `Visual`/`VisualNOS` backgrounds) to the nearest ANSI colour. On Vivid this
  collapsed `Visual.bg` onto `Normal.bg` — the live harness caught it.
- Seeded template files were copied once and never refreshed, so a built-in
  logic fix (this snap fix) could not reach users who had opened or applied a
  theme on an earlier version.

## What changes

- The nvim template's snap allows every colour Palette defines (all `p` roles
  plus ANSI) and snaps foreign plugin colours to the full palette.
- Unedited seeded templates are tracked by a manifest hash and refreshed when
  the built-in changes; edited templates are never overwritten. Reset records
  the new hashes. Legacy (pre-manifest) built-in nvim templates are upgraded
  when they match the old snap snippet.
