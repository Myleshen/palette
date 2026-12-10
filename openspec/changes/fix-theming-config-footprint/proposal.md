# Theming writes only presentation directives

## Why

- Zellij's managed block also wrote `default_shell "fish"`, so applying a
  palette changed which shell zellij runs — a non-theme behaviour.
- zsh users have no palette target, so their `ls` colours stay unrelated to the
  selected theme.

## What changes

- The zellij block keeps the palette table and theme names but no longer sets a
  shell. Launch repair rewrites an old block that still has `default_shell`.
- A new zsh target writes `zsh.zsh` with `CLICOLOR`, `LSCOLORS` and `LS_COLORS`
  only, and installs one `source` line in a marked `~/.zshrc` block. The file is
  created when absent and removed on Revert when Palette created it.
- zsh joins the default target set beside fish and appears in Settings →
  Theming → Targets through the target enum.

## Out of scope

- kitty remote control and live reload, Starship behaviour, prompt frameworks
  and the wallpaper UI.
- Any prompt, alias, option, binding or `PATH` setting in `zsh.zsh`.
