# Testing

## Automated

```sh
make test          # swift test
make specs         # openspec validate --all --strict
```

The suite is pure Swift and does not require a running app. Path tests use the
native walker and need no external tools; external provider tests skip
themselves when their own helper (for example `python3`) is missing.

Behaviour lives in `openspec/specs/`; `make specs` fails on a requirement
without a WHEN/THEN scenario or an over-long description, and CI runs the same
command.

| File | What is covered |
|---|---|
| `CoreTests` | query parsing and completion, ranking, frecency math, calculator, scope globs, config defaults, theme composition, app lookup |
| `UpdateTests`, `UpdateChannelTests` | semantic version ordering and build metadata, release parsing, stable/beta channel selection, offer and command rules, cache restore, channel switching, notifications, the 12-hour check window and per-version update-notice dismissal |
| `SettingsLogicTests`, `SettingsSearchCoverageTests` | plugin status and permission presentation, contextual Allow/Reset rules, Settings search coverage and reset behaviour |
| `StorageTests` | SQLite migrations, frecency round-trip, metadata, clipboard dedupe/cap |
| `ClipboardCaptureTests` | capture policy (concealed wins, ignored apps, default password-manager exclusions), `ignored_apps` config round-trip and invalid-type diagnostics, copy-only paste targets |
| `ClipboardSearchIndexTests` | the clipboard search snapshot: rebuild on history change, pinned ranking, folded scoring |
| `PathsEngineTests`, `PathRankingTests` | native enumeration, hidden/exclude/gitignore rules, depth/cap/cancel/partial walks, symlinks, SQLite cache, FSEvents debounce, in-process path ranking, depth/frecency/usage persistence |
| `ManifestTests` | legacy command provider manifest parsing and validation diagnostics |
| `PluginManifestTests` | `plugin.toml` manifest parsing and validation diagnostics: id/directory, protocol, capabilities, triggers, permissions, env, requires, settings |
| `JSONRPCTests` | JSON-RPC 2.0 NDJSON codec: framing, ids, notifications, error codes, 1 MiB frame cap and split reads |
| `PluginHostTests` | plugin discovery, lifecycle, permissions/consent, encrypted `plugins.db` secrets and key migration, host services, streaming, capability ops, the legacy `provider.toml` shim, handshake timeout, duplicate/out-of-order/stale search responses, malformed plugin output and crash-once recovery |
| `PermissionPromptTests` | TCC window-level guard: pure restore policy, floating windows lowered while a prompt is expected, original levels restored on timer and after reactivation |
| `PluginSDKTests`, `PluginSDKRowExtrasTests` | plugin SDK framing, handshake, correlated host requests, capability handlers, row/action extras |
| `BitwardenPluginIntegrationTests`, `GitHubPluginIntegrationTests`, `GitHubBranchesTests` | bundled `bitwarden` and `github` plugins through the host: triggers, rows, setup/error rows, actions, capability ops and `/ghb` branches |
| `FilesPluginIntegrationTests` | bundled `neo`/`neof` files plugin: manifest, triggers/generic selection, rows/actions, browse/freeform, works with an empty PATH (no fd/fzf), consent, cache, settings reload, `files.*` ops, file operations (rename/duplicate/move/copy/trash confirmation) and multi-select batch actions |
| `FileOperationsTests` | safe file operations validation, collision naming, rename/duplicate/move/copy/trash, plugin action rows, selection batch rows and drag-out payload resolution |
| `SnippetsPluginTests`, `ThemePluginTests`, `CapturePluginTests` | bundled `snip`, `theme`, `shot` and `rec` plugins, capability ops (`snippets.*`, `theme.*`, `capture.*`), permissions and capture host boundary |
| `OnePasswordExamplePluginTests` | `Resources/Examples/plugins/sh.1password` copied to a clean plugins directory: manifest validation, `/pw` rows, copy actions, consent denial, missing secret/`op`, `passwords.*` ops with fake `op` |
| `FileToolsCoreTests` | shared file-tool helpers: collision-safe `name 2` naming, atomic temp+rename writes and cleanup, natural filename ordering, trigger/row filtering, ImageIO decode/encode/orientation/quality, SHA-256 helper, picker/prompt helper cancellation and validation |
| `PDFPluginTests` | bundled `pdf` plugin: manifest/rows, split all/ranges and bad ranges, extract pages order, merge natural order + errors, add/remove password round trip (wrong/mismatch/empty, rotation preserved, secrets never in messages), images→PDF page sizes, rotate, delete pages, extract text, page count, annotation-preserving Remove Password, structure-safe compress validation, compress fallback/no-bigger-file invariant, locked/corrupt inputs |
| `ImagePluginTests` | bundled `image` plugin: manifest/rows, convert PNG/JPEG/HEIC/TIFF with defaults and collision safety, quality/format validation, resize aspect/downscale limits, compress quality + honest no-shrink fallback, EXIF orientation |
| `ArchivePluginTests` | bundled `archive` plugin: manifest/rows, zip file/folder + unzip round trips, collision-safe names, invalid/empty archives, traversal entry validation, escaping-symlink rejection with temp cleanup, picker cancellation |
| `ChecksumPluginTests` | bundled `checksum` plugin: manifest/rows, SHA-256/SHA-1/MD5 known vectors, 3 MiB streaming match against one-shot CryptoKit, clipboard copy + all-hash notification, missing-file/cancel errors |
| `DedupePluginTests` | bundled `dedupe` plugin: manifest/rows, size+SHA-256 grouping, hidden/symlink skipping, top-level vs recursive scope, state-dir report contents and collision-safe naming, empty result, empty-file duplicates, validation errors |
| `BatchRenamePluginTests` | bundled `batch-rename` plugin: manifest/rows, prefix/suffix/replace/number modes, natural-order numbering and padding, preview confirm/decline, collision-safe names against dirs and sibling files, hidden/folder/symlink skipping, case-only rename and validation errors |
| `CapabilityRegistryTests` | generic triggers, `[capabilities]` selection, fallback reasons, precedence, placeholder rows and Settings picker state |
| `PaletteSocketTests`, `PaletteSocketBackendJSONTests` | Unix socket protocol/server/client/backend: handshake, search/watch/cancel/action/plugins/clipboard/theme, 0600 socket/0700 dir and JSON row codec |
| `PaletteCLITests`, `PaletteMCPTests` | headless `PaletteCLI` parsing/dispatch, exit codes, local `plugins validate`, hermetic git install, `skills list|path|install`, MCP initialize/ping/tools/list/tools/call |
| `AutoWallpaperTests`, `CronConfigTests`, `CronScheduleTests`, `CronSchedulerTests`, `CronStoreTests`, `CronExecutionTests`, `CronProviderTests`, `LinkwardenTests`, `PortProviderTests` | 2.25.0 features: auto wallpaper rotation, cron config/schedule/scheduler/store/execution/provider, Linkwarden config/client/provider/token store, full-command port preview/search |
| `AskTests` | Ask config round-trip without secrets, free-first model order, endpoint scoping, response/error parsing, quota fallback, invalid-key endpoint skipping, Settings model precedence, streaming, saved chats and sources, markdown blocks/tables/images, web-search parsing and the untrusted system note |
| `KeepAwakeTests` | keep-awake start/stop, timed expiry, provider rows/actions, clamshell toggle independence, clamshell flag cleanup, AC/battery guard transitions |
| `ExternalProviderTests` | NDJSON round-trip against the hello example |
| `ProviderScaleTests` | every provider on a shared 1000-entry fixture: result counts, ranking paths, cold/warm cache timing, the 300 ms global deadline and the 10 s bound `/trigger` deadline |
| `ThemeApplyIntegrationTests` | Apply/uncheck/Revert against a sandbox HOME with real kitty, Ghostty, zellij, Neovim, fish and Starship configs, the `palette.json` handoff (`source`, `theme_id`) and one managed block per file after a second apply |
| `WallpaperApplyIntegrationTests` | a sandbox desktop picture runs the real pywal extraction, rewrites `palette.json` to `source = "wallpaper"`, and a repeat apply rewrites the same palette and one include |
| `LaunchHangsTests` | launch maintenance waits for first search, prompt paths avoid `runModal`, login-item path parsing |
| `FeedbackTests` | pastes, openings, provider failure and deadline including 24 blocking providers and bound `/trigger` timeouts |
| `ProcessRunnerTests` | environment, process-group cleanup, large stdout draining and timeout |
| `ControllerIntegrationTests` | the real `SearchController`/`AskWindowController`: hide resets the query and selection, terminal/scratchpad/preview replace each other, and opening Ask leaves the panel's draft alone |
| `CheatsheetTests` | extension filter and previews, setup/empty rows, and a `[cheatsheets] folders` entry written to `config.toml` reaching the provider through `ConfigLoader` |
| `PaletteMenuTests`, `PaletteMenuControllerTests` | menu row rules, separator/disabled skipping, search/filter, and the rows the real `paletteMenuPickerItems` builder makes; the panel stays non-key with its parent still key, the local key monitor routes arrows/typing/backspace/Return/Esc, first click selects a row and an outside click dismisses and is consumed |
| `ThemeCardsTests`, `ThemeFanTests` | deck order (wallpaper first), filtering, favourites, wallpaper listing, fan geometry, thumbnail cache, open/flip timings |
| `ThemeFormatTests`, `ThemeIDTests` | per-format generated syntax (Lua/KDL/TOML/XML headers), display-name → id resolution and migration |
| `ThemingIncludesTests`, `ThemingReloadTests`, `ThemingTests` | marker blocks per format, created-file removal, backup/Revert, per-target reload truth, palette extraction |
| `AnnotationInteractionTests` | pointer hit-test, delete selected, one-step move undo, crop clamping |
| `CaptureDisplayChooserTests` | pointer-display default and fallback, single-display skip, screenshot `-D` arguments per mode, chooser highlight wrapping, cancel without capture, recording pointer default |
| `RecordingRegionTests` | local/AppKit/Quartz region conversion on primary and negative-origin secondary displays, drag normalisation and clamping, minimum-size rejection, parse/format round-trip, `-R` arguments, disabled-record rule, boundary frames across displays, overlay lifecycle |
| `RecordingGlassControlsTests` | region/window skip the display chooser in both the app and `ShotProvider`, full-screen still chooses, control-bar coordinator lifecycle and borderless/excluded panel properties, options bar scripts/keyboard/bottom-center anchor, status-item recording title and click rules |

