## ADDED Requirements

### Requirement: User templates

Palette SHALL ship one placeholder template per generated artifact under
`~/.config/palette/templates/`, with the location derived from `PalettePaths`.
It SHALL seed missing files on the first Apply and when the Templates card
opens, SHALL NOT overwrite an existing template, and SHALL fall back to the
built-in content when a template is missing.

#### Scenario: First apply seeds templates

- **WHEN** the templates directory does not exist and a palette is applied
- **THEN** every template is written with the built-in content

#### Scenario: Existing template is kept

- **WHEN** the user edited `kitty.conf` and an Apply runs
- **THEN** the template file is left exactly as the user saved it

#### Scenario: Deleted template falls back

- **WHEN** a template file is absent at render time
- **THEN** the generated file uses the built-in template content

### Requirement: Template set

The templates SHALL be `kitty.conf`, `ghostty.conf`, `zellij-theme.kdl`,
`nvim.lua`, `fish.fish`, `zsh.zsh`, `bat.tmTheme`, `delta.gitconfig`,
`btop.theme` and `yazi.toml`. `palette.json`, `palette.yaml`,
`palette.terminal-sexy.json` and the Starship copy SHALL NOT be templated.

#### Scenario: Data exports and Starship are untouched

- **WHEN** templates are seeded or reset
- **THEN** no `palette.*` export and no Starship file is created in the templates directory

### Requirement: Placeholder substitution

Templates SHALL use literal `{{token}}` placeholders for palette roles,
`ansi0`…`ansi15`, metadata, derived chip text and the computed target blocks.
A template MAY use any subset. Values SHALL keep the target's real format
(`#rrggbb`, fish without the hash, KDL/TOML/Lua quoting in the template).

#### Scenario: Colours stay live

- **WHEN** the user adds a comment or a font line to `kitty.conf` and the palette changes
- **THEN** the edit survives and the generated file carries the new colours

### Requirement: Unknown tokens

An unknown `{{token}}` SHALL fail rendering with a diagnostic naming the token
and the template file, and SHALL write no generated file.

#### Scenario: Unknown token

- **WHEN** a template contains `{{bogus}}`
- **THEN** rendering fails, the message names `bogus` and the template file, and no generated file is written

### Requirement: Render, validate, write

Palette SHALL read the user template or built-in, substitute placeholders,
prepend the Palette-owned header and validate the target format before writing
atomically. On validation failure Palette SHALL keep the previous generated
file, SHALL NOT advance the Revert snapshot, and SHALL report the target and
the error. Revert and backup semantics SHALL stay unchanged.

#### Scenario: Invalid KDL is rejected

- **WHEN** the user deletes a closing brace in `zellij-theme.kdl` and applies
- **THEN** `zellij.kdl` keeps its previous bytes, the snapshot is unchanged, and the status names `zellij-theme.kdl` and the brace error

#### Scenario: Header stays Palette-owned

- **WHEN** a user template omits the header
- **THEN** the generated file still opens with the source, theme, appearance and timestamp in the target's comment syntax

### Requirement: Reset templates

Settings → Theming SHALL show a Templates card near the Targets card with
"Open templates folder" and "Reset all templates". Reset SHALL require
confirmation, restore every template to the built-in content, and re-render
immediately when theming is enabled. The card SHALL state that colours stay
live and edits are kept until reset.

#### Scenario: Reset restores built-ins

- **WHEN** the user confirms Reset all templates
- **THEN** every file under the templates directory equals the built-in content

#### Scenario: Reset re-renders

- **WHEN** theming is enabled and the user resets templates
- **THEN** the generated files are rendered again without a second Apply

#### Scenario: Search finds them

- **WHEN** the user searches Settings for "templates", "customise" or "reset"
- **THEN** the Templates card is offered as a result

### Requirement: Built-in parity

Rendering the built-in templates SHALL produce exactly the bytes of the
renderer before templates were introduced, for every implemented target.

#### Scenario: Golden files

- **WHEN** the built-in templates are rendered for the pinned palette and metadata
- **THEN** every generated file matches its pre-template golden fixture byte for byte
