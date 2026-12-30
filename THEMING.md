# Theming

Themes are data, not code. A theme supplies semantic tokens and layout metrics;
the app decides how to render them. That constraint is deliberate: every theme
is guaranteed to produce a usable launcher, extensions cannot inject views or
CSS, and light/dark/accessibility behavior stays coherent.

This file explains how theming works. The behaviour contract — including error
paths, refusals and migration — lives in
[`openspec/specs/theming/`](openspec/specs/theming/spec.md) and
[`openspec/specs/theme-catalogue/`](openspec/specs/theme-catalogue/spec.md);
the deck is in
[`openspec/specs/theme-deck/`](openspec/specs/theme-deck/spec.md).

## 1. Location and selection

```
~/.config/palette/themes/<name>.toml
```

`config.toml` picks the active theme:

```toml
[theme]
mode = "auto"                      # dark | light | auto
dark = "catppuccin-mocha"
light = "catppuccin-latte"
```

`auto` follows `NSApp.effectiveAppearance`. `mode = "dark"` or `"light"` pins a
theme regardless of system appearance. A theme whose `appearance` does not match
the resolved mode is still usable; Palette just picks the configured slot.

Themes reload on `⌘R` and when the theme directory changes. A parse failure
keeps the last good theme and records a diagnostic instead of breaking the UI.

## 2. File format

```toml
name = "Catppuccin Mocha"
appearance = "dark"
extends = "default-dark"           # optional

[palette]
bg = "#1e1e2e"
surface = "#181825"
elevated = "#313244"
fg = "#cdd6f4"
fg_muted = "#a6adc8"
accent = "#cba6f7"
accent_fg = "#1e1e2e"
selection_bg = "#4b4e61"
selection_fg = "#cdd6f4"
match_fg = "#f5c2e7"
border = "#45475a"
separator = "#31324480"
danger = "#f38ba8"
warning = "#f9e2af"
success = "#a6e3a1"
info = "#89b4fa"
badge_bg = "#45475a"
badge_fg = "#cdd6f4"

# Panel position lives here; geometry is one fixed frame per screen, and
# preview direction / provider bar placement live in config.toml under [window].
[window]
anchor = "top"                     # top | center
offset_y = 120                     # points, or "18%" of screen height
corner_radius = 14
material = "hudWindow"             # hudWindow | popover | menu | sidebar | none
glass = true                       # theme-tinted liquid-glass surfaces
glass_opacity = 0.7                # 0 = clear, 1 = opaque theme surface
opacity = 0.98
border_width = 1
shadow = true

[search]
height = 56
placeholder = "Search apps, files, commands…"
show_icon = true

[list]
row_height = 44
spacing = 2
density = "comfortable"            # comfortable | compact
show_icons = true
icon_size = 20
icon_style = "original"            # original | monochrome
show_subtitles = true
selection = "fill"                 # fill | bar | outline | none
columns = 1                        # reserved for future grid layouts
show_scrollbar = true

[typography]
family = "SF Pro Text"
size = 14
subtitle_size = 12
mono = "JetBrains Mono"            # reserved for provider-supplied metadata
match_weight = "semibold"          # regular | medium | semibold | bold

[states.selected]
bg = "#45475a"
fg = "#cdd6f4"

[states.hover]
bg = "#313244"

[states.disabled]
fg = "#6c7086"

[motion]
duration_ms = 120
style = "fade"                     # fade | instant

[footer]
show = true
hint_color = "#a6adc8"
```