## Provider conformance harness

`Tests/PaletteTests/ExternalProviderTests.swift` starts
`Resources/Examples/hello/main.py` with `python3`, sends the legacy `init` and
`query` frames through the shim, and asserts:

- a `results` message with at least one item for a matching query;
- the item carries the provider id and mapped metadata;
- `activate` produces a `notify`;
- `shutdown` exits the process.

The v3 plugin contract is exercised by the plugin tests above; use
`Resources/Examples/plugins/sh.1password/` as the template for a
JSON-RPC 2.0 plugin.

## Plugin, CLI and socket testing

Validate a manifest without launching the app (the SwiftPM product is
`PaletteCLI`; the assembled app ships it as `Helpers/palette`):

```sh
swift run PaletteCLI plugins validate Resources/Examples/plugins/sh.1password
swift run PaletteCLI plugins validate Resources/Examples/plugins   # every directory
build/Palette.app/Contents/Helpers/palette plugins validate Resources/Examples/plugins/sh.1password
```

Targeted unit and integration suites:

```sh
swift test --filter JSONRPCTests
swift test --filter PluginManifestTests
swift test --filter PluginHostTests
swift test --filter CapabilityRegistryTests
swift test --filter BitwardenPluginIntegrationTests
swift test --filter GitHubPluginIntegrationTests
swift test --filter FilesPluginIntegrationTests
swift test --filter SnippetsPluginTests
swift test --filter ThemePluginTests
swift test --filter CapturePluginTests
swift test --filter OnePasswordExamplePluginTests
swift test --filter FileToolsCoreTests
swift test --filter PDFPluginTests
swift test --filter ImagePluginTests
swift test --filter ArchivePluginTests
swift test --filter ChecksumPluginTests
swift test --filter DedupePluginTests
swift test --filter BatchRenamePluginTests
swift test --filter PaletteSocketTests
swift test --filter PaletteCLITests
swift test --filter PaletteMCPTests
```

Manual third-party plugin check (use a temporary `XDG_CONFIG_HOME` to avoid
touching your real plugins):

```sh
export XDG_CONFIG_HOME=/tmp/palette-plugin-test
mkdir -p "$XDG_CONFIG_HOME/palette/plugins"
cp -R Resources/Examples/plugins/sh.1password "$XDG_CONFIG_HOME/palette/plugins/sh.1password"
PALETTE_PLUGIN_CONSENT=allow build/Palette.app/Contents/MacOS/Palette
```

Then open the launcher, type `/pw` and check the consent sheet, `/pw` rows,
copy actions, missing token/setup row and missing `op`/install row (or set
`PALETTE_PLUGIN_CONSENT=deny` to see the visible permission row). Unattended
script runs can change stored decisions with `plugin_permissions=<id>=allow` or
`plugin_permissions=<id>=reset`. Settings → Plugins can switch capability
implementations, toggle plugins, Allow/Reset permissions and show diagnostics.

Socket, CLI and MCP checks against a running app (start Palette separately, or
use the same isolated env as `Scripts/e2e.sh`):

```sh
HELPER=build/Palette.app/Contents/Helpers/palette
"$HELPER" search "github pr" --json --limit 20 --trigger ghp
"$HELPER" action "<item-id-from-search>" --action open
"$HELPER" watch "github pr"          # JSON updates; Ctrl-C sends cancel
"$HELPER" plugins list
"$HELPER" plugins enable bitwarden
"$HELPER" plugins disable bitwarden
"$HELPER" plugins install git+file:///path/to/plugin-repo --ref main
"$HELPER" skills list
"$HELPER" skills path
"$HELPER" skills install palette --dir /tmp/palette-skills --force
"$HELPER" mcp                        # drive with an MCP stdio client
```

The socket is `$XDG_STATE_HOME/palette/palette.sock` (default
`~/.local/state/palette/palette.sock`), mode `0600` inside a `0700` directory.
When the app is not running every socket command prints
`Palette is not running` and exits 2; `plugins validate`, `plugins install` and
the `skills` commands run locally. `skills list` names the bundled `palette`
and `palette-plugin` skills with descriptions, `skills path` prints the bundled
skills directory, and `skills install <name>... --dir <dir> --force` copies the
named skills to `--dir` (default `~/.agents/skills`, or
`PALETTE_AGENT_SKILLS_DIR` when set) without overwriting unless `--force` is
passed.
`mcp` exposes `palette_search`, `palette_action`, `palette_clipboard` and
`palette_theme` over stdio.

## Unattended UI harness

For an unattended Mac (or CI), drive the real app with `PALETTE_SCRIPT`. Steps
run after launch and are separated by `;`:

```sh
PALETTE_SCRIPT='show; query=Safari; wait=1.2; actions; \
  snapshot=/tmp/safari-actions.png; exit' \
  build/Palette.app/Contents/MacOS/Palette
```

Supported steps: `show`, `hide`, `toggle`, `actions`, `settings`, `exit`,
`query=<text>`, `rail=<id>`, `railfocus`, `focus=<search|list|rail|strip>`,
`scratchlist`, `snapshot=<path>`, `shot`,
`settings_tab=<index>`,
`settings_size=<w>x<h>`, `settings_edit=<field>=<value>`,
`settings_clear_search`, `theming_apply=<theme>`, `awake=<seconds>`,
`settings_snapshot=<path>`,
`screen_override=<w>x<h>`, `window_snapshot=<path>`, `statuspanel`, `statuspanelclose`,
`statuspanel_snapshot=<path>`, `askwindow=<question>`, `chatwindow`,
`chatopen=<index>`, `ask_cancel`, `asktoggle`, `askclose`,
`palette_menu=<probe|picker|engine_browser>`, `palettemenu_probe`,
`wait=<seconds>`, `dump=<path>`, `assert=<cond>`,
`wait_until=<cond>[;timeout=<s>]`, `wait_file=<path>[;timeout=<s>]`,
`theming_wallpaper=<faithful|vivid>[@<fixture>]`,
`live_capture_screen=<path>`,
`live_capture_window=<owner|pid:N|pidfile:<pid-path>>|<title>|<path>`, and
`key=<token>` where token is `up`, `down`, `enter`, `esc`, `tab`, `space`,
`comma`, `k`, `r`, `w`, `1`…`9`, optionally prefixed with `cmd+`, `opt+`, or
`shift+` (for example `key=cmd+k`). `snapshot` writes the panel content without
screen-recording permission, so it works on a locked display.

Theme cards have their own steps: `themecards` opens the Colors deck,
`themecards_mode=colors|wallpapers` switches mode, `themecards_next` / `_prev` /
`_first` / `_last` move, `themecards_filter=<text>` types into the filter,
`themecards_tab` toggles favourites, `themecards_favourite` marks the front
card, `themecards_apply` applies it without Return, `themecards_preview` and
`themecards_previewclose` open and collapse the full-screen preview, and
`themecards_snapshot=<path>` / `themecardsclose` capture and close it.
`theme_cards` / `theme_cards_mode=colors|wallpapers` / `theme_cards_select=<index>`
/ `theme_cards_choose` / `theme_cards_snapshot=<path>` are the sparse versions
used to render the wallpaper chooser: `select` focuses the nth filtered card and
`choose` is Return (opens the Faithful/Vivid chooser without applying).
`Scripts/theme-cards-snapshot.sh` uses those steps to render
`Tests/Snapshots/theme-cards-fan.png`, `theme-cards-preview.png`,
`theme-cards-wallpapers.png` and `theme-cards-wallpaper-preview.png` headlessly,
which is how the hand, the dimming, the lifted card, the focused preview and the
Wallpapers mode are checked without opening the app.

