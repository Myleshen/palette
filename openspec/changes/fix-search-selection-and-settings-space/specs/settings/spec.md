## ADDED Requirements

### Requirement: Settings follows across Spaces

The Settings window SHALL join all Spaces and appear alongside full-screen
apps, matching the launcher and other Palette windows, while remaining a normal
titled window at the normal level. It SHALL stay visible when switching Spaces
or activating another app.

#### Scenario: Switching Spaces

- **WHEN** Settings is open and the user or Amethyst switches to another Space
- **THEN** Settings remains visible on the new Space

#### Scenario: Full-screen app

- **WHEN** Settings is open while a full-screen app is active
- **THEN** Settings can appear over that app's Space
