# Launcher Specification

## Purpose

The panel, query surface and result list that every Palette feature appears in:
presentation, prefix routing, scoping, ranking, focus and provider failures.

## Requirements

### Requirement: Panel presentation

The launcher SHALL open from a global hotkey as an accessory app with no Dock
icon, at one fixed frame per display: 60% of each screen axis, capped by the
absolute limit when that is smaller. The frame SHALL NOT grow or shrink with
the result count, preview, provider bar or mode.

#### Scenario: Showing and hiding the panel

- **WHEN** the user presses the launcher hotkey while the panel is hidden
- **THEN** the panel appears at the fixed frame for the display under the pointer
- **AND** pressing the hotkey again, or Esc on an empty query, hides it

#### Scenario: Quit is a dismiss

- **WHEN** the panel is open and the user presses ⌘Q
- **THEN** the panel hides and the app keeps running

### Requirement: Window and panel size

`search_position` SHALL accept `top` or `center`; the legacy `bottom` value
SHALL be accepted and mapped to `center`. The embedded terminal SHALL open at
90% of the launcher width and 85% of its height, centred, while the scratchpad
SHALL keep the full launcher frame.

#### Scenario: Legacy position value

- **WHEN** `search_position = "bottom"` is in config
- **THEN** the panel opens centred and the old value is not rejected

#### Scenario: Terminal geometry

- **WHEN** `/term` opens on a 1440×900 launcher frame
- **THEN** the terminal panel is centred at 90% width and 85% height

### Requirement: Preview layout

`preview_layout` SHALL accept `auto`, `beside` or `below`. `auto` SHALL place
the preview beside the list when the fixed frame is wide enough and below it on
portrait frames. The preview SHALL take room from the list card and SHALL NOT
resize the window.

#### Scenario: Portrait auto layout

- **WHEN** `preview_layout = "auto"` on a portrait frame
- **THEN** the preview sits below the list

### Requirement: Prefix routing

A query that starts with the configured prefix character followed by a provider
trigger SHALL be routed to that provider. The token SHALL match the longest
declared trigger when triggers share a prefix, and SHALL only bind when the
token ends at whitespace or end of input.

#### Scenario: Longest trigger wins

- **WHEN** the user types `/bwn secret`
- **THEN** the query goes to the Bitwarden notes provider with text `secret`
- **AND** it is never read as `/bw` with text `n secret`

#### Scenario: Absolute path is not a prefix

- **WHEN** the user types `/Users/me/project`
- **THEN** no provider is bound and the text stays a plain query

### Requirement: Unfinished trigger token

A token that is a strict prefix of a declared trigger SHALL remain a plain
query, and Tab SHALL complete the shortest matching trigger with the prefix and
a trailing space. A token matching no trigger SHALL also stay plain.

#### Scenario: Tab completion

- **WHEN** the user presses Tab with `/cli` typed
- **THEN** the query becomes `/clip ` and the clipboard provider is active

#### Scenario: Unknown token

- **WHEN** the user types `/nope hello`
- **THEN** the whole string stays a plain query

### Requirement: Trigger hiding in the text field

Once a bound query has text, the text field SHALL hide the trigger token and
show the provider's pill instead. It SHALL keep showing the raw token while the
trigger is a prefix of a longer trigger with no separator yet, so the next
keystroke can complete the longer trigger.

#### Scenario: Hiding a settled trigger

- **WHEN** `/clip hello` is typed and the field renders
- **THEN** the field shows `hello` and the clipboard pill names the scope

#### Scenario: Keeping an ambiguous token visible

- **WHEN** `/bw` is bound but `bwn` is also a trigger and no space follows
- **THEN** the field still shows `/bw`

### Requirement: Plain-query scope

Apps SHALL always be searched for a plain query. Other providers SHALL join
only when listed in `[providers] global`; a prefix SHALL still reach any
enabled provider. Disabled providers SHALL be absent from plain search, the
rail and Tab cycling.

#### Scenario: Default allowlist