A scripted run never takes focus. Windows are ordered to the back of the normal
level, panels never become key, the app stays an accessory (no Dock icon), and a
resign-key auto-hide is ignored so clicking elsewhere cannot break a flow.
Typing and `key=` steps call the controller directly, so they need no key
window. The app logs `Script mode: … shown without activation` for every quiet
presentation, and `assert=appActive=false` proves it from inside the app.

Capture display chooser steps: `capture_displays=<count|name@WxH|name@WxH|…>`
overrides the enumerated displays for the run (a count makes that many fake
displays, a `|`-separated list gives names and optional sizes); `shot` opens
the chooser when the list has more than one display; `capture_chooser_select=<displayIndex>`
moves the highlight, `capture_chooser_snapshot=<path>` writes its content view,
`capture_chooser_confirm` is Return, and `capture_chooser_cancel` is Escape.
`key=` also routes arrows, Tab, Return and Escape to an open chooser. The dump
exposes `captureChooserOpen` and `captureChooserSelection`.

Recording region steps: `recording_options` (alias of `record_options`) opens
the recording options glass bar bottom-center; `recording_area=screen|display|selection`,
`recording_display=<index>` and `recording_region=<x,y,w,h>` set the open
bar's state; `recording_options_snapshot=<path>` writes its content view (the
three target states render different heights: compact controls, display
thumbnail cards, or the selection summary). `key=` routes arrows, Return and
Escape to the open bar (arrows cycle targets, Return records when allowed,
Escape cancels).
`region_selector` opens a scripted, never-on-screen preview of the drag
selector on the primary display (pre-filled from the panel's region);
`region_selector_drag=<x1,y1,x2,y2>` fakes a local top-left drag,
`region_selector_snapshot=<path>` writes the preview, and
`region_selector_confirm` / `region_selector_cancel` close it (confirm writes
the dragged rectangle back into the options bar). `recording_boundary_snapshot=<path>`
renders the boundary outline view for the current area without putting any
window on screen. Scripted runs never show the real selector or the recording
boundary. Recording control steps: `recording_control_show` shows the
non-activating glass control bar (in script mode ordered to the back, with a
quiet-presentation log line), `recording_control_elapsed=<seconds>` freezes its
timer display for the snapshot (for example `12` renders `0:12`),
`recording_control_snapshot=<path>` writes its content view, and
`recording_control_hide` dismisses it. The bar has only elapsed, red indicator
and Stop — no Pause control.

```sh
PALETTE_SCRIPT='recording_options; wait=0.5; recording_area=selection; \
  recording_region=120,80,640,360; wait=0.4; \
  recording_options_snapshot=/tmp/recording-options.png; exit' \
  build/Palette.app/Contents/MacOS/Palette
```

`screen_override=<w>x<h>` overrides the panel size and preview layout metrics for a
scripted run (for example `screen_override=1080x1920` to render the portrait
below-list preview), while the panel is still clamped to the real visible
screen.

Other hooks: `PALETTE_QUERY`, `PALETTE_SHOW_ON_LAUNCH`,
`PALETTE_SNAPSHOT`, `PALETTE_SNAPSHOT_DELAY`, `PALETTE_EXIT_AFTER_SNAPSHOT`,
`PALETTE_ACTIONS` and `PALETTE_FORCE_HOTKEYS=1` (register the real Carbon
shortcuts in script mode; used by the `hotkeys` e2e flow). `dump` also exposes
the Ask window as `askWindows`, `askStreaming`, `askTurns`, `askChats`, and
`askBadge`, the AppKit window as `panelFrame`/`panelScreenFrame`/`panelGeometryOK`,
the live shortcut count as `registeredHotkeys`, and selectable-row state as
`selectedCount` plus per-item `selectable`/`selected`.

Cross-app theming needs a home of its own, or a scripted apply would edit the
real kitty/Ghostty/fish configs. `PALETTE_HOME` moves every managed path into a
temp directory, and `PALETTE_KITTY` points the reload step at a fake binary:

```sh
PALETTE_HOME="$TMP/home" PALETTE_KITTY="$TMP/bin/kitty" \
PALETTE_STATE_DIR="$TMP/state" PALETTE_CACHE_DIR="$TMP/cache" \
PALETTE_SCRIPT="theming_apply=default-dark; wait=1; dump=$TMP/dump.json; exit" \
  build/Palette.app/Contents/MacOS/Palette
```

`dump` then carries a `theming` object with the apply status and one
`{id, title, state, note}` row per target, so a shell check can assert the
markers and the reload answers.

The harness calls the same `SearchController` keyboard path as the panel, but
it does not test Carbon hotkey delivery or real typing. Check those manually.

### What quiet script mode cannot reproduce

Script mode cannot enter a native menu-tracking loop, because it never opens a
native `NSMenu` and never activates the app. The custom, non-activating panels
replaced those menus for exactly that reason. The script steps still open them
for manual snapshots: `statuspanel` opens the status-item panel, and
`palette_menu=<probe|picker|engine_browser>` opens a representative menu, a
`PaletteMenuPicker` menu, or the engine browser picker. While one is open the
dump exposes `paletteMenuOpen`, `paletteMenuRows`, `paletteMenuHighlight` and
`statusPanelOpen`, `statusPanelRows`, `statusPanelHighlight`. `palettemenu_probe`
stands in for a global hotkey callback and increments `paletteMenuProbe`; a
native tracking loop would block that callback until the menu closed.
`key=` routes Up/Down/Return/Esc to the open panel. The row model behind both
panels is pinned in `PaletteMenuTests` and `StatusPanelMenuTests`;
`PaletteMenuControllerTests` hosts real windows to prove the menu panel never
becomes key (the parent stays key), its local key monitor routes typing and
navigation, and first-click row selection plus consumed outside clicks still
work. The e2e suite does not re-check it.

What remains human-only: the system app menu bar, Services, file panels,
first-run and TCC alerts, and confirming that a real Carbon hotkey still fires
while a panel is open. The theme cards gallery renders in script mode without
activation, but its steps drive the deck model directly: real arrow-key handling,
typing into the filter, click-to-deal and drag on a card, the lift animation and
the preview's grow-from-the-card spring are checked by eye (see
`theme-cards-fan.png`, `theme-cards-preview.png`,
`theme-cards-wallpapers.png` and `theme-cards-wallpaper-preview.png`). Script
mode can also prove the
app stayed out of focus (`appActive=false`), but not that a real activation
(click, Dock, `open`) leaves the panel placed correctly. Those stay on the manual
checklist.

## E2E flows

```sh
make e2e           # Scripts/e2e.sh; builds build/Palette.app if it is missing
```

`Scripts/e2e.sh` runs one flow per launch. Each flow gets its own temp
`PALETTE_HOME`, `PALETTE_CONFIG_DIR`, `PALETTE_STATE_DIR` (SQLite database and
logs), `PALETTE_CACHE_DIR`, and `PALETTE_SUPPORT_DIR` (Ask key file and web-app
profiles), so the real `~/.config/palette`, `~/Library/Application Support` and
dotfiles stay untouched. It fails on a non-zero exit, a missing `SCRIPT OK` in
the log, a missing quiet-presentation log line, or a missing artifact, and it
kills a leftover Palette process before exiting.

E2E is the bundle-only layer: each flow proves something a test process
cannot. Functional behaviour lives in `swift test`, where it can assert
controller and file state instead of a screenshot.

| Flow | What only the bundle proves |
|---|---|
| `hotkeys` | the defaults register all 11 Carbon hotkeys against the live keyboard layout with no conflict (`PALETTE_FORCE_HOTKEYS=1`); skipped with a loud line when a Palette process is already running, since it owns those keys |
| `panel-geometry-capture` | the real `NSPanel` is at the configured size inside the active screen's visible frame (`panelGeometryOK`), and a capture request that CI cannot grant TCC for leaves it visible |
| `quit-intercepted` | with the panel open, a terminate request (⌘Q) hides it instead of quitting; reaching `dump`/`exit` proves the process survived |
| `cold-launch-script` | a cold launch with nothing but an isolated home accepts the script grammar and writes a parseable dump |
| `capture-display-chooser` | with a faked two-display list, `shot` opens the non-activating chooser, select moves the highlight to display 2, its content view snapshots, and cancel closes it without a capture |
| `recording-region-options` | the options bar selection state, region selector preview and confirm flow render headlessly without painting over the screen |
| `recording-glass-controls` | with a faked two-display list, the options bar snapshots in screen, display and selection (empty and valid region) states, then the recording control bar renders elapsed `0:12` with its Stop button, all without focus or a real recording |
| `no-surviving-children` | quitting reaps the PTY child the embedded terminal started (a `sleep 4242` launched into the panel) instead of orphaning it |

The capture flow asserts panel visibility only: a real capture needs Screen
Recording TCC, which CI does not grant. `hotkeys` is the one flow that needs
the real keyboard layout, so quit an installed Palette before running `make
e2e` locally (it registers the same keys); CI runners have none.

