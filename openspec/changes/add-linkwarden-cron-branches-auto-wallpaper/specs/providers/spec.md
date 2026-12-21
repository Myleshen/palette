## ADDED Requirements

### Requirement: Linkwarden provider family

Palette SHALL support `/lw` bookmarks, `/lwc` collections and `/lwt` tags over
the configured Linkwarden REST API. `/lw` SHALL list up to the 500 newest
bookmarks and search server-side; `/lwc` and `/lwt` SHALL search by name and
filter bookmarks locally. All three SHALL offer full create, edit, move, pin,
archive and delete actions with confirmation for destructive actions, and SHALL
surface missing token/server or API failures as visible rows or status.

#### Scenario: Bookmark search

- **WHEN** the user opens `/lw` and types a query
- **THEN** matching Linkwarden bookmarks are listed and server search is used for changes

#### Scenario: Collection and tag CRUD

- **WHEN** the user creates, renames or deletes a collection or tag
- **THEN** the Linkwarden API is called and the list refreshes with visible feedback

#### Scenario: Token missing

- **WHEN** no API token is configured
- **THEN** a setup row explains how to save it in Settings → Linkwarden or set LINKWARDEN_TOKEN

#### Scenario: Destructive action confirmation

- **WHEN** the user deletes a bookmark
- **THEN** Palette asks for confirmation and cancel leaves Linkwarden unchanged

### Requirement: GitHub branches provider

`/ghb [project] [filter]` SHALL list local and cached origin branches via
`devx branches --json` for the current repository or a registered devx project,
mark the current branch, exclude origin/HEAD, and support checkout (tracking
origin-only branches), fetch origin, create devx worktree, copy branch name
and open on GitHub. Missing devx/git and non-repository or unexpected output
SHALL produce setup/failure rows.

#### Scenario: Current repository branches

- **WHEN** `/ghb` is run inside a repository with local and origin branches
- **THEN** Local and Origin rows plus Fetch origin are shown and the current branch is marked

#### Scenario: Project query

- **WHEN** `/ghb api feat` is run with registered project api
- **THEN** devx branches api is queried and results are filtered locally to feat

#### Scenario: Origin-only checkout

- **WHEN** the user checks out an origin-only branch
- **THEN** git checkout -b branch --track origin/branch runs

#### Scenario: Missing devx

- **WHEN** devx is not installed
- **THEN** a setup row names the devx install requirement

### Requirement: Scheduled script provider and execution

`/cron` SHALL list scheduled scripts from cron.toml with filtering and add, run
now, view last output, toggle and delete actions. The in-app scheduler SHALL run
due scripts in local time through the configured absolute shell in the
script's working directory, capture stdout+stderr up to the last 256 KB, store
runs in SQLite with per-script retention, and notify on success and failure.

#### Scenario: Due script runs

- **WHEN** a script's 5-field cron schedule is due
- **THEN** it runs once in its shell and working directory and a run record with output is stored

#### Scenario: Overlap prevention

- **WHEN** a script is still running when it becomes due again
- **THEN** the second run is skipped rather than overlapping

#### Scenario: Launch and wake catch-up

- **WHEN** Palette launches or wakes after missed schedules
- **THEN** each due script coalesces to one run and the next due time advances

#### Scenario: View output and notifications

- **WHEN** a script finishes or the user chooses view output
- **THEN** a success/failure notification is posted and the latest captured output opens visibly

#### Scenario: Invalid schedule

- **WHEN** cron.toml contains an invalid schedule or missing shell
- **THEN** the row is visible with validation issues and the scheduler skips it

### Requirement: Port command and executable preview

`/port` SHALL show the full command line, executable path, PID/user and working
directory in a text preview, search over those fields as well as port and
process name, fall back to the lsof command name when ps lacks a PID, and keep
the shared stale cache and tool locator.

#### Scenario: Full command preview

- **WHEN** a listening process is listed
- **THEN** the preview includes Command, Executable, PID/User and CWD lines

#### Scenario: Search arguments or executable

- **WHEN** the user filters by an argument or executable path
- **THEN** the matching listener row is returned

#### Scenario: Process disappears

- **WHEN** lsof lists a PID that ps no longer returns
- **THEN** the row falls back to the lsof command name and executable name
