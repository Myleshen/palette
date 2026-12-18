## ADDED Requirements

### Requirement: Nvim snap preserves palette roles

The nvim theme snap SHALL treat every colour Palette defines as a palette
colour, so role-coloured groups (Normal, comments, Visual/VisualNOS) keep
their assigned colour while foreign plugin colours snap to the palette.

#### Scenario: Vivid Visual selection

- **WHEN** a Vivid wallpaper palette is applied and Neovim runs
- **THEN** Visual/VisualNOS background equals the palette selection colour,
  not an ANSI approximation that can match the editor background

### Requirement: Unedited templates follow built-in updates

Seeded template files SHALL be tracked by a content hash. A template the user
has not edited SHALL be replaced when the built-in changes; an edited template
SHALL be kept until the user resets it.

#### Scenario: Built-in fix reaches an untouched seeded template

- **WHEN** Palette updates and a seeded template still matches its recorded hash
- **THEN** the template is rewritten with the new built-in content

#### Scenario: User edit survives

- **WHEN** the template differs from the recorded hash
- **THEN** Palette leaves it unchanged