Flow checks that need JSON parsing use `plutil` (`check_dump`), so no extra
tool is required.

`make test`, `make e2e`, `make e2e-scale`, and `make layout-check` run under `taskpolicy -b` and
`nice -n 10`, and the scripts do the same for their internal builds and app
launches, so a run yields to whatever the user is doing. Timing-sensitive flows
use `wait_until=` instead of a fixed sleep for that reason.

`make debug-app` builds `build/Palette Debug.app` with its own bundle id and
isolated config, then launches it through LaunchServices so permission prompts
attribute to Palette Debug instead of the terminal. E2E still launches
`build/Palette.app` directly.

Three steps make a script verifiable: `dump=<path>` writes the observable
state as JSON, `assert=<condition>` records a failure when the condition is
false, and `wait_until=<condition>;timeout=<seconds>` polls until it holds
(5 s default). Any failure makes the process exit non-zero.

## Live verification harness (local-only)

```sh
make e2e-live     # Scripts/e2e-live.sh; builds build/Palette.app if stale
```

This is the offline, opt-in companion to `make e2e` for this Mac's real GUI
apps. One scripted Palette launch applies two themes, wallpaper Faithful and
wallpaper Vivid in sequence while real kitty, Neovim/Neovide, fish/Starship and
a dedicated zellij session are running. It is not part of CI.

Prerequisites: macOS arm64 with Homebrew `zellij`, `kitty`, `neovide`, `nvim`,
`fish`, `starship` in `/opt/homebrew/bin`, plus the Swift toolchain for the
small checker. Screen Recording permission is optional: Palette is launched
through LaunchServices (`open -n --stdout … --stderr …`), so its own
`screencapture` child is attributed to Palette. A plain shell `screencapture`
stays denied; the harness never uses it. When the build's Screen Recording
grant is not effective, `screencapture` can return an all-black frame (or the
hook writes `.tcc-blocked` when preflight denies it); the checker detects the
blank frame and the harness reports an explicit
`SKIP pixels.capture — TCC-BLOCKED` while still verifying the palette files,
contrast contracts and live application state. (On this Mac the installed
`/Applications/Palette.app` has the screen grant, while a fresh worktree build
launched via `open` returns black frames, so the pixel step reports TCC-BLOCKED
and the deterministic checks carry the run.)

Everything is sandboxed under `${TMPDIR}/palette-e2e-live` (override with
`PALETTE_E2E_LIVE_DIR`): `home/.config/palette` (config + generated theme +
managed includes for kitty, Ghostty, zellij, nvim, fish, zsh and Starship),
sandbox `tmp/` for the kitty listener, state/cache/support, and a stable
`run/` for the persistent Neovim socket. Real user configs are hashed before
and after and the user's zellij sessions (`Palette`, `Work`, `Scratchpad`, …)
are listed before and after to prove they were untouched. Palette's zellij
child is wrapped to use the real HOME/TMPDIR, and runtime theme switching is
restricted with `PALETTE_ZELLIJ_SESSIONS=palette-testing-local`; unset, the
shipping behaviour still switches every running session.

### The persistent session: `palette-testing-local`

The harness creates/reuses one zellij session named `palette-testing-local`
inside the shared zellij server space so `zellij ls` shows it normally. Its tab
`live` holds a fish + Starship prompt pane and a Neovim pane loading
`Tests/Fixtures/e2e-live/test_buffer.c` with syntax highlighting, a Visual-Line
selection and error/warning diagnostics; zellij's Bars serve as the tab/bar.
Neovim listens on `run/nvim-zj.sock`. Each run opens a fresh sandbox kitty
window that attaches to the session (and resolves its own managed listener in
the sandbox `tmp/`), plus a sandbox Neovide window; both are closed at the end
while the zellij session persists for the next run. If the session is unhealthy
(missing socket or listener) only `palette-testing-local` is recreated.

Reset the harness completely:

```sh
zellij delete-session --force palette-testing-local
rm -rf "${TMPDIR:-/tmp/}palette-e2e-live"
```

### What it checks

- **Palette files & includes**: `palette.json`, `kitty.conf`, `nvim.lua`,
  `fish.fish`, `zellij.kdl`, `starship-theme.toml` (and snippet) agree on the
  applied palette; each sandbox config has one managed block; `palette.json`
  records source/theme/variant correctly.
- **Contrast contract**: selection background vs body background ≥ 2.0:1,
  selection foreground vs band ≥ 4.5:1, body text ≥ 4.5:1, curated/Vivid ANSI
  slots clear the readability floor and ≥ 10 of 14 normal/bright slots are
  distinct.
- **Live apps**: Neovim highlights queried over `--listen` (`Normal`, `Visual`,
  `VisualNOS`, `Comment`, `String`, `Number`, `Keyword`, `Type`, `Function`,
  `DiagnosticError`, `DiagnosticWarn`), kitty `@ get-colors`, fish sourced
  colour variables with `STARSHIP_CONFIG`, Starship's own `module character`
  truecolor, and the zellij prompt/session.
- **Live reload**: a second theme is applied while the same Neovim/Neovide,
  kitty and fish processes stay alive; PIDs are compared and the live states
  must match the new palette.
- **Wallpaper Vivid**: fixture Faithful then Vivid; `palette.json` records the
  variant; Vivid is compared against Faithful for higher mean saturation,
  contrast not lower than Faithful, ≥ 4.4:1 ANSI contrast, ≥ 10 distinct
  slots, dark background and no pastel-white washout. No exact hex set is
  pinned.
- **Real window pixels** (when Screen Recording is effective): the harness
  takes full-screen captures through Palette's own `screencapture -x` child at
  the key phases and the checker crops each launched window's bounds by PID,
  sampling the dominant background, presence of the selection band and its
  measured contrast, syntax colours, and Vivid washout. On this macOS build a
  worktree bundle without an effective grant gets an all-black frame from
  `-x` (while `-l<windowid>` and `-R<x,y,w,h>` are refused); the checker
  detects the blank frames and the harness reports TCC-BLOCKED instead of
  false failures. `live_capture_window` remains available and tries window
  mode before a rect fallback.
- **Provider smoke matrix**: `Scripts/e2e-live/providers.sh` drives queries in
  the same Palette launch and checks dumps for apps, files/edit, clip route,
  emoji, calc, atlas, theme, bookmarks, cheatsheets, web, port and zj.
  `/gh` is skipped (auth/network) and `prts` is skipped (no such trigger in
  this tree; `/port` is checked instead). The atlas review flow runs against a
  sandbox `~/.config/atlas/state.json` and two sandbox documents using a fake
  `atlas` binary in the harness bin dir: it ticks both documents with Space,
  confirms **Review 2 selected**, and checks the selected count, top row,
  reset after success (`selectedCount=0`) and exact argv
  `CALL review <alpha> <beta note>`. Atlas defaults honour `PALETTE_HOME`, so
  the real `~/.config/atlas` is never read or modified. Script dumps expose
  `selectedCount` and per-item `selectable`/`selected` flags.

Each check prints `PASS`, `FAIL`, or `SKIP`; the run ends with counts and exits
non-zero on any failure. The run directory is a temp dir deleted on exit
(`E2E_LIVE_KEEP=1` keeps it for debugging).

### Live-harness script hooks

These test-only hooks are added to `PALETTE_SCRIPT` (inert outside script
mode):

- `wait_file=<path>[;timeout=<s>]` waits until the harness creates a sync file
  (default 120 s) and records a failure on timeout.
- `theming_wallpaper=<faithful|vivid>[@<fixture path>]` applies the wallpaper
  variant through the palette engine, optionally overriding the wallpaper
  picture with a fixture (no desktop-picture change).
- `live_capture_screen=<path>` runs Palette's `/usr/sbin/screencapture -x`.
- `live_capture_window=<owner|pid:N|pidfile:<path>>|<title>|<path>` captures
  the first matching on-screen window; `pidfile:` reads the PID the harness
  wrote, and window-id capture falls back to a screen rectangle. The live
  harness itself captures the screen and crops by PID because window/rect
  capture is refused on this macOS build even with Screen Recording granted.
- If Screen Recording is denied, the capture hooks write `<path>.tcc-blocked`,
  log a warning and do not fail the script.
- `PALETTE_ZELLIJ_SESSIONS=<comma-separated names>` restricts zellij's runtime
  theme switch to those sessions (unset keeps switching all sessions).

### Scripted agent consent

In `PALETTE_SCRIPT` mode only, set
`PALETTE_AGENT_CONSENT=allowOnce|allowAlways|deny|denyAlways` to answer agent
approval prompts without the modal alert. A comma, pipe or whitespace separated
sequence answers successive prompts in order and repeats the last decision;
when unset or invalid, scripted mode denies. Leave the variable unset outside
script mode — the real NSAlert prompt is used instead.

