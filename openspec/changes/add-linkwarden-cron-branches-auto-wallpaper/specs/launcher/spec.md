## ADDED Requirements

### Requirement: New provider previews and action routing

Palette SHALL enable the preview pane for bound `/port` and `/cron` queries and
SHALL keep Linkwarden, cron and GitHub branch rows visible after actions so
write/fetch/checkout results and errors can be shown. Action ids for cron and
branch mutations SHALL route to their providers' handlers.

#### Scenario: Port and cron preview

- **WHEN** the query is `/port` or `/cron`
- **THEN** the preview pane is enabled, while a plain query is unaffected

#### Scenario: Linkwarden action result

- **WHEN** a Linkwarden action succeeds or fails
- **THEN** its row and visible notification remain instead of clearing the list

#### Scenario: Branch fetch stays visible

- **WHEN** the user triggers fetch from `/ghb`
- **THEN** the action routes to the GitHub branches handler and its result is visible
