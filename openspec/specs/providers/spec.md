# providers Specification

## Purpose

How built-in providers expose extra actions and stay fast: Atlas inbox review (including selectable bulk review) and stale-while-revalidate caching for shell-out providers.

## Requirements

### Requirement: Atlas review scope

The Atlas provider SHALL treat `/atlas review` and `/atlas review <filter>` as
an inbox-only selecting scope. It SHALL return matching inbox documents as
selectable rows, always include a **Mark all M reviewed** row for the whole
inbox count M when non-empty, and prepend a **Review N selected** row only when
N selected inbox paths are visible. Document rows SHALL keep Open as their
primary action. Normal `/atlas` SHALL remain unchanged with no selectable rows.

#### Scenario: Review scope lists only inbox documents

- **WHEN** the user opens `/atlas review`
- **THEN** only artifacts carrying the review marker appear as selectable rows plus the whole-inbox action row; acked files and docs are absent

#### Scenario: Selected count row appears

- **WHEN** the user ticks two inbox rows in `/atlas review`
- **THEN** the top row reads "Review 2 selected" and carries the two selected paths

#### Scenario: Filter inside review scope

- **WHEN** the user types `/atlas review alpha`
- **THEN** only matching inbox rows are listed while the whole-inbox row still reports the full inbox count

#### Scenario: Empty inbox

- **WHEN** the review inbox has no marked artifacts and the user opens `/atlas review`
- **THEN** the provider returns no rows

#### Scenario: Enter still opens the document

- **WHEN** a document row is highlighted in `/atlas review` and the user presses Return
- **THEN** the document opens as in the normal Atlas scope

### Requirement: Atlas selected batch review

Activating **Review N selected** SHALL ask for confirmation and then invoke
atlas once as `atlas review <paths...>`, each selected path as its own argv
entry. The payload SHALL contain only selected and currently visible inbox
paths. Single-row Mark Reviewed SHALL keep its existing behaviour.

#### Scenario: Batch runs one process call

- **WHEN** the user confirms "Review 2 selected" for two paths, one containing a space
- **THEN** atlas is invoked once as `atlas review <path1> <path2>` with the paths as separate argv entries

#### Scenario: Cancel runs nothing

- **WHEN** the user dismisses the confirmation prompt
- **THEN** atlas is not invoked, the selection remains, and no failure status is shown

### Requirement: Atlas whole-inbox review

Activating **Mark all M reviewed** SHALL ask for confirmation and then invoke
atlas once as `atlas review --all`. An empty selection or an empty inbox SHALL
be a no-op with no prompt and no atlas invocation.

#### Scenario: Mark all reviewed

- **WHEN** the user confirms "Mark all 2 reviewed"
- **THEN** atlas is invoked once as `atlas review --all`

#### Scenario: Empty selection is a no-op

- **WHEN** a batch action has no paths or the inbox is empty
- **THEN** no prompt is shown and atlas is not invoked

### Requirement: Atlas batch review outcomes

On success the provider SHALL invalidate its cache, notify
`Reviewed N document(s)`, clear the selection, refresh the list, and keep the
panel open. On failure it SHALL notify `atlas review failed: <message>` and
report the error. A missing atlas binary SHALL notify `atlas is not installed`
and report the missing tool.

#### Scenario: Success feedback

- **WHEN** atlas exits zero for a batch review of two documents
- **THEN** the notification says "Reviewed 2 documents", selection clears, and the list refreshes with the panel open

#### Scenario: Failure is visible

- **WHEN** atlas exits non-zero for a batch review
- **THEN** the provider notifies `atlas review failed: <message>` and reports the failure

#### Scenario: Missing atlas

- **WHEN** atlas is not installed and the user triggers a batch review
- **THEN** the provider notifies `atlas is not installed` and reports the missing tool

### Requirement: Atlas sandbox home

When `PALETTE_HOME` is set, Atlas default state, preview and index paths SHALL
resolve under that home rather than the real user home, so scripted runs never
read or mutate the real atlas state.

#### Scenario: Scripted sandbox paths

- **WHEN** `PALETTE_HOME` points at a sandbox directory
- **THEN** Atlas reads `state.json` from and writes previews under that directory
