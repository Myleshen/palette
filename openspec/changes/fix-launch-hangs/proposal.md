# Launch hangs on a managed work laptop

## Why

- The first search can be frozen behind launch-time work: synchronous
  `runModal()` prompts on the main actor, `sfltool dumpbtm` waiting for exit
  before draining its pipe, and database maintenance queued ahead of the first
  query's ranking reads.
- Provider deadlines ran on the cooperative pool, so several providers doing
  synchronous work could starve the 300 ms timer; `/trigger` searches had no
  deadline at all.

## What changes

- Launch prompts (missing tools and home-indexing consent) become panel sheets
  when the panel is visible and otherwise stay pending with the Settings card
  as the visible surface; nothing blocks launch or the hotkey, and search runs
  immediately.
- Launch database sweep/VACUUM/retention maintenance waits for the first
  search plus a settle delay; login-item reconciliation and `lsregister` run
  detached after launch using `ProcessRunner` (concurrent pipe draining,
  timeout, process-group kill).
- Provider deadlines use a dedicated Dispatch queue timer independent of the
  cooperative pool and run provider work on a dedicated Dispatch queue
  (macOS 15+); bound `/trigger` searches get a bounded 10 s deadline with a
  visible timeout diagnostic.

## Out of scope

- Provider selection UX, capture features, config format and version/release
  metadata.
