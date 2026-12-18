# Theming Specification

## Purpose

Cross-app theming: deriving one palette from the Palette theme or the desktop
wallpaper and carrying it into each app config inside a managed block, with a
one-step Revert. See [ADR 0006](../../decisions/0006-managed-includes-non-destructive-revert.md)
and [ADR 0003](../../decisions/0003-wallpaper-picking-owns-palette.md).

## Requirements

### Requirement: Palette source

`[theming] source` SHALL accept `theme` or `wallpaper`. While it is `wallpaper`,
applying a theme SHALL be refused with a visible explanation; the source SHALL
only change through an explicit control (Settings source picker or the deck
toggle).

#### Scenario: Theme source

- **WHEN** `source = "theme"` and `theme = "catppuccin-mocha"`
- **THEN** the generated files carry that theme's palette

#### Scenario: Off by default

- **WHEN** `[theming]` is absent
- **THEN** no app config is touched and no generated files are written

#### Scenario: Theme pick while wallpaper owns the palette

- **WHEN** the user applies a theme from the browser, `/theme` or the deck and
  `source = "wallpaper"`
- **THEN** nothing is written, the source stays `wallpaper`, and a status names
  the reason and how to switch

#### Scenario: Explicit switch to theme colours

- **WHEN** the user picks Theme in the Settings source control or the deck toggle
- **THEN** the source becomes `theme` and the current theme is applied

### Requirement: Wallpaper palette extraction

Wallpaper palettes SHALL use pywal's pipeline: quantise the picture to sixteen
colours, order dark to light, fill `color0`…`color15`, with `color0` as
background and `color15` as foreground. Faithful SHALL map `saturation` and
`contrast` to pywal's `--saturate` and `--contrast`; Vivid SHALL keep the
extraction and saturation lift but replace `--contrast` with its variant
transform. Slots 1–14 SHALL be the image's own colours. See
[ADR 0004](../../decisions/0004-pywal-wallpaper-extraction.md).

#### Scenario: Light picture

- **WHEN** `source = "wallpaper"` and the desktop picture is light
- **THEN** the extracted palette uses the light variant's slot ordering

#### Scenario: Adjustments

- **WHEN** `saturation = 0.4` and `contrast = 3.0` are configured and the user
  applies Faithful
- **THEN** those pywal adjustments are applied to the extracted palette

#### Scenario: Vivid adjustments

- **WHEN** `saturation = 0.2` and `contrast = 3.0` are configured and the user
  applies Vivid
- **THEN** Vivid uses the 0.4 saturation floor and its background-based ANSI
  transform instead of pywal `--contrast`

### Requirement: Theme id resolution

A stored theme reference SHALL resolve as an id first, then as a display name,
and SHALL be rewritten to the id. A value that resolves to nothing SHALL NOT
silently apply Default Dark; it SHALL report the failure and keep the last good
palette.

#### Scenario: Display name stored

- **WHEN** `[theming] theme = "Ghostty · AlxPro Dark"`
- **THEN** it is stored as `ghostty-alxpro-dark` and applies that theme

#### Scenario: Unknown id

- **WHEN** `[theming] theme = "ghostty-does-not-exist"`
- **THEN** Apply reports that the theme is unknown and the current palette stays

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

### Requirement: Starship remap

Starship theming SHALL never edit `starship.toml`. Palette SHALL write a
remapped copy, replacing colour names in `style`/`format` values with palette
hex and moving `[palettes.<name>]` values to the nearest palette colour in
OKLab, keeping keys and prompt format. `starship-palette.fish` SHALL export
`STARSHIP_CONFIG` to that copy.

#### Scenario: Existing prompt

- **WHEN** a user has a custom `starship.toml`
- **THEN** the generated copy keeps every module and format line and `starship.toml` is unchanged

#### Scenario: Missing or invalid starship.toml

- **WHEN** `starship.toml` is absent or does not parse
- **THEN** a minimal default copy is written with a notice

### Requirement: Managed blocks

Palette SHALL only change an app config inside a block delimited by
`# >>> palette theme >>>` and `# <<< palette theme <<<`, using the file's own
comment token. Content outside the block SHALL never be rewritten.

#### Scenario: Existing user settings

- **WHEN** kitty.conf already has user settings and theming is applied
- **THEN** only the marked block is added or replaced

#### Scenario: One block per file

- **WHEN** the same palette is applied a second time
- **THEN** each app config contains exactly one palette block

