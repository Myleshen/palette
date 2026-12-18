# Tasks

- [x] 1.1 Add host selectable-row capability (`PaletteItem.selectable`/`isSelectable`) with selection IDs carried in `SearchRequest`.
- [x] 1.2 Add controller selection state, Space toggle in list focus, checkbox mouse toggle, scope/query/panel clear rules and selection pruning on refresh.
- [x] 1.3 Render checkboxes on selectable rows only in `LauncherView`/`ResultRow`; keep non-selectable provider rows unchanged.
- [x] 1.4 Add `/atlas review [filter]` scope with inbox-only selectable rows, Review N selected and Mark all M reviewed rows, live count updates.
- [x] 1.5 Implement confirmed batch and `--all` activation in one `atlas review` call, success/failure notifications, cache invalidation, panel-open refresh and selection clear; cancel throws without running atlas.
- [x] 1.6 Extend script dump/observation with selectedCount and per-row selectable/selected; make Atlas default paths honour PALETTE_HOME.
- [x] 1.7 Add provider tests and `SearchController` selection/flow tests.
- [x] 1.8 Add e2e-live atlas sandbox fixture, fake atlas binary, review selection steps and checker checks.
- [x] 1.9 Update README, PROVIDERS and TESTING notes; add OpenSpec launcher/providers deltas and validate strictly.
- [x] 1.10 Run `swift build` (0 warnings) and full `swift test`.
- [x] 1.11 Commit locally on feat/atlas-bulk-review.
- [ ] Run `make e2e-live` on a Mac with the full live harness prerequisites; the script fixture and checks are written, unit/controller coverage is verified locally.
