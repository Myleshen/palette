## ADDED Requirements

### Requirement: Theming writes presentation directives only

Cross-app theming SHALL change only presentation: colour files, theme
selections and include blocks. It SHALL NOT set a shell, prompt, aliases,
options, bindings or `PATH` in any application config.

#### Scenario: zellij keeps the user's shell

- **WHEN** a palette is applied with zellij selected
- **THEN** the managed zellij block sets the palette table and `theme`, `theme_dark` and `theme_light` names, and contains no `default_shell` line

#### Scenario: Old zellij block is repaired

- **WHEN** launch finds `default_shell` inside Palette's zellij managed block
- **THEN** the palette is re-applied and the block is rewritten without that line

### Requirement: zsh colour target

Palette SHALL support a zsh target that writes `zsh.zsh` under the theme
directory with colour variables only: `CLICOLOR`, `LSCOLORS` and `LS_COLORS`.
It SHALL install one managed block in `~/.zshrc` containing a single
`source <absolute path>` line, and SHALL create `~/.zshrc` when it does not
exist.

#### Scenario: First apply creates the file

- **WHEN** `~/.zshrc` does not exist and zsh is applied
- **THEN** Palette creates the file with one marked block whose only body line sources the generated file

#### Scenario: zsh file is colours only

- **WHEN** `zsh.zsh` is generated
- **THEN** it sets `CLICOLOR`, `LSCOLORS` and `LS_COLORS` and sets no `PROMPT`, `RPROMPT`, `STARSHIP_CONFIG`, alias, option, binding or `PATH`

## MODIFIED Requirements

### Requirement: Generated targets

Palette SHALL write generated files under `~/.config/palette/theme/`:
`kitty.conf`, `ghostty.conf`, `zellij.kdl`, `nvim.lua`, `fish.fish`,
`zsh.zsh`, `bat.tmTheme`, `gitconfig-delta`, `btop.theme`, `yazi.toml`,
`starship-theme.toml`, `starship-palette.fish` and `palette.json`. Every file
SHALL open with a header naming source, theme, appearance and timestamp in that
format's real comment syntax.

#### Scenario: Generated Lua and KDL

- **WHEN** a palette is applied
- **THEN** `nvim.lua` uses `--` comments and `zellij.kdl` uses `//` comments

#### Scenario: bat XML

- **WHEN** `bat.tmTheme` is written
- **THEN** the XML declaration leads the file and the comment follows it

#### Scenario: zsh colours

- **WHEN** zsh is selected
- **THEN** `zsh.zsh` is written under the theme directory with `#` comments

#### Scenario: Machine-readable handoff

- **WHEN** an apply completes
- **THEN** `palette.json` records source, theme id, appearance, background, foreground, accent and ANSI 0–15

### Requirement: Non-destructive Revert

Revert SHALL strip Palette's blocks, restore the previous generated set in one
atomic step, keep user edits made outside the block, and SHALL NOT stack. A
failed Revert SHALL be reported and SHALL be retryable.

#### Scenario: Revert after hand edits

- **WHEN** the user added unrelated settings to kitty.conf and then chooses Revert
- **THEN** the palette block is removed and those settings survive

#### Scenario: Revert after zsh

- **WHEN** the user reverts after zsh was applied
- **THEN** the `~/.zshrc` block is removed, an existing file keeps the rest of its contents, and a file Palette created is deleted when nothing else remains

#### Scenario: Revert twice

- **WHEN** Revert runs twice in a row
- **THEN** only the one previous generated set is restored

#### Scenario: Revert fails

- **WHEN** a config cannot be written during Revert
- **THEN** the failure is shown, no partial state is left, and Revert can be retried