### Requirement: Target selection and removal

Unchecking one target SHALL remove only that target's block. Disabling theming
SHALL remove every block and SHALL restore `[theming] enabled = false`. If
Palette created a config that did not exist, removal SHALL delete the file
instead of leaving an empty one, and SHALL only delete it when nothing else
remains.

#### Scenario: Unchecking one target

- **WHEN** the user unchecks Ghostty
- **THEN** only Ghostty's marked block is removed and the other blocks stay

#### Scenario: Palette-created file

- **WHEN** a config consists only of Palette's block and the target is unchecked
- **THEN** the file is deleted

#### Scenario: Reset Theming

- **WHEN** the user resets the Theming pane
- **THEN** every installed include block is removed before defaults are written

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

### Requirement: Apply semantics

An Apply SHALL record the applied theme id in `[theme]` so the launcher, the
embedded terminal and the other apps share one palette. Apply SHALL NOT enable
theming by itself, and it SHALL NOT overwrite a deliberate Theme override
setting for other apps.

#### Scenario: Applying a theme

- **WHEN** the user applies `default-dark`
- **THEN** `[theme]` names it and the launcher, terminal and generated files agree

#### Scenario: Override preserved

- **WHEN** a Theme override is set for other apps
- **THEN** Apply does not silently clear it

### Requirement: Restart policy per target

kitty SHALL recolour live over its unix socket, with one restart needed the
first time the managed block adds `allow_remote_control socket-only`. Ghostty,
Neovim/Neovide, fish, Starship, bat, delta and btop SHALL take effect on the
documented reload or restart; zellij SHALL need a new session. bat SHALL run
`bat cache --build` after linking its theme.

#### Scenario: Recolour a running kitty

- **WHEN** a second apply runs after kitty's include is installed
- **THEN** running kitty windows recolour without a restart

#### Scenario: zellij palette

- **WHEN** a zellij palette is applied
- **THEN** the status line says a new session is required

#### Scenario: btop and yazi are manual

- **WHEN** btop or yazi is a target
- **THEN** the row says the palette needs a restart or a manual merge

### Requirement: Partial target failure

A target whose config is unreadable or at a nonstandard path SHALL be reported
with the path Palette uses, and SHALL NOT block the other targets. Apply SHALL
report success per target, not only overall.

#### Scenario: Unreadable Neovim config

- **WHEN** `init.lua` cannot be read
- **THEN** the Neovim row reports the path and failure while other targets still apply

### Requirement: Wallpaper following

`source = "wallpaper"` SHALL sample the current desktop picture. With
`follow_wallpaper = true` Palette SHALL check the desktop picture URL every five
seconds and re-apply when it changes. A wallpaper palette SHALL recolour the
launcher and the live embedded terminal without restarting a shell.

#### Scenario: Desktop picture changes

- **WHEN** `follow_wallpaper = true` and the user sets a new picture in System Settings
- **THEN** the palette re-applies within five seconds

#### Scenario: No theme file to name

- **WHEN** a wallpaper palette is applied
- **THEN** it is sampled again at launch because no theme id exists

### Requirement: Launch repair

On launch Palette SHALL migrate a display-name `theme` value to its id, repair a
stale `palette.json` id or pre-2.20 `#`-prefixed Lua/KDL header with one silent
re-apply, and report an unknown target id or invalid `dark_mode` as a
diagnostic.

#### Scenario: Old generated file

- **WHEN** `~/.config/palette/theme/nvim.lua` starts with a `#` header
- **THEN** one silent re-apply rewrites it with the current syntax

#### Scenario: Invalid dark_mode

- **WHEN** `dark_mode = "dim"`
- **THEN** control reports the invalid value and uses `auto`

### Requirement: Launch palette push

When theming is enabled and a supported terminal is already running, Palette
SHALL push the current generated palette to that terminal once at launch,
without rewriting generated files, restarting the terminal or changing the
configured source.

#### Scenario: Terminal was running before Palette

- **WHEN** Palette launches with `[theming] enabled = true` and a kitty process
  that Palette manages is already running
- **THEN** the running kitty adopts the current palette without a file rewrite

#### Scenario: Theming disabled

- **WHEN** Palette launches with `[theming] enabled = false`
- **THEN** no palette is pushed to any running terminal

#### Scenario: Push fails