Agent write/run requests wait up to 120 seconds for a human decision (other
socket requests keep the 5-second client timeout). If the client times out,
cancels or disconnects, the pending prompt is dismissed, no mutation or policy
persistence runs, and the audit log records `cancelled`. `palette mcp` forwards
the MCP client's `initialize.clientInfo` as the socket handshake identity so
audit entries name the MCP client instead of `palette-cli`.

## Scale and performance budgets

`ProviderScaleTests` (`Tests/PaletteTests/ProviderScaleTests.swift`) runs every
provider against a shared 1000-entry fixture built once per test run by
`ScaleFixtures.swift` (about 2 s of setup) and removed when the class
finishes: 1000 files, 60 real git repositories with 17 dirty files each (1020
dirty files) plus one repository with ten worktrees, 1000 clipboard rows
inserted through `insertClipboard`, 1000-row payloads and fake `gh`/`bw`/`lsof`/
`docker`/`zellij`/`devx` tools, 1000 `.app` bundles, 1000 Atlas entries and
files, 1000 theme TOMLs, 1000 bookmarks/snippets/commands, 1000 SSH hosts, 1000
cheatsheets and 1000 captures. The full catalog and the NDJSON external
provider are covered too.

Budgets are deliberately loose so a loaded CI runner still passes; cache tests
use a 150 ms fake shell-out so the cold/warm gap is measurable. The numbers
below are from a 2026-12-18 run on the development Mac (M-series, debug build,
`swift test --filter ProviderScaleTests`):

| Provider | Entries | Cold ms | Second query ms | Rows returned |
|---|---:|---:|---:|---:|
| paths (native + in-process ranking) | 1000 files | 255.2 | 12.8 | 1000 |
| paths (native ranker query, 50k snapshot) | 50000 paths | 290.0 | — | 1 |
| clip | 1000 rows | 68.3 | 67.3 | 1000 |
| git | 1020 dirty files / 60 repos | 161.2 | 0.4 | 60 |
| gh (repo list) | 1000 JSON rows | 169.1 | 0.1 | 1000 |
| atlas | 1000 entries | 105.7 | 17.1 | 100 (cap) |
| emoji | 3967 catalog | 6.6 | 41.3 | 3967 |
| theme | 1000 user TOMLs | 48.8 | 1.1 | 1148 |
| bookmark | 1000 TOMLs | 13.2 | 12.8 | 1000 |
| snip | 1000 TOMLs | 342.6 | 172.1 | 1000 |
| cmd | 1000 TOMLs | 20.5 | 20.9 | 1000 |
| external (NDJSON) | 1000 rows | 190.2 | 15.9 | 1000 |
| apps | 1000 bundles | 182.9 | 4.5 | 1000 |
| ssh | 1000 hosts | 11.9 | 11.6 | 1000 |
| cheat | 1000 files | 26.1 | 0.7 | 80 (cap) |
| shots | 1000 screenshots | 7.5 | 1.1 | 60 (cap) |
| port | 1000 listeners | 168.1 | 2.7 | 1000 |
| docker | 1000 containers | 459.5 | 3.7 | 1000 |
| zj | 1000 sessions | 172.9 | 1.3 | 1002 |
| bw | 1000 vault items | 464.8 | 7.3 | 1000 |
| proj | 1000 projects | 482.3 | 4.9 | 1002 |

The shell-out rows marked with a 150 ms fake (`port`, `docker`, `zj`, `bw`,
`proj`, `gh`) show the stale-cache hit: the second query returns from the
snapshot in single-digit milliseconds while the cold build pays the process
cost. `PathsProvider` waits for its background snapshot on the first query; the
second query ranks the snapshot in-process.

Registry-level budgets are checked in the same suite: with all scale providers
registered and allowlisted for plain queries, `registry.search` has zero
timedOutProviders and finishes inside the 300 ms deadline (212 ms empty query,
205 ms text query on the development Mac); every bound `/trigger` search stays
under the 10 s bound deadline (slowest 155 ms).

`FeedbackTests` covers the deadline infrastructure with 24 blocking providers.
Row construction for the catalogue menu is checked in-process:
`PaletteMenuLazinessTests` hosts the real view and asserts SwiftUI builds only a
page of rows. The fanned deck logs its catalogue build time
(`Theme cards catalogue: … in … ms`) but has no hard budget; card flips and
thumbnail loads are bounded by drawing only the cards near the selection.

`AnnotationInteractionTests` drives the editor model, not the window: hit-test
picking, delete-selected, one undo step per move, and crop clamping. The
corner-handle text resize added in 2.19.0 is not covered here yet; extend this
suite against the annotation model rather than the crop path.

## App-level scale e2e (local-only)

```sh
make e2e-scale     # Scripts/e2e-scale.sh; builds build/Palette.app if stale
```

`Scripts/e2e-scale.sh` launches the assembled app once per provider against an
isolated home and 1000-entry fixtures. It sets `CFFIXED_USER_HOME`, `HOME`,
`PALETTE_HOME`, `PALETTE_CONFIG_DIR`, `PALETTE_STATE_DIR`, `PALETTE_CACHE_DIR`
and `PALETTE_SUPPORT_DIR` under one temp dir and puts fake `gh`/`bw`/`lsof`/
`docker`/`zellij`/`devx`/`kitty` binaries first on `PATH`; real `git` is used
where the provider needs it. The files plugins need no helper binaries. Seeded data covers the same
shapes as the unit fixture (60 real git repos, 1000 apps/themes/bookmarks/
snippets/commands/SSH hosts/cheatsheets/captures/Atlas entries/projects, a
1000-row clipboard SQLite store, a 1000-row NDJSON external provider).

Each case runs `show; query=…; wait_until=…; assert=itemCount>N; dump=…;
snapshot=…; exit` and prints one row (provider, seeded entries, returned rows,
wall ms, PASS/FAIL/SKIP); all queries are bound triggers except the apps probe.
`bw` is skipped locally with a reason because the app needs an interactive
unlock; the unit suite covers 1000 Bitwarden items with a fake `bw` session.
The harness also proves cleanup: it fails on a surviving Palette or fake child
process, compares checksums of the real user config/SSH/Atlas/devx files before
and after, and removes the sandbox unless `PALETTE_E2E_SCALE_KEEP=1` keeps it
for debugging. It is not part of CI. On a 2026-12-18 run all 20 runnable
cases passed (1.5–5.5 s per launch) with `bw` skipped as described above,
no leaks, unchanged real configs and the sandbox removed.

## Layout check

Unit tests cannot see a clipped label or a squashed stepper. `make layout-check`
renders every Settings pane headlessly — all 23 of them — and compares each with
the reference in `Tests/Snapshots/`:

```sh
make layout-check                  # fail if any section drifts more than 2%
Scripts/layout-check.sh --record   # accept the current rendering
```

Snapshots are normalised to 900 px wide, so a different display scale does not
produce noise, and differences below a 6% channel delta are ignored. A focused
text field used to make the numbers wobble; the capture resigns first responder
before rendering. Run it after any change to `SettingsView`.

## Release integrity

`.github/workflows/release.yml` runs only on a `v*` tag whose commit is on
`main` or `release-2.x`, and refuses a tag whose version is not SemVer or
disagrees with `Resources/Info.plist` or `CHANGELOG.md`. It runs the tests,
builds the zip, attests it with GitHub build provenance, writes
`SHA256SUMS`, and publishes the release as a draft first — immutable releases
cannot be edited afterwards, so the notes and assets are fixed while it is still
a draft, then the workflow flips it. The workflow also refuses to downgrade a
newer stable or beta cask, marks older-track releases `--latest=false`, fails
fast when `TAP_DEPLOY_KEY` is missing, and verifies GitHub's pinned SSH host
keys before updating the tap.

A `smoke` job then downloads the published assets back the way a user does,
checks `shasum -a 256 -c SHA256SUMS`, verifies build provenance with
`gh attestation verify`, unzips the app, checks
`codesign --verify --deep --strict`, and confirms the app's
`CFBundleShortVersionString` matches the tag. When the optional signing secrets
are configured (`MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD`,
`APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD`, `APPLE_TEAM_ID`), the release job
signs with a Developer ID, notarizes with `xcrun notarytool submit --wait`,
staples with `xcrun stapler staple`, and the smoke job additionally runs
`spctl --assess --type execute` and `xcrun stapler validate`. Without them the
ad-hoc fallback is unchanged; a partial secret set fails the release early.
`Scripts/verify-signing.sh build/Palette.app` runs the same local checks on a
bundle. The same commands verify a
download (`gh attestation verify Palette-<version>.zip --repo Myleshen/palette`
and `shasum -a 256 -c SHA256SUMS`), documented in README → Release integrity.

`Scripts/release-check.sh` uses a locally installed `openspec` when present;
on CI it downloads the pinned `@fission-ai/openspec@2.2.0` tarball, checks its
SHA-512 SRI, and installs it with npm scripts disabled.

## Manual macOS checklist

Run `make run`, then work through this list. Items marked ⚠ require permissions.