- **WHEN** `[providers] global` keeps its default and the user types `safari`
- **THEN** apps and the default plain providers are searched

#### Scenario: Prefix reaches a non-global provider

- **WHEN** `git` is absent from `[providers] global` and the user types `/git`
- **THEN** the git provider answers

### Requirement: Provider enablement and aliases

`[providers]` SHALL store rail order, disabled ids, extra trigger words and the
plain-query allowlist. A disabled provider SHALL remain configurable but SHALL
not answer, appear in the rail or take Tab focus. Duplicate aliases or triggers
SHALL be rejected when set, and the canonical trigger SHALL never change.

#### Scenario: Duplicate alias

- **WHEN** the user sets an alias already declared by another provider
- **THEN** Settings shows an inline error and does not write it

#### Scenario: Disabled provider

- **WHEN** `clip` is in `[providers] disabled`
- **THEN** `/clip` reports no provider and the rail omits the row

### Requirement: Empty and no-result states

An empty query SHALL show the app list, alphabetically or by use per `app_sort`,
with pinned apps and pinned web apps first. A query with no matches SHALL show
the web-search rows instead of a blank card; with web search off it SHALL show
a readable empty state.

#### Scenario: Opening with nothing typed

- **WHEN** the panel opens with an empty query
- **THEN** apps are listed in the configured order with pins on top
- **AND** unpinned web apps and running sessions are absent

#### Scenario: Nothing matches

- **WHEN** a query matches no app, file or provider row
- **THEN** the card shows one web-search row per enabled engine

### Requirement: Ranking

Result ranking SHALL be fzf-style: bands for exact, prefix, word-start,
substring and subsequence matches, with in-band bonuses for early and
consecutive fits. Matching SHALL fold case and diacritics. Equal scores SHALL
break by title, then stable id, so the order is deterministic.

#### Scenario: Non-contiguous match

- **WHEN** the user types `actmon`
- **THEN** Activity Monitor is found as a subsequence match

#### Scenario: Stable tie

- **WHEN** two rows score identically
- **THEN** they are ordered by title and then stable id on every run

### Requirement: Frecency and ranking memory

Frecency SHALL decay with a 30-day half-life. The learned prefix boost SHALL be
capped at +2.0 so it only breaks ties, never over a clearly better text match.
The query SHALL be stored only as a hash, the toggle SHALL live in Settings →
Search → Learning, and Forget SHALL clear it.

#### Scenario: Learning never beats a better match

- **WHEN** a learned prefix boost applies to one row
- **THEN** a clearly better text match still ranks above it

#### Scenario: Forget

- **WHEN** the user chooses Forget in Settings → Search
- **THEN** stored query hashes are cleared and boosting stops

### Requirement: Provider deadline and failures

Provider searches SHALL share a 300 ms deadline per keystroke for plain global
queries, and bound `/trigger` searches SHALL have a bounded 10 s deadline. The
deadline and provider work SHALL run independently of the cooperative pool, so
blocking provider work cannot delay timeout or hold the list. A provider that
misses the deadline SHALL NOT hold the list. A failed provider, tool or launch
SHALL surface a visible row, status line or diagnostic rather than failing
silently.

#### Scenario: Slow provider

- **WHEN** one provider is still working after 300 ms
- **THEN** the other results are shown and the slow provider is listed as timed out

#### Scenario: Many blocking providers

- **WHEN** more than 24 providers block synchronously past the 300 ms deadline
- **THEN** the search returns near the deadline with the fast provider's rows

#### Scenario: Bound provider times out

- **WHEN** a `/trigger` provider does not answer within its 10 s deadline
- **THEN** the search finishes with an empty list and a visible timeout diagnostic

#### Scenario: Missing tool

- **WHEN** a provider needs `fd`, `fzf`, `zellij`, `bw` or `gh` and it is absent
- **THEN** the panel offers an install row naming the tool
- **AND** nothing is installed automatically

### Requirement: Scopes