- **WHEN** the terminal's socket is gone or refuses the command
- **THEN** the failure is logged and the launch continues; no restart prompt is
  raised for a terminal the user did not open through Palette

### Requirement: Wallpaper follow starts at launch

When `[theming] enabled = true`, `source = "wallpaper"` and
`follow_wallpaper = true`, Palette SHALL poll the desktop picture from launch,
so a desktop change is picked up without touching Settings or relaunching.

#### Scenario: Launch then change the desktop

- **WHEN** Palette launches in wallpaper-follow mode and the desktop picture
  later changes
- **THEN** the palette files and Palette's own theme update on the next poll

#### Scenario: Follow disabled

- **WHEN** `follow_wallpaper = false`
- **THEN** no poll is installed and a desktop change does nothing

### Requirement: Zellij UI roles follow the palette

The generated zellij theme SHALL define the tab bar, status bar, pane frames and
exit-code roles from the palette, with readable foregrounds, not only the base
ANSI palette.

#### Scenario: Tab bar and frames

- **WHEN** the generated zellij theme is active
- **THEN** the tab bar, status bar, selected/unselected tabs and pane frames use
  the palette's accent, surface and muted roles

#### Scenario: Exit codes

- **WHEN** a command succeeds or fails in a pane
- **THEN** the exit-code indicator uses the palette's green or red with a
  readable foreground

### Requirement: Standard palette export

Every successful apply SHALL write the active palette as a base16 scheme and as
terminal.sexy JSON in the generated theme directory, so another tool can read
Palette's colours without an adapter.

#### Scenario: Apply writes both files

- **WHEN** a theme or wallpaper palette is applied
- **THEN** `palette.yaml` and `palette.terminal-sexy.json` exist and carry that
  palette's colours

#### Scenario: Slot mapping

- **WHEN** the files are read
- **THEN** `base00` is the background, `base05` the foreground, `base08`–`base0F`
  the ANSI hues in base16 order, and terminal.sexy's `color_01`…`color_16` are
  ANSI 0…15

#### Scenario: Backup and revert

- **WHEN** the palette is reverted
- **THEN** both files return to the previous palette with the rest of the set

### Requirement: Transparency is preserved

When the user's terminal or Neovide is configured to be translucent, the
generated nvim file SHALL NOT paint an opaque normal background over it.

#### Scenario: Auto detection

- **WHEN** `[theming] transparent = "auto"` and kitty, ghostty or the nvim lua
  files configure an opacity below 1
- **THEN** `Normal` and `NormalNC` carry the foreground without a background

#### Scenario: Explicit off

- **WHEN** `transparent = "off"`
- **THEN** `Normal` keeps the palette background even if a terminal is
  translucent

#### Scenario: No transparency configured

- **WHEN** `transparent = "auto"` and no opacity setting is found
- **THEN** the opaque palette background is emitted as before

### Requirement: One wallpaper on every Space

Applying a wallpaper SHALL set the same picture on every Space of every display,
not only the Space that is active when the apply runs.

#### Scenario: Several Spaces

- **WHEN** the user applies a wallpaper while the Mac has more than one Space
- **THEN** every Space's desktop picture is that wallpaper after the apply

#### Scenario: Space switched later

- **WHEN** the user switches to another Space
- **THEN** the wallpaper and the palette Palette sampled match

#### Scenario: Store unavailable

- **WHEN** the wallpaper store cannot be read or written
- **THEN** the per-display picture is still set, the failure is logged, and the
  apply reports success for the picture itself

### Requirement: Complete nvim highlight coverage

The generated nvim file SHALL paint the base, treesitter, diagnostic, diff/git,
statusline, file-tree and picker highlight groups, so a LazyVim session shows
the palette everywhere rather than keeping the previous colorscheme in plugin
groups.

#### Scenario: Plugin groups follow the palette

- **WHEN** the generated file is applied in a LazyVim session
- **THEN** lualine, neo-tree, telescope/snacks and diagnostic groups carry
  Palette colours

#### Scenario: Unknown group

- **WHEN** a plugin defines a group Palette does not name
- **THEN** it links to a painted base group instead of keeping a stale colour

### Requirement: Transparent panels stay see-through

When the palette is applied with a transparent background, the generated nvim
file SHALL paint panel and full-window groups without a background, while
floating windows and statusline bars keep their surface so they stay legible.

#### Scenario: neo-tree and the dashboard

