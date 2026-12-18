## ADDED Requirements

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