Colors accept `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, and `transparent`.
Numbers are points unless stated otherwise.

## 3. Token reference

### Palette

| Token | Used for |
|---|---|
| `bg` | window background, when material is `none` or transparency is reduced |
| `surface` | search bar and footer background |
| `elevated` | action sheet, prompt sheet |
| `fg` | primary text |
| `fg_muted` | subtitles, hints, placeholders |
| `accent` | selection bar, active prefix, focus ring |
| `accent_fg` | text on accent |
| `selection_bg` / `selection_fg` | selected row |
| `match_fg` | matched characters |
| `border` | window border |
| `separator` | dividers |
| `danger` / `warning` / `success` / `info` | status badges, errors |
| `badge_bg` / `badge_fg` | accessory badges |

Derived values: if `selection_fg` is omitted it falls back to `fg`; if
`accent_fg` is omitted it is computed from accent contrast. Every resolved theme
is then measured and repaired where needed (see Contrast, below).

### Contrast

Pairs are checked after `extends` resolution and derived values:

| Pair | Minimum |
|---|---|
| `fg` on `bg` (body text) | 7.0:1 |
| `fg_muted` on `bg` | 4.5:1 |
| `accent` on `bg`, `surface` and `elevated` | 4.5:1 |
| `accent` / `accent_fg` | 4.5:1 |
| `selection_bg` on `bg` (selection band) | 2.0:1 |
| `selection_bg` / `selection_fg` | 4.5:1 |
| `badge_bg` / `badge_fg` | 4.5:1 |
| `states.selected.bg` / `states.selected.fg` | 4.5:1 |
| `danger` / `warning` / `success` / `info` on `bg` | 3.0:1 |

A failing foreground is repaired rather than shipped, in OKLab: only lightness
moves, hue stays fixed, and chroma is reduced only when sRGB requires it. The
search takes the smallest lightness change that clears the bar. `bg` is never
changed, so a mid-tone background is capped at the best ratio it can physically
reach. A warning diagnostic records every adjustment for user themes; bundled
files are rewritten ahead of time with the same repair:

```sh
swift run ThemeRepair Resources/Themes
```

`states.selected` takes part in both the check and the repair.

### Metrics

`window.offset_y`, `window.corner_radius`, `search.height`, `list.row_height`,
`list.spacing`, `list.icon_size`, `motion.duration_ms`.

Panel width and height are not theme keys. The launcher uses one fixed frame per
screen (60% of each screen axis, with absolute caps when smaller), so
a theme stays portable across screen sizes. `config.toml` under `[window]` only
picks the preview direction, provider bar placement and favicons.

`anchor = "top"` centers horizontally and places the panel `offset_y` from the
top of the active screen. `center` ignores `offset_y`.

`density = "compact"` scales row height and icons to about 82% without changing
the configured values, so the launcher shows more results. `columns` is parsed
and reserved for a future grid layout; v1 always renders a single column.

## 4. Composition

`extends` loads a parent theme first, then deep-merges the child:

- tables merge key by key;
- scalars and arrays replace;
- `states.*` merge per state;
- cycles are rejected with a diagnostic;
- `extends = "default-dark"` and `"default-light"` always exist.

This is the rofi `@theme` idea without arbitrary widget trees: a theme can be a
20-line overlay on a maintained base.

## 5. What themes control, and what they do not

Controlled: colors, material, opacity, border, shadow, corner radius, offset,
anchor, row height, spacing, density, icons, subtitles, selection style,
typography, match emphasis, motion, footer hints. Grid `columns` is reserved for
a later release.

Not controlled by themes: panel width and height. The launcher uses one fixed
frame per screen; the preview shares that frame instead of resizing it. Preview
direction, provider bar placement and favicons live in `config.toml` under
`[window]`.

Not controlled: the order of results, provider behavior, arbitrary views, custom
CSS, per-item layout. Extensions can attach an icon, subtitle, badge, group, and
accent hint; the theme decides how those are drawn.

This boundary is what keeps a launcher coherent. rofi and wofi allow arbitrary
widget trees and GTK CSS respectively, which is powerful but means every theme
is a small program. Palette trades that for a smaller surface that always works.

## 6. Cross-app theming

Palette can carry its palette into the terminal, editor and shell. It is off by
default and lives in its own Settings section (**Theming**) and in
`[theming]` in `config.toml`:

```toml
[theming]
enabled = true
source = "theme"                     # theme | wallpaper
theme = "catppuccin-mocha"           # catalogue id; empty = the theme Palette shows
follow_wallpaper = false             # source = "wallpaper" only
dark_mode = "auto"                   # auto | dark | light — palette variant and macOS appearance
wallpaper_directory = "~/wallpapers"
auto_wallpaper = false               # rotate the wallpaper folder; forces source = "wallpaper"
auto_wallpaper_interval = 60         # minutes, 10...1440
auto_wallpaper_order = "sequential"  # sequential | shuffled | shuffle_each_cycle
extraction = "pywal"                 # wallpaper palettes use pywal's pipeline
saturation = 0.0                     # pywal --saturate: -1.0...1.0
contrast = 0.0                       # pywal --contrast: 0 off, 1.5...4.5 useful
targets = ["kitty", "ghostty", "zellij", "nvim", "fish", "zsh", "starship"]
```

`dark_mode` is Palette's one Appearance setting: `auto` uses the wallpaper's
own brightness for wallpaper palettes (or the theme's appearance for theme
palettes), while `dark` and `light` force both the derived palette and the
macOS appearance. When a palette is applied successfully, Palette switches
macOS to match; if Automation permission for System Events is refused the
Apply result says so visibly. Older configs may still contain
`system_appearance`; it is ignored and dropped on the next save.

`auto_wallpaper` rotates the images in `wallpaper_directory` on
`auto_wallpaper_interval` minutes (clamped to 10–1440) in `sequential`,
`shuffled` (one seeded order until reshuffled) or `shuffle_each_cycle` (a new
seeded shuffle after wrapping) order. Each rotation sets the picture on every
display and Space and applies its palette to all configured targets. The order,
seed, current position and next-due time are stored in Palette's SQLite
database (`wallpaper_rotation`, keyed by folder), so restarts resume the
interval instead of reshuffling or rotating early. Picking a wallpaper manually
reseeds and restarts the rotation from that picture. Enabling auto wallpaper
forces `source = "wallpaper"`; choosing Theme turns auto wallpaper off. The
same folder feeds the theme gallery's Wallpapers group, and each rotation uses
the shared all-Spaces desktop setter.

Wallpaper palettes are extracted with pywal's pipeline: the image is quantized
to sixteen colours, ordered dark to light, poured into pywal's
`color0`…`color15` slots and adjusted for the chosen `dark_mode`. `color0` is
the background, `color15` the foreground, and slots 1–14 are the image's own
colours rather than Palette's fixed semantic hues. `saturation` and `contrast`
mirror pywal's `--saturate` and `--contrast` flags and are applied on top.

`theme` is a catalogue id (`catppuccin-mocha`, `ghostty-alxpro-dark`), not the
display name. Older builds saved the display name; the value is migrated on
launch, and a theme that no longer exists falls back to Default Dark with a
visible notice.

Generated files go under `~/.config/palette/theme/`: `kitty.conf`,
`ghostty.conf`, `zellij.kdl`, `nvim.lua`, `fish.fish`, `zsh.zsh`, `bat.tmTheme`,
`gitconfig-delta`, `btop.theme`, `yazi.toml`, the integration files
`vscode.json`, `zed.json`, `intellij.json` and `intellij.icls`, `librewolf.json`,
plus `palette.json` (the machine-readable palette: source, theme id, appearance,
background, foreground, accent, ANSI 0–15) for your own scripts. Starship adds
`starship-theme.toml` and `starship-palette.fish`. Comment-capable generated
configs open with a header naming the source, theme, appearance and timestamp,
written with that format's real comment syntax (`#`, `//` for KDL, `--` for Lua,
`"` for Vim; bat's follows its XML declaration; `intellij.icls` uses an XML
comment). The integration JSON files are strict JSON with no comment header;
`palette.json` carries the same fields as JSON.

