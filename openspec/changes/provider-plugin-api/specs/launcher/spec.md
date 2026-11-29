## MODIFIED Requirements

### Requirement: Prefix routing

A query that starts with the configured prefix character followed by a provider
or capability trigger SHALL be routed to that provider, or to the selected
implementation of that capability. The token SHALL match the longest declared
trigger when triggers share a prefix, and SHALL only bind when the token ends at
whitespace or end of input.

#### Scenario: Longest trigger wins

- **WHEN** the user types `/bwn secret`
- **THEN** the query goes to the Bitwarden notes provider with text `secret`
- **AND** it is never read as `/bw` with text `n secret`

#### Scenario: Absolute path is not a prefix

- **WHEN** the user types `/Users/me/project`
- **THEN** no provider is bound and the text stays a plain query

#### Scenario: Capability trigger

- **WHEN** the `passwords` capability has 1Password selected and the user types
  `/pw github`
- **THEN** the query goes to 1Password with text `github`, and switching the
  selected implementation keeps the same trigger

#### Scenario: Two plugins claim one trigger

- **WHEN** two installed plugins both declare the trigger `pw` and no preference
  is configured
- **THEN** the higher-priority plugin answers, the other stays installed, and
  Settings names both