- **WHEN** the generated file is applied with transparency on
- **THEN** NeoTreeNormal, NeoTreeCursorLine and SnacksDashboardHeader carry no
  background, and NormalFloat, SnacksPicker and StatusLine still do

### Requirement: System appearance follows the palette

With `system_appearance = "auto"`, applying a light or dark palette SHALL switch
the macOS appearance to match it, and SHALL report when the automation
permission is denied rather than failing silently.

#### Scenario: Light palette while macOS is dark

- **WHEN** a light theme is applied and macOS is in dark mode
- **THEN** macOS switches to light and the apply reports it

#### Scenario: Off

- **WHEN** `system_appearance = "off"`
- **THEN** the macOS appearance is never changed

#### Scenario: Permission denied

- **WHEN** the System Events automation is denied
- **THEN** the palette still applies and a notice names the permission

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

### Requirement: Wallpaper palette variants

A wallpaper SHALL be extractable in two variants and the variant SHALL NOT be
stored in config or remembered per wallpaper. Faithful SHALL use the configured
`saturation` and `contrast` unchanged and SHALL remain byte-identical to
pywal's pipeline. Vivid SHALL keep the extraction with `saturation` raised to
at least 0.4; an explicit saturation above the floor SHALL win, and an explicit
`contrast` SHALL apply to Faithful only and SHALL NOT be routed through pywal
`--contrast` for Vivid.

#### Scenario: Vivid on a smoked-black picture

- **WHEN** the user applies a near-monochrome wallpaper with Vivid
- **THEN** the ANSI slots come from that picture with more saturation than
  Faithful, sit in the readable contrast band and stay pairwise distinct, and
  the UI roles keep their readability floors

#### Scenario: Explicit settings win

- **WHEN** `saturation = 0.8` and `contrast = 6` are configured
- **THEN** Faithful uses both values while Vivid uses saturation 0.8 above its
  floor and its background contrast band

#### Scenario: Explicit contrast stays

- **WHEN** `contrast = 3` is configured and the user applies Faithful or Vivid
- **THEN** Faithful uses pywal `--contrast = 3` while Vivid uses its background
  contrast band and ignores pywal `--contrast`

#### Scenario: Faithful is unchanged

- **WHEN** the user applies Faithful
- **THEN** the palette is byte-identical to the output before variants existed

### Requirement: Variant is recorded for diagnostics only

`palette.json` SHALL record which variant produced the file. Nothing SHALL read
that value back to choose a later apply, and the follow-wallpaper, launch
re-derive and repair paths SHALL always use Faithful.

#### Scenario: Recorded variant

- **WHEN** a wallpaper is applied with Vivid
- **THEN** `palette.json` records `wallpaper_variant = "vivid"`

#### Scenario: Next apply is independent

- **WHEN** Vivid was applied and a follow-wallpaper tick or launch repair runs
- **THEN** the new palette is Faithful, regardless of the recorded value

### Requirement: Settings offers both palettes

The Settings wallpaper card SHALL show both palettes' sixteen colours with an
"Apply Faithful" and an "Apply Vivid" action. Either action SHALL extract from
the desktop picture with that variant, apply the palette to Palette and the
selected targets, and record `source = "wallpaper"`. The two actions SHALL stay
available while the source is Theme, and a failure SHALL be shown next to the
card.

#### Scenario: Apply Vivid from Settings

- **WHEN** the user presses "Apply Vivid" on the wallpaper card
- **THEN** the palette is extracted with Vivid, applied, `palette.json` records
  Vivid and the source becomes wallpaper

#### Scenario: Failure is inline

- **WHEN** the desktop picture cannot be read
- **THEN** the card shows the error instead of a success message

#### Scenario: Source is Theme

- **WHEN** `source = "theme"` and the wallpaper card is shown
- **THEN** both Apply actions are still pressable and switch the source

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

### Requirement: Selection contrast

The selection background SHALL contrast with the body background at 2.0:1 or
more, and the selection foreground SHALL contrast with the selection background
at 4.5:1 or more, for wallpaper-derived palettes and resolved themes. Theme
loading SHALL repair a low selection background before repairing its foreground
against it, keeping hue, reporting the change and leaving passing palettes
untouched. Generated targets and the launcher SHALL use the palette selection
pair.

#### Scenario: Wallpaper selection band

- **WHEN** a dark wallpaper extracts a selection background only 1.25:1 against the background
- **THEN** the palette mixes the selection background toward the foreground until it reaches 2.0:1, and the selection foreground clears 4.5:1 on the repaired band