**Lifecycle**
- [ ] Menu bar icon appears; no Dock icon.
- [ ] `⌥Space` toggles the panel; it appears on the active space and above
      full-screen apps.
- [ ] Typing immediately goes into the search field.
- [ ] `Esc` clears a non-empty query, then hides.
- [ ] Clicking outside hides the panel.

**Apps and calculator**
- [ ] Typing `saf` lists Safari; `⏎` opens it.
- [ ] `2+2*3` shows `8`; `⏎` copies it.
- [ ] `sqrt(81)` shows `9`.

**Paths**
- [ ] `/neo dot` lists directories under `~/dev`/`~/dot-files`.
- [ ] `/neof package` lists folders (not files); `⏎` opens in Neovide.
- [ ] `/files package` routes to the selected `files` capability plugin (`neo` by default); switching to `neof` in Settings → Plugins shows folders only instead.
- [ ] Files named with spaces and newlines display and open correctly.
- [ ] `node_modules`, `.git`, `.build`, and `Library` are absent.
- [ ] Rename a folder while the panel is open; `⌘R` refreshes results.
- [ ] With `/opt/homebrew/bin` and `/usr/local/bin` removed from `PATH`, `/edit` still lists files (no install row).

**Clipboard**
- [ ] Copy text in another app; it appears under `/clip`.
- [ ] `⏎` copies it back; `⌘⏎` pastes into the previous app. ⚠
- [ ] Concealed clipboard writes (password managers) do not appear.
- [ ] Duplicate copies do not create duplicate rows.
- [ ] History survives a relaunch.

**Zellij**
- [ ] `/zj` lists existing sessions.
- [ ] `⏎` attaches in kitty, creating a window.
- [ ] `/zj newname` offers "Create session newname"; it starts in kitty.

**Bitwarden**
- [ ] Missing `bw` shows an install row.
- [ ] Logged out shows a login row that opens Terminal.
- [ ] Locked shows an unlock row with a secure prompt; wrong password reports
      an error, correct password reveals items.
- [ ] Searching returns logins; `⏎` copies the password and clears after 30 s.
- [ ] No secret appears in the log or process arguments.

**Ask chat**
- [ ] `⌘⌥A` opens the Ask window; with nothing streaming, `Esc` closes it.
- [ ] `⏎` sends and the answer streams in; **Stop** (or `Esc`) stops it and the
      partial answer stays with a **Stopped** note and **Retry**.
- [ ] Close the window mid-answer; the answer completes, the Dock badge appears,
      and reopening shows the answer and clears the badge.
- [ ] A markdown answer renders a table with aligned columns and a fenced code
      block whose **Copy** button copies the code.
- [ ] The globe (`⇧⌘G`) on for a current question produces a numbered
      **Sources** list; a source opens in the browser.
- [ ] The sidebar lists the chat; **New chat** (`⌘N`) starts an empty transcript,
      and delete asks for confirmation.
- [ ] Quit and relaunch: the chat is still listed and opens with its transcript,
      sources, and model.

**GitHub**
- [ ] `/gha` outside a repository shows **Pick a repository** (`SETUP`);
      `/gha owner/repo` lists runs.
- [ ] A run offers **View Log** in the panel, **Re-run Failed Jobs** behind a
      confirmation, and **Cancel Run** while it is not completed.
- [ ] `/ghn` lists notifications, shows `EMPTY` for a clear inbox, and shows
      `SCOPE` with **Run gh auth refresh** when the token lacks the scope.
- [ ] `/ghr` offers **Clone into …** for the first devx root, plus **Copy slug**.
- [ ] `/proj` with an empty query offers **Clone a repository…** and
      **New project…**; without `devx` the clone row reports the missing tool.

**Provider rail**
- [ ] The rail shows Everything first, then one row per provider; clicking a row
      opens its prefix and `Tab` / `⇧Tab` cycle the same rows.
- [ ] Opening `/clip` with a preview narrows the rail to icons and shows the
      preview pane.

**Settings**
- [ ] Changing a value updates `config.toml` and the footer reports **Saved**;
      there is no Save or Cancel.
- [ ] `⌘F` finds a pane or section; **Reset `<pane>`…** restores only that pane.
- [ ] Clearing an optional shortcut disables it; a duplicate shows an inline
      error and a footer count.

**Themes**
- [ ] Themes list under `/theme`; selecting one updates the UI immediately.
- [ ] Editing the theme file and pressing `⌘R` applies changes.
- [ ] Invalid TOML keeps the previous theme and logs a diagnostic.
- [ ] System dark/light switch updates the theme in `auto` mode.
- [ ] Reduce Transparency removes the blur.

**External providers and plugins**
- [ ] Copy `Resources/Examples/hello` to `~/.config/palette/providers/hello`;
      `/hello` answers queries through the legacy shim.
- [ ] A broken provider surfaces a diagnostic without killing the app.
- [ ] Removing its directory and pressing `⌘R` unregisters it.
- [ ] Copy `Resources/Examples/plugins/sh.1password` to
      `~/.config/palette/plugins/sh.1password`; the first `/pw` shows the
      permission consent (Allow / Allow Once / Deny); denying leaves a visible
      permission row, and Settings → Plugins can Allow or Reset it. The
      README **Create a plugin** tutorial is a smaller runnable `/hello` example
      that covers the manifest, handshake, search/invoke loop and validation.
- [ ] Missing `api_token` shows the setup row; missing `op` shows the install
      row with `brew install 1password-cli`.
- [ ] Settings → Plugins shows the bundled plugins and capability pickers;
      switching `passwords` changes `/pw`, and disabling the selected plugin
      falls back with a visible reason row. Changes apply without a restart.
- [ ] `build/Palette.app/Contents/Helpers/palette plugins validate` accepts the
      bundled and example manifests; `plugins list` works while Palette runs.
- [ ] File-tool plugins (3.3.0) use native pickers and show visible results:
      `/pdf` lists 10 tools; Split PDF on a 3-page PDF (`all` and `1-2,3`) writes
      beside the source without overwriting on repeat; Extract Pages, Merge
      PDFs (multi-select, natural order), Add Password / Remove Password
      (`secure_text`, wrong password errors, copy opens without a password),
      Images to PDF, Rotate, Delete Pages, Extract Text and Compress (either a
      smaller verified copy or an honest "Kept original" message).
      `/image` converts PNG/JPEG/HEIC/TIFF, resizes with aspect kept, and
      compress only writes when smaller. `/zip` zips a file and a folder and
      unzips beside the archive; garbage `.zip` is rejected. `/checksum` copies
      SHA-256 and lists SHA-256/SHA-1/MD5 in the notification. `/dupes` writes
      a report under `$PALETTE_STATE_DIR/filetools/dedupe/` and deletes
      nothing. `/rename` shows the preview/count confirm, renames on confirm,
      leaves files alone on cancel, and bumps colliding names to `name 2`.
      Cancelling any picker exits quietly with "Cancelled". `palette plugins
      test` reports the pickers as cancelled instead of failing.
- [ ] `palette skills list` names `palette` and `palette-plugin`; `skills path`
      points at the bundled skills directory; `skills install palette --dir
      <tmp>` copies it and refuses to overwrite without `--force`.
- [ ] With Palette running, `palette search`, `palette action` and
      `palette watch` work; with it closed they exit 2 with
      `Palette is not running`. `$XDG_STATE_HOME/palette/palette.sock` is 0600
      in a 0700 directory. `palette mcp` answers `tools/list` with the four
      Palette tools.

**Permissions and TCC prompt window level**
- [ ] With Accessibility or Screen Recording not yet granted, open the launcher
      panel (or trigger a capture/recording from it) so macOS shows the TCC
      prompt. The system dialog must appear **above** the launcher panel, not
      behind it. Grant or dismiss it, reactivate Palette, and confirm the panel
      is floating above other apps again; if Palette never becomes active again
      it restores after about 20 seconds. A new prompt triggered while one is
      already in flight must keep the panel below the dialog.

**Updates and upgrade flow**
- [ ] With an update available, open the status panel: it shows
      **Palette <version> available — Update…**, **Release notes**, and
      **Dismiss Update Notice**. Dismissing removes those rows immediately and
      keeps them hidden after quitting and relaunching for that version; a
      newer version brings the notice back. Settings → General → **Updates**
      still offers the explicit Update/Switch button and says the notice was
      dismissed for this version.
- [ ] Triggering Update/Switch (ideally against a beta cask or a local cask
      test) starts the detached runner, Palette may quit while Homebrew runs,
      and Palette reopens after success. `~/.local/state/palette/update.log`
      contains `starting`, `command:`, and `completed` lines;
      `~/.local/state/palette/update/run.zsh` is removed after the run. On a
      failing command the log ends with `FAILED with exit status N` and a
      “Palette update failed” notification names the log path.
- [ ] Automatic checks wait 12 hours between attempts (or reuse the cached
      release on launch); repeated failures back off 15 minutes, 30 minutes,
      and so on up to 12 hours. **Check now** ignores both gates and reports
      failures in Settings.