### Targets

| Target | What Palette writes | When it takes effect |
|---|---|---|
| kitty | `include` of the generated file plus `allow_remote_control socket-only` in `~/.config/kitty/kitty.conf` | Palette recolours every running kitty over its unix socket; the first apply that adds the block needs one restart |
| Ghostty | `config-file = <absolute path>` in `~/.config/ghostty/config` | restart Ghostty |
| zellij | the palette block and `theme "palette"` in `~/.config/zellij/config.kdl` | new zellij session |
| Neovim | `dofile(...)` in `init.lua` (or `source` in `init.vim`) | `:source` that file, or restart Neovide/Neovim (Neovide keeps the old colours until its nvim restarts) |
| fish | `source` of the palette snippet in `~/.config/fish/config.fish` | new shell, or `source` the file |
| zsh | one `source <absolute path>` line in `~/.zshrc` (created if missing); `zsh.zsh` sets only `CLICOLOR`, `LSCOLORS` and `LS_COLORS` | new shell, or `source` the file |
| Starship | never edits `starship.toml`: writes a remapped copy plus a fish snippet that exports `STARSHIP_CONFIG` | new shell |
| bat | `--theme=palette` in `~/.config/bat/config` and a symlink at `~/.config/bat/themes/palette.tmTheme` | next `bat` run |
| delta | `[include] path` in `~/.gitconfig` (or `~/.config/git/config`) | next git/delta command |
| btop | a symlink at `~/.config/btop/themes/palette.theme`; `color_theme = "palette"` must be set in `~/.config/btop/btop.conf` once (Palette never edits `btop.conf`) | after setting it once, restart btop |
| yazi | nothing automatic; `yazi.toml` is generated for a manual merge | after you merge it into `~/.config/yazi/theme.toml` and restart yazi |
| VS Code | theme extension at `~/.vscode/extensions/palette.palette-theme-1.0.0/` with `Palette Dark`/`Palette Light`, both theme files rewritten in place, and `workbench.colorTheme` set in `~/Library/Application Support/Code/User/settings.json` | reload or restart an already-open window once after first install; afterwards live while `_watch` reloads the active theme file |
| Zed | `~/.config/zed/themes/palette.json` (family `Palette`) and top-level `theme = "Palette"` in `~/.config/zed/settings.json` | live — Zed's native themes-dir watcher reloads palette changes |
| IntelliJ | Palette Theme Sync plugin JAR in each supported JetBrains config dir plus watched `~/.config/palette/theme/intellij/palette.theme.json`, `palette.icls` and `refresh.token` | restart each IDE once after first plugin install; afterwards the plugin applies updates live |
| LibreWolf | extension copy at `~/.config/palette/palette-theme@palette.dev.xpi` (install it manually via `about:addons` → gear → Install Add-on From File…), executable launcher `~/.config/palette/librewolf-native-host.sh`, native messaging manifest at `~/Library/Application Support/librewolf/NativeMessagingHosts/dev.palette.theme.json` pointing at that launcher, and a marked prefs block in each profile's `user.js` | restart LibreWolf once after installing the extension; afterwards the extension repaints browser chrome live |

yazi is manual on purpose: its `theme.toml` is a table-per-section file, so
appending a second `[mgr]` block would be invalid TOML. Copy the generated file
over your theme, or merge the values you want, then restart yazi. btop is also
manual: it deletes marker blocks when it saves its config, so Palette only links
the theme file and you set `color_theme = "palette"` in `btop.conf` once.
Neovide is covered by the Neovim palette.

### App integrations

