# Add stale-while-revalidate caching for shell-out providers

## Why

- The git, GitHub, port, Zellij, Docker, stats and project providers block on
  their cached shell-out work whenever the short cache window expires. A query
  or keystroke after the TTL pays the full process latency again (up to 60
  parallel `git status` calls, two `lsof` passes, five stats spawns, `gh`, or
  `devx project list`).
- Bitwarden and the paths index already answer from a stale snapshot while one
  background refresh runs. The remaining shell-out providers should match so
  keystrokes stay instant once a snapshot exists.

## What changes

- A small shared stale cache actor holds one snapshot per key: the first query
  awaits the build, queries within the TTL answer immediately, and queries after
  the TTL return the stale snapshot immediately and start one coalesced
  background refresh. Concurrent requests share one build; a failed refresh
  keeps the stale snapshot and backs off before retrying; invalidation clears
  the snapshot and cancels any refresh in flight.
- Git repositories (15 s), GitHub listings (20 s, keyed by kind, cwd and repo),
  listening ports (3 s), Zellij sessions (5 s), Docker containers (5 s), system
  stats (3 s) and projects (60 s) adopt the cache. Existing local filtering and
  row ordering stay unchanged, and actions still run live.
- Existing invalidations (Docker container changes, project worktree and
  clone/new actions) clear stale snapshots; mutating Git and GitHub actions do
  the same so the next request rebuilds.

## Out of scope

- Changing Bitwarden's vault cache, the paths index or other short-lived
  non-shell-out caches.
- New settings, UI or user-visible cache controls.
- Version bump, CHANGELOG, PR, tag or release work.

## Capabilities

- `launcher`: shell-out provider cache freshness, stale fallback, backoff and
  invalidation.
