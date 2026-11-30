## ADDED Requirements

### Requirement: Provider filter covers every row

The Settings provider filter SHALL match all providers, including the always-on
rows, by name, identifier, trigger or group.

#### Scenario: Filtering to one provider

- **WHEN** the user types a query that matches a single non-pinned provider
- **THEN** only that provider is listed, and the always-on rows are hidden

#### Scenario: No match

- **WHEN** the query matches no provider
- **THEN** the empty state names the query

#### Scenario: Empty filter

- **WHEN** the field is empty
- **THEN** every provider is listed with the always-on rows first
