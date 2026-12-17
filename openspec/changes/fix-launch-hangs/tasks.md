# Tasks

- [x] 1.1 Replace launch `runModal()` prompts with queued panel sheets and status/Settings fallbacks; keep missing-tool and consent choices persisted.
- [x] 1.2 Route `sfltool dumpbtm` and `lsregister` through `ProcessRunner` off the main actor after launch; drop the synchronous login-item launch path.
- [x] 2.1 Gate launch clipboard sweep, VACUUM and retention maintenance behind the first search completion plus settle delay; keep explicit maintenance immediate.
- [x] 3.1 Make `ProviderDeadline` timers independent of the cooperative pool and move provider work onto a dedicated Dispatch queue where available.
- [x] 3.2 Bound `/trigger` provider searches with a visible timeout diagnostic.
- [x] 4.1 Add tests: large stdout drain + timeout, 24 blocking providers at deadline, bound provider timeout, first search not blocked by pending maintenance, no launch `runModal`.
- [x] 4.2 Run `swift build` (0 warnings), `swift test`, `openspec validate --all --strict`.
- [x] 5.1 Installed 2.22.1 launches and returns items (script smoke, itemCount>0).
      Prompt path is guarded by the no-`runModal` test; real verification on the
      managed work laptop happens when the user installs 2.22.1 there.
