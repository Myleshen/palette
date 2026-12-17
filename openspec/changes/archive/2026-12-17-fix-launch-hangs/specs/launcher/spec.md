## MODIFIED Requirements

### Requirement: Provider deadline and failures

Provider searches SHALL share a 300 ms deadline per keystroke for plain global
queries, and bound `/trigger` searches SHALL have a bounded 10 s deadline. The
deadline and provider work SHALL run independently of the cooperative pool, so
blocking provider work cannot delay timeout or hold the list. A provider that
misses the deadline SHALL NOT hold the list. A failed provider, tool or launch
SHALL surface a visible row, status line or diagnostic rather than failing
silently.

#### Scenario: Slow provider

- **WHEN** one provider is still working after 300 ms
- **THEN** the other results are shown and the slow provider is listed as timed out

#### Scenario: Many blocking providers

- **WHEN** more than 24 providers block synchronously past the 300 ms deadline
- **THEN** the search returns near the deadline with the fast provider's rows

#### Scenario: Bound provider times out

- **WHEN** a `/trigger` provider does not answer within its 10 s deadline
- **THEN** the search finishes with an empty list and a visible timeout diagnostic

#### Scenario: Missing tool

- **WHEN** a provider needs `fd`, `fzf`, `zellij`, `bw` or `gh` and it is absent
- **THEN** the panel offers an install row naming the tool
- **AND** nothing is installed automatically

## ADDED Requirements

### Requirement: Launch prompts never block the launcher

Launch and hotkey handling SHALL NOT call a blocking modal. Missing-tool and
home-indexing prompts SHALL be presented as sheets attached to the visible
panel, or remain pending until the panel opens or the choice is changed in
Settings, and the first search SHALL run without waiting for an answer.

#### Scenario: Missing tools at launch

- **WHEN** an enabled provider needs a missing tool and Palette launches
- **THEN** the panel opens and answers searches immediately, and the missing-tools sheet appears on the panel unless already acknowledged in Settings

#### Scenario: Home indexing consent at launch

- **WHEN** home indexing has no stored consent and Palette launches
- **THEN** the panel and narrow-scope prewarm proceed without waiting, and the consent sheet appears when the panel is shown

#### Scenario: Prompt answered in Settings

- **WHEN** the user acknowledges the missing tool in Settings before opening the panel
- **THEN** the queued sheet is skipped and the launcher has no pending prompt

#### Scenario: Panel closed under a sheet

- **WHEN** a prompt sheet is dismissed because the panel closed
- **THEN** the prompt stays pending for the next panel open and the app stays responsive

### Requirement: Launch maintenance waits for the first search

Launch clipboard image sweep, migration VACUUM and retention maintenance SHALL
wait until the first search completes, or an idle fallback fires, plus a
settle delay, so the first search's store reads are not queued behind them.
Explicit or periodic maintenance SHALL still run immediately.

#### Scenario: First query with maintenance pending

- **WHEN** Palette launches and the first search runs while launch maintenance is waiting
- **THEN** the search's frecency and learned-ranking reads finish and rows appear before maintenance touches the store

#### Scenario: Idle launch

- **WHEN** the panel is not opened after launch
- **THEN** launch maintenance still runs after the idle fallback and settle delay

#### Scenario: Explicit maintenance

- **WHEN** periodic or explicit maintenance runs after launch
- **THEN** it starts immediately and is not held by the first-search gate

### Requirement: Login-item work stays off launch

Login-item registration, reconciliation and LaunchServices refresh SHALL run
off the main actor after the launch and panel path. Process output SHALL be
drained while the child runs and the command SHALL be bounded by a timeout.

#### Scenario: Large sfltool output

- **WHEN** `sfltool dumpbtm` writes more than 256 KB to stdout
- **THEN** the launch is not blocked and the path lookup completes or times out cleanly

#### Scenario: Stalled command timeout

- **WHEN** a login-item or LaunchServices command stalls past its timeout
- **THEN** its process group is terminated and launch continues unaffected