VS Code, Zed, IntelliJ and LibreWolf install through app-owned integration
points rather than marker blocks. Unchecking one removes what Palette installed
and leaves the app's own settings file alone. Their rows report **Live** because
the app picks up later palette changes itself once the one-time first-install
step is done; Palette rewrites enabled targets on every palette change, so there
is no manual reload button for them (only kitty exposes a socket Palette can
call).

- **Zed.** Palette writes `~/.config/zed/themes/palette.json` as a theme family
  whose theme is `Palette` (name `Palette`, appearance follows the palette) and
  sets top-level `"theme": "Palette"` in `~/.config/zed/settings.json`. The
  settings edit is surgical JSONC: comments and other keys stay intact, and a
  missing settings file is created. Invalid JSON or a settings symlink pointing
  at a missing file fails Apply with an error and leaves `palette.json`
  unwritten. Zed's native themes-dir watcher live-reloads later palette changes.
  Removing the target deletes `~/.config/zed/themes/palette.json` and leaves
  `settings.json` alone.
- **VS Code.** Palette installs a theme-only extension it owns at
  `~/.vscode/extensions/palette.palette-theme-1.0.0/`. Its `package.json`
  contributes `Palette Dark` (`vs-dark`) and `Palette Light` (`vs`), both marked
  with the undocumented `"_watch": true`. Apply rewrites both theme JSONs in
  place (same inode, which VS Code's file watcher requires) and sets
  `workbench.colorTheme` to `Palette Dark` or `Palette Light` in
  `~/Library/Application Support/Code/User/settings.json` with a surgical JSONC
  edit. Reload or restart an already-open window once after first install so VS
  Code registers the extension; afterwards changes to the active theme file
  live-reload. `_watch` is undocumented and can change across VS Code releases:
  if live updates stop, reload the window or reselect the theme. Invalid
  settings fail Apply before any extension file is written. Removing deletes the
  extension directory and leaves `settings.json` alone.
- **IntelliJ.** Palette ships
  `Resources/Integrations/intellij/palette-theme-sync.jar` (plugin id
  `dev.palette.theme-sync`, built from `integrations/intellij/`, supporting
  2024.3+). Apply scans `~/Library/Application Support/JetBrains` for supported
  product directories matching a known JetBrains product name and version
  2024.3 or newer that contain `options/` or `plugins/` (IntelliJ IDEA, WebStorm,
  PyCharm, PhpStorm, GoLand, CLion, RubyMine, Rider, DataGrip, RustRover and
  Aqua; `Toolbox` is skipped),
  copies the JAR to
  `<config>/plugins/dev.palette.theme-sync/lib/palette-theme-sync.jar`, and
  writes `~/.config/palette/theme/intellij/palette.theme.json` and
  `palette.icls`, then a deterministic `refresh.token` last. Restart each IDE
  once after the first plugin install; afterwards the plugin polls the token
  every 100 ms, debounces a change for 350 ms, and applies on the EDT — updating
  the UI theme and editor color scheme without a restart. Balloon notifications
  show success, failure and missing files. The plugin uses
  internal/experimental IntelliJ APIs, so re-run `./gradlew verifyPlugin` on IDE
  upgrades. Removing deletes the watched directory and the installed plugin
  directory.
- **LibreWolf.** Palette ships
  `Resources/Integrations/librewolf/palette-theme@palette.dev.xpi` (MV2
  WebExtension id `palette-theme@palette.dev`, permissions `theme` and
  `nativeMessaging`) and copies it to `~/.config/palette/palette-theme@palette.dev.xpi`
  for manual installation: the Settings row prompts you to open `about:addons` →
  gear icon → Install Add-on From File…, pick that XPI, then restart LibreWolf.
  Palette never sideloads the extension into profiles; the extension lives in
  the profile only after LibreWolf installs it. It writes an
  executable launcher at `~/.config/palette/librewolf-native-host.sh` that execs
  Palette's binary with `--librewolf-native-host "$@"` (LibreWolf launches the
  manifest path with no arguments), and the native messaging manifest
  `~/Library/Application Support/librewolf/NativeMessagingHosts/dev.palette.theme.json`
  whose `path` is that launcher, with allowed extension
  `palette-theme@palette.dev`. The native host mode is implemented in
  `Sources/PalettePlatform/LibreWolfNativeHost.swift`. Each profile's `user.js`
  gets a marked block setting `xpinstall.signatures.required=false` and
  `extensions.autoDisableScopes=0` (needed for the unsigned XPI); removal strips
  only Palette's block and deletes `user.js` if that leaves it empty. Palette
  writes `~/.config/palette/theme/librewolf.json`; the extension connects over
  native messaging and calls `browser.theme.update()` so existing windows
  repaint live when the palette changes (the native host polls the file about
  every 300 ms and responds to `getTheme`). Restart LibreWolf once after
  installing the extension; profile prefs are only applied to profiles that
  existed when Apply ran. Caveats: browser chrome is styled, not page content;
  RFP and the content colour-scheme preference can override content colours;
  supported theme keys depend on the Firefox/LibreWolf version. The generated
  `librewolf.json` also remains as a standard export. Removing deletes the
  launcher script, manifest, XPI copy and Palette's `user.js` block; uninstall
  the extension itself from `about:addons`.

