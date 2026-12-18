# Fix transparency contrast, per-host stripping and monochrome Vivid

## Why

- Transparency detection collapsed kitty/Ghostty opacity, Neovide window
  opacity and Neovide normal-background opacity into one bool. Kitty's 0.6 made
  the shared `nvim.lua` strip `Normal`/panel backgrounds everywhere, so Neovide
  with `neovide_opacity = 1.0` and `neovide_normal_opacity = 0.6` had no
  palette background for Neovide to blend over the wallpaper. Raw bright
  wallpaper showed through and foreground/muted/ANSI colours fell to roughly
  1.4–2.2:1.
- Wallpaper palettes were checked only against the extracted opaque background,
  never against what is visible through a translucent window
  (`mix(paletteBg, wallpaperAverage, 1 - opacity)`). With `#03121e` over
  `#9aa8b0` at 0.6 opacity the effective background is `#3f4e58`, where ANSI
  slots 1–14 drop to ~2.1–5.4:1 even when `Normal`'s background is present.
- `dark_mode = auto` used only average wallpaper luminance, so mid-bright or
  starry pictures stayed dark even when a light palette was more readable
  through the blended backdrop.
- Vivid's saturation lift used HLS hue 0 on greyscale slots, inventing a red
  wash; the collision pass could then rotate slots outside the cool family.
- Generated `palette.json` and `nvim.lua` were observed with different
  backgrounds; investigation found the on-disk files come from one apply and
  agree, and the audit saw consecutive applies. A regression test now pins
  one-palette output across variant switches.

## What changes

- Detection returns a structured per-host profile: kitty opacity, Ghostty
  opacity, Neovide window opacity, Neovide normal-background opacity and the
  explicit `transparent = on` override. Kitty/Ghostty opacity strips panels
  only in the terminal; Neovide normal opacity keeps `Normal`/panel backgrounds
  so Neovide blends the palette colour; Neovide whole-window opacity or
  `transparent = on` strips panels under Neovide.
- The generated nvim file carries opaque and transparent group tables and picks
  between them at runtime on `vim.g.neovide` when the hosts differ, so
  terminal opacity never strips Neovide backgrounds. Custom templates gain a
  `{{nvim_groups}}` token; legacy `{{nvim_highlights}}` stays valid.
- Wallpaper extraction accepts a transparency backdrop: the wallpaper average
  and lowest active host opacity give the effective background. With
  transparency active, fg/body, muted, accent/cursor and ANSI 1–14 must clear
  both the opaque and blended backgrounds (Vivid 4.5:1 minimum and 12:1
  ceiling; selection band 2:1 and its text/cursor text 4.5:1). Opaque Faithful
  remains byte-identical to pywal; transparent Faithful moves only slots that
  fail the floors, and passing slots stay untouched.
- `dark_mode = auto` with transparency compares the dark and light palettes'
  worst-case contrast against the blended backdrop (mean breaks a tie, then
  average luminance); explicit dark/light always wins.
- Vivid derives neutral-slot hue from the image's dominant chromatic pixels
  when present and otherwise uses a cool ~210° hue with varied hue, saturation
  and lightness so monochrome slots stay distinct inside the contrast band.
  Faithful is unchanged.
- Theming docs, Settings help and a regression test for one-palette applies.

## Out of scope

- Release version/changelog changes, PR/merge/tag steps.
- Changing the pywal pipeline or opaque Faithful golden output.
- Applying backdrop contrast repair to curated theme-sourced palettes (their
  colours stay as authored; transparency still controls nvim stripping).
- Live e2e sandbox config (`transparent = "off"` stays; existing live checks
  remain valid).

## Capabilities

- theming