- [ ] The update notice never appears over a TCC permission prompt while the
      panel is lowered.

**Release signing (manual, when secrets are configured)**
- [ ] With all five signing secrets set, tag a **prerelease** first. The
      release job logs the imported `Developer ID Application` identity,
      `notarytool` succeeds, and the smoke job prints
      “Verified Developer ID signature and notarization ticket”. On a downloaded
      `Palette.app`, `codesign --verify --strict --verbose=2`,
      `spctl --assess --type execute --verbose=2`, and
      `xcrun stapler validate` pass, and `codesign -dv --verbose=4` shows
      `Authority=Developer ID Application`, `TeamIdentifier`, and runtime flags.
- [ ] With none of the five secrets set, the same tag logs
      “Signing secrets absent: using the ad-hoc fallback” and the existing
      ad-hoc smoke checks pass. With only some secrets set, the job fails
      before building with `Incomplete signing secrets`.
- [ ] After the first notarized release, manually update the cask
      `postflight`/caveats (tap and `packaging/homebrew/`) to stop clearing
      quarantine and describing the app as ad-hoc; verify a fresh
      `brew install --cask` on a quarantined download launches without Open
      Anyway.

**Packaging**
- [ ] `make install` replaces `~/Applications/Palette.app`.
- [ ] The app launches after a fresh rebuild and reinstall.
- [ ] Palette installs itself as a login item on first launch from
      `/Applications` (or `~/Applications`); **Open Palette at login** in
      Settings → General turns it off and that choice sticks across reinstalls.
- [ ] Rebuild + reinstall preserves config, state, and clipboard history.

## Earlier verification

Per-release evidence lives in `CHANGELOG.md`; the dated checks below are kept as
history and carry the version they were run on. They are not a claim about the
current build.

- v2.2.2 install check (2026-11-03, macOS 27.2 arm64): `make app` and
  `make install` — release bundle assembled, ad-hoc signed,
  installed at `/Applications/Palette.app` (`dev.myleshen.palette`, LSUIElement,
  version 2.2.2). Launcher, clipboard, terminal, scratchpad, and Ask hotkeys
  registered without a conflict.
- Real OS input: the physical `⌥Space` hotkey opened the panel; typing `safari`
  ranked Safari first; `Esc` hid the panel; typing `2+2*3` and pressing `⏎`
  copied `8` and returned focus to the previous app; typing `/ne` and pressing
  `Tab` completed to `/neo `.
- Live harness runs (real `SearchController`, synthetic key events):
  `/calc` copied a result; clipboard capture picked up new text while running;
  `⌘K` action overlay worked; `/theme` switched live and restored
  Catppuccin Mocha; `/neof package.swift` resolved the right file; `/zj` listed
  sessions and offered a create row; selecting **Copy Bundle ID** on Safari put
  `com.apple.Safari` on the clipboard.
- v2.1.0 checks: the Settings search field jumps to matching sections; the
  global shortcut summary reports conflicts; `/scratch` lists notes with a
  **New Scratch Note** row; `/snip` loaded a TOML snippet and expanded
  `{{date}}`/`{{clipboard}}` in the preview; `/recent`, project, path, port,
  command, Git, and Finder-file rows
  expose **Open in Embedded Terminal**; clipboard file previews use QuickLook;
  app rows expose **Quit App** and **Move App to the Trash…**; physical
  `⌘⌥T`, `⌘⌥S`, and `⌘⌥A` opened terminal, scratchpad, and Ask respectively.
- v2.2.2 checks: Settings → General shows **Keep Awake** with **Keep Mac
  Awake** and **Clamshell Mode (Lid Closed)** ON/OFF toggles and live status.
  Turning Keep Mac Awake off leaves clamshell armed; turning clamshell off
  leaves an active timer alone. The clamshell toggle still opens the standard
  admin prompt, and cancelling it reverts the toggle to OFF.
- v2.2.1 checks: `/awake` shows Clamshell Mode as an **OFF** toggle with
  Turn On/Turn Off actions; cancelling the admin prompt leaves it OFF and
  creates no Palette power assertions. Tests prove clamshell can be armed while
  idle, survives starting a timer, can be turned off without stopping the
  timer, and that Stop clears both.
- v2.2.0 checks: `/awake` rendered the Keep Awake provider tab with the
  indefinite, 15-minute–8-hour, and clamshell rows; pressing `⏎` on the
  indefinite row created live `PreventUserIdleSystemSleep` and
  `PreventUserIdleDisplaySleep` assertions named Palette; the UI changed to
  `ACTIVE` and the footer reported keeping the Mac awake; the clamshell row
  opened the standard macOS administrator prompt and cancelling it removed the
  guard flag. `pmset -g assertions` showed both Palette assertions while the
  session was active.
- Hotkey regression (1.4.1): the previous build's `⌥Space` was dead whenever
  `⌥V` was registered, because a second `InstallEventHandler` replaced the first
  on the same Carbon target. After the shared-router fix, the brew-installed
  1.4.1 opened the launcher with `⌥Space` and the clipboard browser with `⌥V` in
  the same session, with Raycast running.
- v1.9.0 checks: `/clip transform:<id>` showed the full transform result in
  the preview pane; `/port` listed real listeners with process/PID/cwd;
  `/git` listed clean and dirty repositories; `/proj` listed `~/dev`
  projects; `/cmd` loaded a manifest command; Settings exposes typography and
  provider order/aliases.
- v1.8.0 checks (the `/ask` and `/askh` providers were removed in 2.15.0; Ask
  is a window now): `/ask` listed only the selected endpoint's models with free
  options first, selecting a model persisted it, and a mock OpenAI-compatible
  endpoint answered `/ask hello openai` in 0.35 s. The Q&A row included model,
  provider, latency, and tokens; `/askh` found it with fuzzy search and preview.
  The no-key path showed the setup row, and Settings Ask displayed only
  “Key saved in the macOS Keychain” after saving. Real Zen free quota returned
  429 and the expired Go key returned 401; both were reported without a crash.
  `swift test`: 81 tests, 0 failures.
- v1.7.13 checks: after opening the clipboard browser and pressing `Esc`, the
  snapshot showed the empty app list at normal width with no preview pane or
  “No preview available” placeholder.
- v1.7.12 checks: a real kitty TUI probe received `0x16` (Ctrl+V) from Palette's
  image-paste path; the previous fixed 220 ms delay failed the same probe, and
  the new activation polling delivered every run. Clipboard search found a
  needle stored behind 5,001 newer entries, proving the old 5,000-entry scan cap
  is gone. `SecureVaultCache.ttl` is 30 days and the session round-trip still
  survives expiry tests. `swift test`: 51 tests, 0 failures.
- v1.7.11 checks: `actmon` ranked Activity Monitor first in the app list;
  `/clip qbf` matched “The quick brown fox jumps over the lazy dog” from the
  clipboard, and a file named `Quarterly-Budget-Final.xlsx` matched `qbf` and
  `qbfinal`; `drgn` found Dragon, while `dragon` did not surface Red Triangle;
  Bitwarden matching accepted `tst`, `exmpl`, and `rd` against the test login.
  `swift test`: 49 tests, 0 failures.
- v1.7.10 checks: app grid mode is gone; the empty query renders the same
  single-list layout as every provider, and legacy `app_grid` keys are ignored.
  `swift test`: 43 tests, 0 failures.
- v1.7.9 checks: image paste logged `target=kitty modifiers=262144` (Ctrl+V) and
  `target=TextEdit modifiers=1048576` (Cmd+V); a Finder-launched build logged
  `Accessibility trusted=true` after the stable-signature grant. Settings
  Advanced showed the provider list, diagnostics, Export Backup, and Open Crash
  Log. `swift test`: 42 tests, 0 failures.
- v1.7.8 checks: a Finder-launched Palette reported Accessibility “Not granted”
  until the stale cdhash entry was removed; the new build exposes that state in
  Settings instead of silently only copying. `/clip` typed manually opened the
  preview pane, and clearing the query removed it. Fresh configs default to
  `search_style = "pill"`. The app is signed with
  `designated => identifier "dev.myleshen.palette"` and verifies with
  `codesign --verify --deep --strict`.
- v1.7.7 checks: provider tabs used two rows with 8 pt vertical chip padding
  and a 10 pt strip padding, all 15 providers visible; pill cards were fully
  opaque, so terminal text behind the launcher no longer ghosted through the
  list. The grid kept its rounded selection cell, actions stayed compact, and
  Settings retained its record buttons and padding.
- v1.7.6 checks: on a white desktop, pill mode showed only the search capsule
  and content card with no duplicate dark plates or outer window shadow. Classic
  still used its normal panel shadow. The fix disables `NSPanel.hasShadow` in
  floating-card mode and caps the per-card shadow at a subtle 6–8 pt radius.
  All 15 provider tabs wrapped into two complete rows (`BW Passwords`, `BW
  Notes`, `BW URLs`, `BW TOTP`, `BW Users`, …) with no clipped edge; the grid
  used a rounded selection cell; actions and clipboard modes kept the same
  two-card shell.