zsh gets colours only: the marked block in `~/.zshrc` is a single `source` line,
and `zsh.zsh` sets `CLICOLOR`, `LSCOLORS` (BSD `ls`) and `LS_COLORS` (GNU
`ls`). It never sets a prompt, aliases, options, bindings or `PATH`.

### Marker blocks, backup and Revert

Palette only ever touches an app's config inside a marked block:

```
# >>> palette theme >>>
include ~/.config/palette/theme/kitty.conf
# <<< palette theme <<<
```

The comment token follows the file (`//` for zellij's KDL, `--` for Lua, `"` for
Vim). Unchecking one target removes only that block; turning theming off removes
every block. If Palette had to create a config that did not exist, removing the
block deletes the file instead of leaving an empty one. Nothing outside the
block is rewritten.

For marker-block targets, before the first change Palette copies the app's config
to `~/.config/palette/theme/previous/<target>-<file>.orig` (or drops a
`.created` marker when it made the file). **Revert to previous** restores those
configs and swaps the generated palette set back one step, so Revert is one
click and cannot stack. The next Apply snapshots the current set again. App
integrations are not copied into `previous/`: Revert pushes the restored
generated files back into enabled integrations and removes an integration that
was not in the previous palette set (the Zed, VS Code and IntelliJ theme files
are rewritten; LibreWolf's native host reads `librewolf.json` directly);
integration settings files are not snapshotted or overwritten beyond the
managed key.

### Templates

The generated files are placeholder templates, so you can change their
structure without freezing the colours. Palette writes one template per
generated artifact to `~/.config/palette/templates/` on the first Apply (and
when Settings → Theming → Templates opens) and never overwrites an existing
copy. Deleting a template falls back to the built-in content.

| Template | Generated file |
|---|---|
| `kitty.conf` | `kitty.conf` |
| `ghostty.conf` | `ghostty.conf` |
| `zellij-theme.kdl` | `zellij.kdl` |
| `nvim.lua` | `nvim.lua` |
| `fish.fish` | `fish.fish` |
| `zsh.zsh` | `zsh.zsh` |
| `bat.tmTheme` | `bat.tmTheme` |
| `delta.gitconfig` | `gitconfig-delta` |
| `btop.theme` | `btop.theme` |
| `yazi.toml` | `yazi.toml` |

`palette.json`, `palette.yaml`, `palette.terminal-sexy.json` and the Starship
copy are not templated: the first three are data exports, and the Starship file
is derived from your own `starship.toml`.

A template contains literal `{{token}}` placeholders. Palette substitutes them
on every Apply, prepends its own metadata header, validates the result and
writes it atomically. A token it does not know is an error naming the token and
the template file.

| Placeholder | Value |
|---|---|
| `{{background}}` `{{foreground}}` | palette background and foreground |
| `{{cursor}}` `{{cursor_text}}` | cursor colour and the text drawn on it |
| `{{selection_background}}` `{{selection_foreground}}` | selection colours |
| `{{surface}}` `{{elevated}}` `{{border}}` | the palette's three surface roles |
| `{{muted}}` `{{accent}}` | muted text and the accent (`accent` is the cursor colour) |
| `{{ansi0}}` … `{{ansi15}}` | ANSI slots 0–15 |
| `{{appearance}}` `{{theme_name}}` `{{theme_id}}` `{{generated_at}}` | palette metadata |
| `{{chip_text_ansi0}}` … `{{chip_text_ansi15}}`, `{{chip_text_muted}}` | a readable text colour for that chip background |
| `{{nvim_groups}}` `{{nvim_links}}` | Neovim group tables/links (nvim template only); `nvim_groups` picks opaque vs transparent groups at runtime for Neovide vs terminals |
| `{{nvim_highlights}}` | legacy Neovim row token kept for custom templates; only strips when terminal and Neovide both strip |
| `{{zellij_roles}}` | zellij's contrast-corrected UI role block (zellij template only) |

Hex values keep the target's real format: `#rrggbb` in kitty, Ghostty, the XML
and TOML files; without the `#` in fish; quoted by the template in KDL, Lua,
TOML and git config. A template may use any subset of the placeholders.

**Reset all templates** in Settings → Theming restores every file to the
built-in content and re-renders immediately when theming is enabled. Colours
stay live either way: edit a font line or add a comment, and the next Apply
keeps the edit while inserting the current palette. An edit that produces an
invalid file (for example a deleted closing brace in `zellij-theme.kdl`) is
rejected: the previous generated file stays, the template is not overwritten,
and the status names the template and the error.

### Wallpapers

Wallpaper cards come from `wallpaper_directory` (default
`~/wallpapers`). It is scanned without recursion: images become
picture cards, videos become browse-only cards (macOS cannot set a video as the
desktop picture; the apply path says so rather than pretending). Thumbnails load
only near the selection, the desktop picture currently in use is marked, and
each visible card's dots come from a small off-main sample of its own picture.
`⌘⌥W` opens the deck straight into Wallpapers mode; `⌘⌥G` opens Colors mode, and
filters/favourites stay inside the active mode.

Choosing a picture card sets it on every screen first, percent-encodes its
file URL and rewrites every Space/display Desktop entry (keeping each entry's
own per-display settings where it already has a file-backed choice). Switching
Spaces or connecting a display checks the store against the intended picture
and re-spreads only when an entry no longer matches. Then, only when
cross-app theming is enabled **and** `source = "wallpaper"`, the new picture is
sampled and the resulting palette applied, so the "colors from wallpaper" flow
is one keystroke; with theming off or `source = "theme"`, only the desktop
picture changes and the status line says the palette was left alone. `source =
"wallpaper"` on its own samples the current desktop picture; `dark_mode` decides
whether the derived palette is the dark or light variant and matches macOS to
it. `dark_mode = "auto"` uses the picture's own brightness (or the theme's
appearance); `dark` and `light` force both. `follow_wallpaper =
true` checks the desktop picture's URL every five seconds and re-applies when it
changes. With `auto_wallpaper = true` the folder rotates on
`auto_wallpaper_interval`, applying the same shared all-Spaces wallpaper path
and the same palette apply path. The launcher follows the same palette: a wallpaper-derived palette
becomes Palette's own theme while it is applied (there is no theme file to name,
so it is sampled again at launch), and the embedded terminal recolours in place
so no shell is restarted. An Apply that uses a Palette theme also records that
id in `[theme]`, so the launcher, the embedded terminal and the other apps all
show one palette. A deliberate "Theme override" for other apps is the one place
they differ.

