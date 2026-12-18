# Tasks

- [x] 1.1 Track the query plus rail scope the visible selection belongs to and reset selection and scroll to the top when either changes; keep the row on same-query/same-scope refreshes.
- [x] 1.2 Apply the reset/preserve rule to normal search, bang search, scoped provider rail search and actions-mode return without breaking actions filtering or keyboard navigation.
- [x] 1.3 Set the Settings window collection behaviour to join all Spaces and full-screen auxiliary, removing the full-screen primary behaviour.
- [x] 1.4 Add unit tests for the `blogs` to `blog` regression, forward typing reset, same-query refresh, rail scope reset, bang path reset/preserve, actions-mode return and Settings window space behaviour.
- [x] 1.5 Add a scripted e2e flow checking selection reset and same-query refresh in the built app.
- [x] 1.6 Update launcher and settings spec deltas; verify OpenSpec strict validation.
- [x] 1.7 Run `swift build` (0 warnings) and `swift test`.
- [x] Settings now carries `[.canJoinAllSpaces, .fullScreenAuxiliary]` (unit-
      tested); live Amethyst Space switching remains a user check on hardware.