`[scopes.<name>]` SHALL define `roots`, `exclude`, `include`, `include_hidden`,
`max_depth` and `respect_gitignore`. A scope with no roots SHALL be skipped with
a warning; an invalid `max_depth` SHALL fall back to 12. A trailing slash in a
path query SHALL list a directory's direct children before descending.

#### Scenario: Default exclusions

- **WHEN** a scope keeps the default excludes and scans a repository
- **THEN** `node_modules`, `.git`, `.build` and `target` are not returned

#### Scenario: Scope without roots

- **WHEN** `[scopes.empty]` has no roots
- **THEN** it is skipped and a diagnostic names the scope

#### Scenario: Breadth-first browse

- **WHEN** the user types `/edit ~/dev/`
- **THEN** the direct children of `~/dev` are listed before deeper matches

### Requirement: Focus zones

The launcher SHALL have search, list, rail and group-strip focus zones. Tab
SHALL walk search → list → rail → strip and wrap; Shift-Tab SHALL reverse. Esc
SHALL leave the rail or strip, then clear the query, then dismiss. Tab SHALL
never change the provider.

#### Scenario: Esc unwind

- **WHEN** focus is on the rail and the user presses Esc
- **THEN** focus returns to search with the query and provider unchanged
- **AND** a second Esc clears the query and a third dismisses

#### Scenario: Tab does not switch provider

- **WHEN** focus is in the list and the user presses Tab
- **THEN** focus moves to the rail without changing the active provider

### Requirement: Launch failure visibility

When an open action fails, Palette SHALL keep the panel and its status line so
the error is readable, and SHALL only hide the panel after the launch call
succeeds. A missing path SHALL report the path instead of creating it, unless
the row explicitly opts into creation.

#### Scenario: Missing file

- **WHEN** a saved path no longer exists
- **THEN** the panel stays open with a message naming the path

#### Scenario: Successful launch

- **WHEN** an app opens successfully
- **THEN** the panel hides

### Requirement: Provider first response

A bound provider that shells out SHALL not make the user wait for a status probe
that could have been made in the background, and independent remote queries for
one provider SHALL run concurrently.

#### Scenario: First Bitwarden search after launch

- **WHEN** the user opens `/bw` shortly after launch
- **THEN** the vault status was already probed in the background and the row
  renders without a new CLI round trip

#### Scenario: GitHub list

- **WHEN** `/gh` fetches pull requests and issues for the first time
- **THEN** both queries are in flight at once rather than sequentially

### Requirement: Launch prompts never block the launcher

Launch and hotkey handling SHALL NOT call a blocking modal. Missing-tool and
home-indexing prompts SHALL be presented as sheets attached to the visible
panel, or remain pending until the panel opens or the choice is changed in
Settings, and the first search SHALL run without waiting for an answer.

#### Scenario: Missing tools at launch

- **WHEN** an enabled provider needs a missing tool and Palette launches
- **THEN** the panel opens and answers searches immediately, and the missing-tools sheet appears on the panel unless already acknowledged in Settings

#### Scenario: Home indexing consent at launch

- **WHEN** home indexing has no stored consent and Palette launches
- **THEN** the panel and narrow-scope prewarm proceed without waiting, and the consent sheet appears when the panel is shown

#### Scenario: Prompt answered in Settings

- **WHEN** the user acknowledges the missing tool in Settings before opening the panel
- **THEN** the queued sheet is skipped and the launcher has no pending prompt

#### Scenario: Panel closed under a sheet

- **WHEN** a prompt sheet is dismissed because the panel closed
- **THEN** the prompt stays pending for the next panel open and the app stays responsive

### Requirement: Launch maintenance waits for the first search

Launch clipboard image sweep, migration VACUUM and retention maintenance SHALL
wait until the first search completes, or an idle fallback fires, plus a
settle delay, so the first search's store reads are not queued behind them.
Explicit or periodic maintenance SHALL still run immediately.

#### Scenario: First query with maintenance pending

- **WHEN** Palette launches and the first search runs while launch maintenance is waiting
- **THEN** the search's frecency and learned-ranking reads finish and rows appear before maintenance touches the store