Each wallpaper can be applied in two variants. **Faithful** is pywal-accurate:
the same extraction with the configured `saturation` and `contrast` (`--saturate`
and `--contrast`). **Vivid** keeps the pywal extraction and its saturation floor
(`max(saturation, 0.4)`), but replaces pywal's `--contrast` with a lightness-only
transform: each ANSI hue slot 1–6 and 9–14 keeps its hue and saturation and
moves HSL lightness only as far as needed to land between 4.5:1 and 12:1 against
the actual extracted background (lighter on dark backgrounds, darker on light
ones). Bright slots 9–14 step a further lightness margin away from their base
slot so slots never collapse into near-duplicates; the collision pass then
repairs any remaining collision inside the same band, and no slot is pushed
toward near-white. Foreground, accent, selection, muted and border roles keep
their existing readability floors, and an explicit `saturation` above the Vivid
floor still wins; an explicit `contrast` affects Faithful only. On a truly
greyscale picture Vivid no longer lets HLS hue 0 invent a red wash: neutral
slots use the picture's dominant chromatic hue when it has one, otherwise a
cool ~210° accent hue with varied hue/saturation/lightness so the twelve slots
stay saturated, distinct and inside the contrast band. The variant is picked
per apply and is never stored; `palette.json` records it for diagnostics only.

### Transparency and backdrop contrast

`transparent = "auto"` reads each host separately instead of one global bool:

- kitty (`background_opacity`) and Ghostty (`background-opacity`) below 1 make
  the terminal see-through: terminal Neovim drops panel backgrounds.
- Neovide `neovide_normal_opacity < 1` with `neovide_opacity = 1` keeps
  `Normal`/panel backgrounds, so Neovide blends the palette's background colour
  over the wallpaper itself; it does not strip.
- Neovide `neovide_opacity < 1` makes the whole editor see-through: Neovide
  strips panel backgrounds.
- `transparent = "on"` forces stripping in both hosts; `"off"` disables
  detection. Forced transparency with no detected host opacity assumes a 0.6
  blend for the contrast calculation.

`nvim.lua` is shared between terminals and Neovide. When only one host strips,
the generated file carries both `opaque_groups` and `transparent_groups` and
selects at runtime on `vim.g.neovide`, so kitty's opacity never strips
Neovide's background. When both host modes agree, the output is the single
`groups` table as before. Custom nvim templates should use `{{nvim_groups}}`;
older templates that still use `{{nvim_highlights}}` remain valid and only strip
when both hosts strip.

Wallpaper palettes are also checked against the **effective backdrop** the
window actually shows: the average colour of the downsampled wallpaper
composited under the palette background at the lowest active host opacity,
`mix(paletteBg, wallpaperAverage, 1 - opacity)`. While transparency is active,
body/foreground, muted, accent/cursor and ANSI 1–14 must clear 4.5:1 against
both the opaque palette background and the blended backdrop (Vivid also stays
at or below 12:1 against the opaque background); the selection band clears
2:1 against both and selection text/cursor text clear 4.5:1 on their bands.
Then the polarity of every failing colour moves only as far as needed.
Opaque Faithful stays byte-identical to pywal's pipeline; transparent Faithful
runs the same lightness-only adjustment only on slots that fail the new floor,
leaving passing slots untouched. Theme-sourced palettes keep their curated
colours.

