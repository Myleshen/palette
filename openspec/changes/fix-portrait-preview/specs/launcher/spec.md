## MODIFIED Requirements

### Requirement: Preview layout

`preview_layout` SHALL accept `auto`, `beside` or `below`. `auto` SHALL place
the preview beside the list when the fixed frame is wide enough and below it on
portrait frames. The preview SHALL take room from the list card and SHALL NOT
resize the window.

#### Scenario: Portrait auto layout

- **WHEN** `preview_layout = "auto"` on a portrait frame
- **THEN** the preview sits below the list

## ADDED Requirements

### Requirement: Below-list preview

In below mode the preview card SHALL align to the same column as the list card
and SHALL size its height to the selected content between a compact minimum
and a cap derived from panel height that keeps the list usable. Toggling
preview focus SHALL expand the card to the focused maximum and return to its
content height. Images SHALL scale to fit the available area, stay centred and
clip with rounded corners. Text previews SHALL scroll with uniform inner
padding on every side including the bottom.

#### Scenario: Content-aware height

- **WHEN** a short text entry is selected in the below preview
- **THEN** the preview card hugs the content instead of taking a fixed tall box
- **AND** a long entry grows the card up to the cap while the list keeps room

#### Scenario: Image fit

- **WHEN** an image entry is selected in the below preview
- **THEN** the image scales to fit the preview area by width and height and is centred with rounded clipping

#### Scenario: Text padding

- **WHEN** a long text or markdown entry is selected in the below preview
- **THEN** the text scrolls with inset on every side and the last line never touches the card edge

#### Scenario: Alignment

- **WHEN** the preview is shown below the list
- **THEN** the preview card and the list card share the same horizontal column

#### Scenario: Focus toggle

- **WHEN** preview focus is toggled in below mode
- **THEN** the card expands to the focused maximum and returns to its content height without changing the panel frame