#### Scenario: Idle launch

- **WHEN** the panel is not opened after launch
- **THEN** launch maintenance still runs after the idle fallback and settle delay

#### Scenario: Explicit maintenance

- **WHEN** periodic or explicit maintenance runs after launch
- **THEN** it starts immediately and is not held by the first-search gate

### Requirement: Login-item work stays off launch

Login-item registration, reconciliation and LaunchServices refresh SHALL run
off the main actor after the launch and panel path. Process output SHALL be
drained while the child runs and the command SHALL be bounded by a timeout.

#### Scenario: Large sfltool output

- **WHEN** `sfltool dumpbtm` writes more than 256 KB to stdout
- **THEN** the launch is not blocked and the path lookup completes or times out cleanly

#### Scenario: Stalled command timeout

- **WHEN** a login-item or LaunchServices command stalls past its timeout
- **THEN** its process group is terminated and launch continues unaffected

### Requirement: Result selection follows query and scope

Changing the effective query text or the rail scope SHALL reset the result
selection to the first row and scroll the result list to the top. The bang
search path SHALL follow the same rule. An unchanged query and scope SHALL keep
the selected row when results refresh, including cache or provider refresh, a
same-query re-run and returning from actions mode.

#### Scenario: Backspace re-ranks the list

- **WHEN** `blogs` is showing with `src` selected and the query is backspaced to `blog`
- **THEN** the selection moves to the first row of the new ranking and the preview follows it

#### Scenario: Typing forward resets selection

- **WHEN** the user has moved the selection down and edits the query
- **THEN** the selection returns to the first result immediately and stays there when results arrive

#### Scenario: Same-query refresh keeps the row

- **WHEN** the selection is moved down and results refresh for the same query and scope
- **THEN** the same row stays selected

#### Scenario: Scope switch resets selection

- **WHEN** the user switches to another provider rail scope
- **THEN** the selection returns to the first result

#### Scenario: Bang query changes reset selection

- **WHEN** a bang query is edited
- **THEN** the selection returns to the first bang row
- **AND** refreshing the same bang query keeps the selected row

#### Scenario: Actions mode keeps the owner row

- **WHEN** the user opens actions for a row, filters or closes them
- **THEN** filtering does not move the result selection and closing returns to the same selected row

### Requirement: Below-list preview

In below mode the preview card SHALL align to the same column as the list card
and SHALL size its height to the selected content between a compact minimum
and a cap derived from panel height that keeps the list usable. Toggling
preview focus SHALL expand the card to the focused maximum and return to its
content height. Images SHALL scale to fit the available area, stay centred and
clip with rounded corners. Text previews SHALL scroll with uniform inner
padding on every side including the bottom.

#### Scenario: Content-aware height

- **WHEN** a short text entry is selected in the below preview
- **THEN** the preview card hugs the content instead of taking a fixed tall box
- **AND** a long entry grows the card up to the cap while the list keeps room

#### Scenario: Image fit

- **WHEN** an image entry is selected in the below preview
- **THEN** the image scales to fit the preview area by width and height and is centred with rounded clipping

#### Scenario: Text padding

- **WHEN** a long text or markdown entry is selected in the below preview
- **THEN** the text scrolls with inset on every side and the last line never touches the card edge

#### Scenario: Alignment

- **WHEN** the preview is shown below the list
- **THEN** the preview card and the list card share the same horizontal column

#### Scenario: Focus toggle

- **WHEN** preview focus is toggled in below mode
- **THEN** the card expands to the focused maximum and returns to its content height without changing the panel frame

### Requirement: Shell-out provider snapshots

Cached shell-out provider listings (git repositories, GitHub listings,
listening ports, Zellij sessions, Docker containers, system stats and projects)
SHALL answer a request within their freshness window from the cached snapshot
without running the underlying commands. After that window expires, a request
SHALL return the stale snapshot immediately and start at most one background
refresh; concurrent requests SHALL share that refresh and a later request SHALL
see the refreshed rows.

#### Scenario: Fresh snapshot hit