- v1.7.5 checks: opening Settings, pressing **Record** for the launcher hotkey,
  and pressing `⌘Space` changed the field to `cmd+space`; the previous version
  left it as `opt+space`. Saving wrote `hotkey = "cmd+space"`, the log showed
  `Hotkey registered: cmd+space`, and pressing `⌘Space` with Palette running
  opened the panel. The recorder’s event tap stops on capture and on focus loss.
- v1.7.4 checks: enabling `search_style = "pill"` through the real Settings
  picker and pressing Save produced a standalone search capsule plus a separate
  rounded content card with a visible desktop gap and independent shadows. The
  Classic fallback remained a single vibrancy panel. Search, tab, result,
  action, and footer content all stayed inside the content card, and the
  install/version screenshot was taken from the installed app.
- v1.7.3 checks: with Settings open, the launcher hotkey read `opt+space`.
  Closing Settings, editing `config.toml` to `hotkey = "cmd+space"`, and
  choosing the menu-bar **Reload Configuration** item logged
  `Hotkey registered: cmd+space`; reopening Settings showed `cmd+space`. The new
  **Record** button was pressed, `⌃⌥K` was typed, and the field changed to
  `opt+ctrl+k`; Save wrote `hotkey = "opt+ctrl+k"`, the log showed it registered,
  and the physical shortcut opened the panel. The record buttons and recorder
  values were also confirmed through the accessibility tree.
- v1.7.2 checks: with `search_style = "pill"` on Aetheria Pink, the panel
  background was opaque (no ghosted terminal text), the placeholder rendered
  fully, the search field and active tab/result/action used consistent soft
  accent capsules, unselected rows stayed flat, and the trailing tab faded
  instead of being cut. The Actions overlay and Classic mode were also
  snapshotted; Classic kept its original flat layout with the corrected
  placeholder.
- v1.7.1 checks: the status menu contained Open Palette, Reload, Launcher
  Position, Refresh Bitwarden Cache, Settings, Advanced, and Quit — no
  Clipboard Paste Permissions item. A fresh Palette process with the same test
  profile and **no** `BW_PASSWORD` logged “Bitwarden restored the cached
  session” and listed `Test` immediately; the sealed session file was 186 bytes
  at `0600`. Settings exposed the Siri-style pill picker; with
  `search_style = "pill"`, the search field, tab rail, selected result, badge,
  and panel corners all rendered as the rounded pill treatment, while Classic
  kept the original layout. Legacy `search_position = "bottom"` parsed as
  Center.
- v1.7.0 checks: the empty query showed only apps plus pinned items, with the
  pinned Youtube Music web app first and the rest alphabetical; switching
  `app_sort` to `frequent` put Safari first after seeding nine launches; the
  clipboard action order showed **Paste** first and Enter pasted
  `SECOND PASTE CHECK 98765` into TextEdit; the Settings Advanced tab exposed
  config/providers/themes/log while the footer kept only Cancel/Save; the
  menu-bar icon rendered as the flower palette and **Refresh Bitwarden Cache**
  logged a refresh; `/neo` filtered out a `[` entry and a broken symlink.
- Bitwarden cache: first unlock fetched the list in 2.8 s and wrote a 1 KB
  encrypted file plus a 32-byte `0600` key; a fresh process with the same
  profile unlocked and rendered `Test` with **zero** new `bw list` calls.
  `strings` on the cache found no vault text.
- v1.6.0 checks: `/bw` showed **Unlock Bitwarden — myleshennihonjin@gmail.com**
  and the prompt read “Master password for …”; after unlocking through the real
  secure prompt, `/bw`, `/bwn`, and `/bwu` shared one session with no repeated
  password prompt. A saved web app opened as
  `Helium --app=https://music.youtube.com`, producing a standalone YouTube
  Music window with no tabs or address bar (web apps now use the browser's
  normal profile; Palette no longer passes `--user-data-dir` or creates a
  `WebApps` profile root).
  Pressing the saved shortcut `ctrl+alt+m` launched the identical app-mode
  command instead of Safari. The 1.6.0 build offered a segmented
  Top/Center/Bottom control; the Bottom option was removed in 1.7.1 because it
  inverted the layout, and old `bottom` configs now open in the center.
- v1.5.1 physical round on the installed app (screen unlocked):
  `⌥Space` opened the launcher and `⌥V` opened the clipboard browser with the
  wide preview (the kind filter chips of that release were removed in 2.19.0;
  the preview remains); `Esc` dismissed them. In Settings, clicking the
  launcher recorder and pressing `⌃⌥K` changed the field to `opt+ctrl+k`; Save
  rewrote `config.toml`, the app logged `Hotkey registered: opt+ctrl+k`, and the
  recorded shortcut opened the panel. Recording `⌥Space` again restored it.
  Choosing Google Chrome in the web-app browser picker and pressing Save showed
  “Google Chrome is not installed…” and left `web_app_browser = "Helium"`
  unchanged. Setting the position picker to Center placed the panel at
  `515,336` (680×480) on a 1710×1112 screen; restoring Top returned it to the
  top. Opening `/sys config` launched Neovide with the config file and no nvim
  launch error after the PATH fix. Enter-to-hidden latency measured 84–105 ms
  (was 423 ms with the window animation).
- v1.5 checks: the empty query showed the Apps tab first; `Tab` switched to
  `/calc` and `⇧Tab` returns; typing `finder` ranked the CoreServices Finder
  first with web-search rows below; the 1.5 build's `search_position =
  "bottom"` put the tab strip and search field under the results (removed in
  1.7.1); `/clip` showed pinned-first
  Text/Images/Files groups with All/Text/Images/Files chips (both since removed:
  `/clip` is one chronological list) highlighting the matching filter, and
  `/clip image` showed only the 1024×1024 image with its
  preview; Settings showed recorded `opt+space` / `opt+v` and the position
  picker.
- v1.3 parity checks: empty query is a list by default; `/neo ~/dev/` showed
  direct folders before deeper files; a lone `/` returned apps without Zellij
  create rows; `rust async runtime` offered Google/DuckDuckGo/GitHub/YouTube;
  `/theme` listed Gruvbox Dark/Light and Aetheria Pink, and selecting Aetheria
  Pink repainted the panel live; `/emoji dragon` returned Dragon/Dragon Face
  without loose matches; `/web figma.com` added an app with the real Figma
  favicon; Settings opened and saving wrote `config.toml` and reloaded.
- Bitwarden (test profile in `BITWARDENCLI_APPDATA_DIR`, credentials read from
  `BITWARDEN_TEST_USER_PASS`): the GUI app unlocked with `BW_PASSWORD` and
  listed `Test`; `/bwn` listed and copied `Test note` (“test note, success if
  you can read it”); `/bwu` copied the username `test`. A second, logged-out
  profile went through the in-app login row with `BW_EMAIL`/`BW_PASSWORD`,
  reached the vault, and left `bw status` authenticated as the test user. After
  copying a note, the pasteboard held it while the clipboard-history table had
  zero matching rows, proving vault values bypass history. The user’s normal
  vault profile was not modified, and no password is stored by Palette.
- Physical `⌥V` on the installed app opened the clipboard browser at `/clip`
  with the wide preview pane, grouped rows, and live text preview; `Esc`
  dismissed it and `⌥Space` still opened the normal launcher.
- Emoji: `/emoji` listed the full catalog with Apple names and Unicode group
  badges; `/emoji star` ranked Star first, followed by Starry Eyes, Star of
  David, and other literal matches.
- Clipboard browser (`⌥V` via the harness clipboard step): text, a 1360×928
  screenshot, and a two-file Finder selection were captured; the build of that
  era grouped them under Text/Images/Files (kind grouping was removed in
  2.19.0). Images
  rendered in the preview pane; a single
  `emoji-test.txt` entry rendered header, icon, 672 KB size, and a `bat` text
  preview; `/clip text` filtered to the text entry. Copy Files restored file
  URLs to the pasteboard (`«class furl»`).
- Homebrew (1.5.0): `brew upgrade --cask palette` moved 1.4.1 → 1.5.0, installed
  build 7 into `/Applications`, and used `postflight_steps` without the old
  `postflight` deprecation warning; `xattr` showed only `com.apple.provenance`
  (no quarantine). The
  The installed app launched, logged `Hotkey registered: opt+space` and
  `Clipboard hotkey registered: opt+v`, and the embedded `AppIcon.icns` rendered
  from the bundle.
- Web-app shortcuts: added an app with `ctrl+alt+f`; Palette registered the
  shortcut itself and it opened the URL in its standalone app window.
- Snapshots confirmed: app list and selection, calculator, `/neo` browse and
  freeform, `/neof`, `/zj`, `/bw` login/unlock, `/clip` text and image entries,
  `/sys`, `/theme`, external `/hello`, web search, favicon, Settings, and the
  web-app shortcut row.
- Not exercised in this environment: OS-level `⌘⏎` paste delivery (copy-only
  fallback is verified).