#### Scenario: Curated theme selection band

- **WHEN** a bundled theme's authored selection background is below 2.0:1 against its background
- **THEN** loading or repository repair moves it clear of the background and repairs its foreground on the new band

#### Scenario: Validation warns

- **WHEN** a theme's selection background is below 2.0:1 against its background
- **THEN** validation records a warning naming the selection background

#### Scenario: Idempotent repair

- **WHEN** repair runs on a palette whose selection pair already clears both floors
- **THEN** no colour changes

#### Scenario: Fish search match

- **WHEN** the fish theme is generated
- **THEN** `fish_color_search_match` uses the palette's selection foreground and background, not `elevated`

#### Scenario: Neovim Visual with transparency

- **WHEN** the nvim theme is generated with transparent backgrounds
- **THEN** Visual and VisualNOS use the selection foreground and keep the selection background, while panels stay transparent

#### Scenario: Neovim selection pair

- **WHEN** a low-contrast selection theme is repaired and rendered for nvim
- **THEN** the generated file carries the repaired selection background and foreground as the Visual pair

### Requirement: Per-host transparency detection

Transparency detection SHALL read kitty opacity, Ghostty opacity, Neovide
whole-window opacity, Neovide normal-background opacity and forced transparency
separately. Terminal opacity SHALL remove panel backgrounds only in terminal
Neovim. Neovide normal-background opacity SHALL keep `Normal` and panel
backgrounds; Neovide whole-window opacity or forced transparency SHALL remove
them under Neovide.

#### Scenario: Kitty opacity only

- **WHEN** kitty has `background_opacity 0.6` and Neovide has no opacity override
- **THEN** terminal Neovim drops panel backgrounds and Neovide keeps `Normal`'s
  background

#### Scenario: Neovide normal opacity only

- **WHEN** Neovide has `neovide_opacity = 1.0` and `neovide_normal_opacity = 0.6`
- **THEN** `Normal` and panel backgrounds remain in the generated editor file

#### Scenario: Neovide whole-window opacity

- **WHEN** Neovide has `neovide_opacity < 1`
- **THEN** panel backgrounds are removed only under Neovide

#### Scenario: Forced and disabled transparency

- **WHEN** transparency is forced on, or set off while hosts are translucent
- **THEN** forced on removes panel backgrounds for both hosts and off keeps the
  opaque palette background

### Requirement: Shared editor runtime host selection

The generated editor file SHALL choose opaque or transparent highlight groups
at runtime when terminal and Neovide transparency modes differ, so terminal
opacity never strips Neovide's background. When both modes agree the single
group table SHALL match the opaque or transparent output.

#### Scenario: Mixed hosts

- **WHEN** kitty is translucent and Neovide is opaque
- **THEN** the shared file renders both group tables and selects the opaque one
  under Neovide

#### Scenario: Legacy custom template

- **WHEN** a custom nvim template still uses the legacy highlight token
- **THEN** it remains valid and strips only when both hosts strip

### Requirement: Blended backdrop contrast floors

When transparency is active, wallpaper palette extraction SHALL blend the
palette background over the wallpaper average at `1 - opacity`, using the
lowest active host opacity. Foreground, muted, accent/cursor and ANSI 1–14
SHALL clear their floors against both the opaque background and the blended
backdrop; selection separation and selection/cursor text SHALL clear their
pairs.

#### Scenario: Dark palette over bright wallpaper

- **WHEN** a dark wallpaper palette is extracted with a bright backdrop at
  0.6 opacity
- **THEN** foreground, muted, accent, cursor and ANSI slots clear their floors
  against both the opaque background and the blended backdrop

#### Scenario: Light palette over bright wallpaper

- **WHEN** a light wallpaper palette is extracted with transparency active
- **THEN** all text roles and ANSI slots clear the same floors against both
  backgrounds

#### Scenario: Vivid ceiling

- **WHEN** Vivid is extracted with transparency active
- **THEN** ANSI slots stay within the 4.5:1 floor and 12:1 ceiling against the
  opaque background

### Requirement: Faithful transparency parity

Opaque Faithful extraction SHALL remain byte-identical to pywal's pipeline.
With transparency active, Faithful SHALL adjust only colours failing the
backdrop floors and leave passing colours unchanged; no extra adjustment SHALL
run when transparency is off or absent.

