# Fix search selection reset and Settings across Spaces

## Why

- After typing a query and moving back to a shorter one, the list re-ranks but
  the old row stays highlighted (and previewed). For example `blogs` selects
  `src`, then backspacing to `blog` puts `Blog` first while `src` remains
  selected.
- The Settings window is the only Palette window that does not join all Spaces.
  When Amethyst or the user switches Spaces, or another app takes focus,
  Settings stays behind on the old Space instead of following.

## What changes

- Changing the effective query text (typing, backspace, paste, clear) or the
  provider rail scope resets the result selection to the first row and scrolls
  the list to the top. The same applies to the bang search path.
- The selected row is preserved only when the query and scope are unchanged and
  results refresh asynchronously: cache/provider refresh, same-query re-run and
  returning from actions mode. Actions-mode filtering still works on its own
  list and keeps the owner row.
- Settings uses the same collection behaviour as the launcher and other Palette
  panels: it joins all Spaces and appears alongside full-screen apps. It stays a
  normal titled window at the normal level.
- Unit tests cover the `blogs` → `blog` regression, forward typing, same-query
  refresh, rail scope switches, the bang path, actions-mode return and the
  Settings window's space behaviour. A scripted e2e flow covers selection reset
  and same-query refresh against the built app.

## Out of scope

- Changing the panel or preview window presentation.
- Changing ranking, frecency, learning, actions-mode actions or keyboard
  navigation beyond resetting selection when the query or scope changes.
- Version bump, CHANGELOG, PR, tag or release work.
