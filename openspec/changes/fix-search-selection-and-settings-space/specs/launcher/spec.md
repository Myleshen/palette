## ADDED Requirements

### Requirement: Result selection follows query and scope

Changing the effective query text or the rail scope SHALL reset the result
selection to the first row and scroll the result list to the top. The bang
search path SHALL follow the same rule. An unchanged query and scope SHALL keep
the selected row when results refresh, including cache or provider refresh, a
same-query re-run and returning from actions mode.

#### Scenario: Backspace re-ranks the list

- **WHEN** `blogs` is showing with `src` selected and the query is backspaced to `blog`
- **THEN** the selection moves to the first row of the new ranking and the preview follows it

#### Scenario: Typing forward resets selection

- **WHEN** the user has moved the selection down and edits the query
- **THEN** the selection returns to the first result immediately and stays there when results arrive

#### Scenario: Same-query refresh keeps the row

- **WHEN** the selection is moved down and results refresh for the same query and scope
- **THEN** the same row stays selected

#### Scenario: Scope switch resets selection

- **WHEN** the user switches to another provider rail scope
- **THEN** the selection returns to the first result

#### Scenario: Bang query changes reset selection

- **WHEN** a bang query is edited
- **THEN** the selection returns to the first bang row
- **AND** refreshing the same bang query keeps the selected row

#### Scenario: Actions mode keeps the owner row

- **WHEN** the user opens actions for a row, filters or closes them
- **THEN** filtering does not move the result selection and closing returns to the same selected row
