# Tasks

- [x] 1.1 Add `StaleCache<Value>` to PaletteCore with single-flight builds,
      fresh hits, stale-serve with one background refresh, failure backoff,
      invalidation and an injectable clock.
- [x] 1.2 Adopt it in GitProvider (15 s), GitHubProvider (20 s, keeping the
      kind|cwd|repo key), PortProvider (3 s), ZellijProvider (5 s),
      DockerProvider (5 s), StatsProvider (3 s) and ProjectProvider (60 s).
- [x] 1.3 Preserve local query filtering and ordering; keep actions live and
      clear stale snapshots after Docker, project, Git and GitHub mutations.
- [x] 1.4 Add StaleCache unit tests (fresh hit, cold single-flight, stale serve
      with one refresh, latency gap, failure backoff, invalidation, key
      isolation) plus GitHub and Docker provider stale-serve tests.
- [x] 1.5 Add the launcher spec delta and validate with
      `openspec validate --all --strict`.
- [x] 1.6 Run `swift build` with zero warnings and the full `swift test` suite;
      commit locally.
