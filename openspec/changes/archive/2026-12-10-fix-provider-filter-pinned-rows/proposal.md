# Provider filter ignores the always-on rows

## Why

- Settings → Providers has a filter field, but the always-on providers
  (Applications, Pinned, Web Search) are prepended to the table regardless of
  the query, so typing `emoji` still shows four rows and the "no matches" state
  is unreachable.
- The pinned ordering is only needed for the empty field, where the table reads
  like the registry.

## What changes

- The filter applies to every row, including the always-on ones; a pinned row
  keeps its position only when it matches.
- Empty filter behaviour and row order are unchanged.

## Out of scope

- Changing which providers are pinned or the match rules (name, id, trigger,
  group).
