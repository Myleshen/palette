# Add Atlas bulk review with selectable rows

## Why

The Atlas provider's review inbox only offers one document at a time: marking
several reviewed means running `/atlas review`, opening one row, invoking Mark
Reviewed, and repeating. Acking the whole inbox is not reachable from Palette
at all, even though `atlas review` accepts multiple paths and `--all` in one
rescan.

## What changes

- Add a host capability for selectable result rows: a provider marks a row as
  selectable, the launcher draws a checkbox on those rows only (other providers
  keep their current rendering), Space in list focus toggles the highlighted
  selectable row without activating it, and clicking the checkbox toggles it.
  Selection is host-owned (`selectedIDs`), passed back to providers on search
  refresh, survives refreshes and filter typing while rows remain, and clears
  when leaving the scope, changing query out of scope, hiding the panel, or
  completing the bulk action.
- Add `/atlas review [filter]`: returns the inbox documents as selectable rows
  with a confirmed **Review N selected** action row when rows are ticked and a
  **Mark all M reviewed** row for the whole inbox. Enter on a document still
  opens it; normal `/atlas` keeps its existing list and actions without
  checkboxes.
- Run batch review in one `atlas review <paths...>` call (paths passed as
  separate argv entries, including paths with spaces) or `atlas review --all`,
  after a confirm prompt. On success invalidate the Atlas cache, notify
  `Reviewed N document(s)`, clear selection, refresh the list and keep the
  panel open; on failure notify the error; on cancel run nothing and keep
  selection.
- Extend the scripted observation with selection count and per-row selectable
  and selected flags. Add provider and controller tests plus an e2e-live
  provider-matrix check against a sandbox atlas state and fake atlas binary.
  Atlas default paths honour `PALETTE_HOME` so scripted runs never read or
  mutate the real `~/.config/atlas` state.

## Out of scope

- Checkboxes for other providers, external command-provider protocol changes,
  or a generic multi-select action system beyond what Atlas needs.
- Changing the Atlas CLI, real `~/.config/atlas` data, or the normal `/atlas`
  search scope.
- Version bump, CHANGELOG entry, PR, tag or release work.