#### Scenario: No transparency

- **WHEN** transparency is off or absent
- **THEN** Faithful extraction is unchanged byte for byte

#### Scenario: Transparent Faithful repair

- **WHEN** Faithful is extracted with transparency active
- **THEN** failing slots move only as far as the floors require and passing
  slots keep their pywal colours

### Requirement: Auto appearance with transparency

When `dark_mode = auto` and transparency is active, appearance selection SHALL
compare the dark and light candidate palettes' worst-case contrast against the
blended backdrop, breaking ties by mean contrast then average wallpaper
luminance. Explicit dark or light appearance SHALL always win.

#### Scenario: Mid-grey picture with translucent host

- **WHEN** a mid-grey picture that the opaque luminance rule calls dark is
  extracted in auto mode with transparency active
- **THEN** the appearance chosen is the candidate with the better worst-case
  blended contrast

#### Scenario: Explicit appearance always wins

- **WHEN** the user chooses dark or light with transparency active
- **THEN** that appearance is used regardless of the comparison

### Requirement: Vivid monochrome hue

Vivid SHALL NOT use hue zero to invent a red tint on achromatic wallpaper
slots. It SHALL derive neutral-slot hue from the picture's dominant chromatic
pixels when any exist, otherwise use a cool accent hue around 210° with varied
hue, saturation and lightness so monochrome ANSI slots stay distinct and
inside the contrast band. Faithful output SHALL remain unchanged.

#### Scenario: Pure greyscale Vivid

- **WHEN** a purely greyscale picture is extracted with Vivid in dark or light
  appearance
- **THEN** slots carry a cool hue rather than red, keep saturation and
  distinctness, and stay inside the contrast band

#### Scenario: Mostly grey picture with a colour accent

- **WHEN** a mostly grey picture contains dominant saturated colour pixels
- **THEN** Vivid's neutral slots take that dominant hue rather than red

### Requirement: One palette per apply

A single apply SHALL render every generated file from one palette and
metadata. The palette export, standard exports, and themed terminal and editor
files SHALL agree on background, foreground and ANSI after an apply, including
when switching wallpaper variants.

#### Scenario: Variant switch consistency

- **WHEN** the same wallpaper is applied as Faithful then Vivid
- **THEN** the palette export, kitty, Ghostty, Neovim, fish and base16 files all
  carry the newly applied palette's background, foreground and ANSI

### Requirement: Vivid ANSI contrast band

Vivid SHALL preserve each ANSI hue slot 1–6 and 9–14's hue and saturation while
moving HSL lightness only toward the readable extreme (lighter on dark
backgrounds, darker on light ones) until the slot sits between 4.5:1 and 12:1
against the actual extracted background. Bright slots 9–14 SHALL move a further
lightness step from their base slot so they never collapse. Vivid SHALL NOT
desaturate or wash colours out to near-white.

#### Scenario: Vivid on a dark picture

- **WHEN** the user applies a dark picture with Vivid
- **THEN** ANSI hue slots 1–6 and 9–14 clear 4.5:1 and stay at or below 12:1
  against the background, stay saturated and differ from Faithful

#### Scenario: Vivid on a light picture

- **WHEN** the user applies a light picture with Vivid
- **THEN** ANSI hue slots 1–6 and 9–14 darken, stay saturated and clear the
  same contrast band against the light background

#### Scenario: Monochrome picture

- **WHEN** the user applies a greyscale or near-monochrome picture with Vivid
- **THEN** the ANSI slots gain saturation over Faithful while staying inside
  the contrast band, never washing out to near-white

#### Scenario: Vivid slot separation

- **WHEN** two Vivid ANSI slots collide or a bright slot matches its base
- **THEN** the collision pass separates them while keeping the contrast band,
  and bright slots 9–14 stay visibly distinct from base slots 1–6

### Requirement: Vivid readability roles

Vivid SHALL leave foreground, accent, selection, muted and border derivation to
the existing readability rules: selection background SHALL clear 2.0:1 against
the background, and foreground, selection text and accent text SHALL clear
4.5:1 on their backdrops.

#### Scenario: Vivid selection and text floors

- **WHEN** a dark, light or monochrome picture is extracted with Vivid
- **THEN** `selection_bg` clears 2.0:1 against `bg`, `selection_fg` clears
  4.5:1 against `selection_bg`, and `fg` clears 4.5:1 against `bg`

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
