## ADDED Requirements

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