When `dark_mode = "auto"` and transparency is active, Palette extracts both the
dark and light candidates against the blended backdrop and picks the one with
the better worst-case contrast across foreground, muted, cursor and ANSI 1–14
(mean contrast breaks a tie, then the old average-luminance rule). Explicit
`dark`/`light` always wins. A mid-grey picture that the opaque luminance rule
called dark can therefore become light when the blended backdrop makes the
light palette more readable.

### Starship

Starship modules embed literal colour names, so selecting a palette is not
enough. Palette writes `starship-theme.toml`: your `starship.toml` is parsed,
every colour name in `style`/`format` values is replaced with the palette's hex,
values in your active `[palettes.<name>]` table are moved to the nearest Palette
colour in OKLab, and all keys, modules and the prompt format are kept. The TOML
round-trip drops comments; the header says so. Your `starship.toml` itself is
never edited, and a missing or invalid file gets a minimal default instead (with
a notice). `starship-palette.fish` exports `STARSHIP_CONFIG` to that copy and is
sourced from fish's marked block; other shells must export it themselves.

### Troubleshooting

- **A generated file has a stale header or old syntax.** Apply once. Builds
  before 2.20.0 wrote `#` comments into Lua and KDL and put bat's XML comment
  before the declaration, which made those files invalid; a fresh Apply rewrites
  them. Older files also miss the current theme's id in the header.
- **Apply says written but the app looks unchanged.** Check the app's reload
  row: only kitty can be reloaded by Palette, while VS Code, Zed, IntelliJ and
  LibreWolf report **Live** once their one-time step is done (reload an open VS
  Code window after first install; restart IntelliJ after first plugin install
  and LibreWolf after installing the extension; Zed watches its themes
  directory). The other targets need the
  restart or source step in the table above. If VS Code live updates stop after
  a release, `_watch` may have changed — reload the window.
- **A target stays "Not installed" though Apply succeeded.** Its config may be
  at a nonstandard path (Neovim `init.vim` vs `init.lua`, git's XDG file vs
  `~/.gitconfig`), or the app's config is unreadable. The row shows the path
  Palette uses. IntelliJ and LibreWolf report an Apply error instead of
  installing until a supported IDE config directory or LibreWolf profile exists
  (open the app once first).
- **bat/btop say the palette is missing.** Their theme files are symlinks into
  the Palette theme directory; removing or moving that directory breaks them.
  Apply again to recreate the links.
- **Revert restored an app config but not the palette.** Revert restores the
  previous generated set and the app configs, not the launcher's own theme.
- **The themed apps use the wrong theme.** A `theme` value that is a display
  name instead of an id is migrated on launch; re-pick the theme in Settings →
  Theming if a hand-edited value still looks wrong. An id pruned from the
  bundled catalogue is replaced by its kept variant, or by the built-in default
  when the family went away; the status line says which.

### Building the bundled integrations

The app integrations ship as bundled resources: `Makefile`'s `assemble_bundle`
target copies `Resources/Integrations/` into the app's
`Contents/Resources/Integrations` (used by `make`, `make install`, `make run` and
`make debug-app`). `IntegrationInstallTests`, `LibreWolfTests`,
`JSONCSettingTests` and `ThemingReloadTests` cover installation, removal,
surgical settings edits and reload status.

- **IntelliJ plugin.** Source lives in `integrations/intellij/` — see
  [`integrations/intellij/README.md`](integrations/intellij/README.md). Use the
  mise-managed JDK (the Gradle build needs a current JDK and emits Java 21
  bytecode targeting IntelliJ 2024.3+) and run:

  ```sh
  cd integrations/intellij
  ./gradlew clean test copyPluginJar verifyPlugin
  ```

  `copyPluginJar` writes `Resources/Integrations/intellij/palette-theme-sync.jar`.
  Re-run `verifyPlugin` on IDE upgrades because the plugin uses
  internal/experimental IntelliJ APIs.
- **LibreWolf extension.** Source is
  `Resources/Integrations/librewolf/extension/` (`manifest.json` and
  `background.js`); the packaged unsigned MV2 XPI is
  `Resources/Integrations/librewolf/palette-theme@palette.dev.xpi`. If you change
  the source, re-zip the two files at the archive root:

  ```sh
  cd Resources/Integrations/librewolf/extension
  zip -r ../palette-theme@palette.dev.xpi manifest.json background.js
  ```

## 7. Sources

Bundled themes ship inside the app as TOML resources; a user theme with the
same file name in `~/.config/palette/themes` wins. `[theme]` in `config.toml`
only names the dark and light theme and picks the mode — there is no `source`
key. The catalogue is the built-in defaults (Default Dark/Light, Catppuccin
Mocha/Latte, Gruvbox Dark/Light, Aetheria Pink, Siri Silver/Graphite), 69
bundled port families (138 files) and your own files.

### Catalogue

A 2.20.0 audit measured every shipped port with the contrast table above and
with an OKLab distance between its UI roles. The catalogue was cut from 933
files to 69 families, each shipping one dark and one light variant:

- both variants clear the whole contrast table, so a light counterpart is never
  a washed-out approximation of the dark one;