- **WHEN** a provider has answered within its freshness window and the user queries it again
- **THEN** the rows are returned from the snapshot without spawning the underlying command

#### Scenario: Stale snapshot served immediately

- **WHEN** the freshness window has expired and the user queries the provider
- **THEN** the previous rows are returned immediately while one refresh runs in the background
- **AND** the next query after the refresh completes shows the fresh rows

#### Scenario: Concurrent stale requests

- **WHEN** several queries arrive after the freshness window expires
- **THEN** they all return the stale snapshot and together start exactly one refresh

#### Scenario: First request has no snapshot

- **WHEN** a provider is queried for the first time
- **THEN** the request waits for the build and returns its rows

#### Scenario: Filtering and ordering preserved

- **WHEN** a query filters or ranks cached provider rows
- **THEN** the rows use the same local matching and order as an uncached response

### Requirement: Stale fallback and invalidation

A failed background refresh SHALL keep serving the previous snapshot and SHALL
wait for a backoff period before retrying. A mutating provider action that
clears a cache SHALL discard both fresh and stale snapshots so the next request
builds fresh rows. Background refreshes SHALL be bounded by their command
timeouts and SHALL NOT block the search deadline.

#### Scenario: Refresh fails

- **WHEN** a background refresh errors while a stale snapshot exists
- **THEN** the stale snapshot stays available
- **AND** another refresh is not attempted until the backoff period ends

#### Scenario: Retry after backoff

- **WHEN** the backoff period has passed and the provider is queried again
- **THEN** the stale snapshot is returned while a new refresh is attempted

#### Scenario: Mutation clears the snapshot

- **WHEN** a Git, Docker, GitHub, port or project action changes the data behind a cached listing
- **THEN** the next query rebuilds fresh rows instead of serving or refreshing the old snapshot

#### Scenario: Background refresh misses the search deadline

- **WHEN** the global search deadline passes while a stale snapshot was already shown
- **THEN** the search returns the stale rows and the refresh finishes on its own without holding the list

### Requirement: Selectable result rows

The host SHALL let a provider mark individual result rows as selectable. Only
selectable rows SHALL show a checkbox with a checked and unchecked state; rows
from providers that do not mark them SHALL render unchanged. The host SHALL
own the set of selected row ids and pass it to the provider when refreshing the
list.

#### Scenario: Non-selectable providers are unchanged

- **WHEN** a provider returns rows without marking them selectable
- **THEN** no checkbox is drawn and Space in list focus does not toggle a row

#### Scenario: Toggling with Space

- **WHEN** the list has focus, the highlighted row is selectable, and the user presses Space
- **THEN** that row toggles checked or unchecked, the action list does not run, and the panel stays open

#### Scenario: Toggling with the mouse

- **WHEN** the user clicks the checkbox on a selectable row
- **THEN** that row toggles checked or unchecked without activating the row

#### Scenario: Live count update

- **WHEN** the user toggles a selectable row
- **THEN** the provider is re-queried with the updated selection ids and any selection-count rows refresh without clearing the list or moving focus off the toggled row

### Requirement: Selection lifecycle

Selection SHALL persist across list refreshes and filter typing while the
selected rows remain present, SHALL drop rows that disappear from the results,
and SHALL clear when leaving the selecting scope, changing to a query outside
that scope, hiding the panel, or completing a bulk action. A cancelled
confirmation SHALL keep the selection.

#### Scenario: Filter hides a selected row

- **WHEN** two rows are selected and a filter leaves only one visible
- **THEN** only the visible row stays selected

#### Scenario: Leaving the scope

- **WHEN** the query changes to another provider, a plain query, or a
  non-selectable scope
- **THEN** the selection clears

#### Scenario: Panel hide clears selection

- **WHEN** the panel hides while rows are selected
- **THEN** the selection is empty on the next open

#### Scenario: Cancelled confirmation keeps selection

- **WHEN** a bulk action asks for confirmation and the user cancels
- **THEN** the selection and list stay as they were and nothing runs
