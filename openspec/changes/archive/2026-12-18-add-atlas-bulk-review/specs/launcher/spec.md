## ADDED Requirements

### Requirement: Selectable result rows

The host SHALL let a provider mark individual result rows as selectable. Only
selectable rows SHALL show a checkbox with a checked and unchecked state; rows
from providers that do not mark them SHALL render unchanged. The host SHALL
own the set of selected row ids and pass it to the provider when refreshing the
list.

#### Scenario: Non-selectable providers are unchanged

- **WHEN** a provider returns rows without marking them selectable
- **THEN** no checkbox is drawn and Space in list focus does not toggle a row

#### Scenario: Toggling with Space

- **WHEN** the list has focus, the highlighted row is selectable, and the user presses Space
- **THEN** that row toggles checked or unchecked, the action list does not run, and the panel stays open

#### Scenario: Toggling with the mouse

- **WHEN** the user clicks the checkbox on a selectable row
- **THEN** that row toggles checked or unchecked without activating the row

#### Scenario: Live count update

- **WHEN** the user toggles a selectable row
- **THEN** the provider is re-queried with the updated selection ids and any selection-count rows refresh without clearing the list or moving focus off the toggled row

### Requirement: Selection lifecycle

Selection SHALL persist across list refreshes and filter typing while the
selected rows remain present, SHALL drop rows that disappear from the results,
and SHALL clear when leaving the selecting scope, changing to a query outside
that scope, hiding the panel, or completing a bulk action. A cancelled
confirmation SHALL keep the selection.

#### Scenario: Filter hides a selected row

- **WHEN** two rows are selected and a filter leaves only one visible
- **THEN** only the visible row stays selected

#### Scenario: Leaving the scope

- **WHEN** the query changes to another provider, a plain query, or a
  non-selectable scope
- **THEN** the selection clears

#### Scenario: Panel hide clears selection

- **WHEN** the panel hides while rows are selected
- **THEN** the selection is empty on the next open

#### Scenario: Cancelled confirmation keeps selection

- **WHEN** a bulk action asks for confirmation and the user cancels
- **THEN** the selection and list stay as they were and nothing runs