- text, muted text, accent, border, surface and selection stay visibly apart:
  `fg`/`fg_muted` ≥ 12 ΔE, `fg_muted`/`border` ≥ 8, `accent`/`fg` ≥ 15,
  `accent`/`selection_bg` ≥ 8, `surface`/`bg` 1.5–12, `elevated`/`surface`
  ≥ 1.5 and `selection_fg`/`selection_bg` ≥ 12 ΔE at 4.5:1;
- `danger` / `success` / `warning` / `info` stay four separate hues (no theme
  whose status colours are one decorative colour), so diffs, git status and
  errors remain readable;
- ANSI red and ANSI green are at least 5 ΔE apart, normal and bright, so the
  two hues a colour-blind user can confuse never collapse;
- every ANSI text slot clears 2.5:1 on the background.

Theme ANSI slots are still hand-authored through `PalettePalette.ansi`, so a
port whose accent is its ANSI blue can repeat that hue in slots 4/5. Wallpaper
palettes are machine-generated, so `PalettePalette.distinctANSI` repairs a
colliding wallpaper pair in OKLCH; a pywal scheme that already separates is
returned untouched.

Seoul Bones was dropped from the catalogue in 2.20.0: its dark variant could
not separate `accent` from `fg` without changing the accent's hue, and the
family lost both files rather than ship an unusable dark half. Families that
only ever shipped one appearance were dropped — Dracula, Sonokai,
Oxocarbon, Vesper and Zenburn have no light port, and the Nightfox set splits
its dark (`nightfox`, `duskfox`, `nordfox`, `terafox`, `carbonfox`) and light
(`dayfox`, `dawnfox`) variants across separate files. `ThemeCuration` maps every
pruned id to the kept variant that replaced it, or to the built-in default when
the family is gone, and rewrites `config.toml` and card favourites once at
launch.

Not implemented yet:

- `import` — base16/base24, pywal `colors.json`, iTerm2 `.itermcolors`, and
  Noctalia palette JSON, mapped onto the semantic tokens above.
- `community` — a local git checkout of shared themes; still no network calls
  from the app.

Wallpaper-derived palettes are implemented, but for the cross-app targets, not as
a launcher theme source: see section 6. Importers and community sharing remain
roadmap items; the resolver interface and token vocabulary are designed so they
land without changing themes.

## 8. Accessibility

- Reduce Transparency forces `material = none` and `opacity = 1`.
- Reduce Motion sets `style = "none"`.
- Increase Contrast strengthens borders and separators by one step.
- System text size is respected as a floor; a theme may increase but not shrink
  below the accessibility setting.
- Fonts fall back to the system font when the requested family is unavailable.
- Contrast failures are repaired or warned as described under Contrast, and the
  result is written to the diagnostic log.

These overrides always win over theme values.

## 9. Reference notes

**rofi** contributes the idea of a theme as a first-class, composable file with
global defaults, per-widget sections, and states (`selected`, `alternate`,
`urgent`). Palette keeps the state model and composition, and drops the widget
tree and CSS parser. rofi's `-dump-theme` equivalent here is a diagnostic dump of
the resolved theme in the log.

**wofi** contributes the minimal, learnable configuration surface and the
external indexed color file (`--wofi-color0…N`), which maps cleanly onto pywal
and base16 palettes. Palette uses named semantic tokens instead of indices, and
supports the same "swap the palette, keep the layout" workflow.

**Noctalia** contributes the palette source model (`builtin`, `wallpaper`,
`community`, `custom`), live palette application, light/dark separation, and
theme export templates with post-hooks. Palette implements the wallpaper source
for its cross-app targets (section 6); template export is still unimplemented.

## 10. Export templates (roadmap)

Nothing in this section is read by Palette today. The intended shape, borrowed
from Noctalia:

```toml
[theme.export.kitty]
input = "templates/kitty.conf"
output = "~/.config/kitty/theme.conf"
post_hook = "kitty @ set-colors --all --configured ~/.config/kitty/theme.conf"
```

Switching Palette's palette would then keep kitty, Neovide, zellij, and btop in
sync. Today the generated set under `~/.config/palette/theme/` covers those apps
without templating; per-template output and post-hooks are not implemented.

## Standard export

Every apply also writes the palette in two shapes other tools already read, next
to the generated per-app files in `~/.config/palette/theme/`:

- `palette.yaml` — a base16 scheme. `base00` is the background, `base05` the
  foreground, `base08`–`base0F` the ANSI hues in base16 order (red, orange,
  yellow, green, cyan, blue, magenta, brown), and `base01`–`base04` the
  elevated/surface/muted roles that express Palette's elevation order.
- `palette.terminal-sexy.json` — terminal.sexy's shape: `color_01`…`color_16`
  are ANSI 0…15, plus foreground, background, cursor and selection.

Both are written on every apply, included in the previous set, and restored by
Revert. They do not replace the per-app files: those remain because each app
needs its own live-reload mechanism (a socket, a file watcher or a shell
environment). The standard files are what make a new app
cost zero — point it at the file instead of adding an adapter.
