# Palette

<p align="center"><img src="docs/logo.png" width="160" alt="Palette — flower-shaped paint palette logo"></p>

A keyboard-first launcher for macOS, built as a native app with a deliberately
extensible provider system. Press a hotkey, type, act. No window chrome, no
Dock icon, no script layer holding the core together.

```
⌥Space → /edit dotfiles → ⏎ opens the folder in your editor
```

## Status

v3.4.2 on the stable channel; no beta is currently published.
`main` carries 3.x: stable tags publish to the `palette` Homebrew cask and
prerelease tags to `palette@beta`. Prerelease tags may be pushed from any
branch that exists on `origin`, so an unmerged beta PR branch can be released
without merging to `main`; stable tags must be on `main` or the `release-2.x`
maintenance branch for 2.x patches and minor releases, which update the stable
cask. Prerelease builds may be published automatically without prior approval
so you can test them. Stable releases are never published or promoted without
Myleshen's explicit approval in that turn — not even for bug fixes. New
features and major rewrites always go through beta first, then stable only
after explicit approval; bug fixes may go straight to stable only after
explicit approval. Built for macOS 14+ (developed on macOS 27), Apple silicon. Not
sandboxed and not distributed through the App Store, by design: a launcher
needs to see your files and drive other apps.

## Specs

Behaviour is specified in [`openspec/specs/`](openspec/specs/) — one capability
per directory, each requirement a SHALL with WHEN/THEN scenarios. These specs,
not this README, are the behavioural source of truth; the guides below are
explanations that link back to them.

Every code change starts as an OpenSpec change in
[`openspec/changes/`](openspec/changes/), named for its behaviour
(`add-theme-deck`, `fix-revert-clobber`); a `release-<version>` change is only
for packaging and version work. Pure documentation edits are the only
exception.

```sh
make specs    # openspec validate --all --strict
```

Significant technical choices are recorded as ADRs in
[`openspec/decisions/`](openspec/decisions/), with
[`matrix.md`](openspec/decisions/matrix.md) mapping capabilities to code and
tests. A change is archived only after its behaviour is verified on the merged
tree; a release change stays open until its tag exists.

## Feature timeline

Where each headline feature landed. Every fix, and everything before 1.8, is in
[CHANGELOG.md](CHANGELOG.md); the full list of providers and triggers is in
[PROVIDERS.md](PROVIDERS.md).

| Feature | Version |
|---|---|
| LibreWolf theme extension staged for manual install via `about:addons`, with Settings → Theming prompt | 3.4.2 |
| File-tool plugin row actions restored; plugin invokes get a 120-second timeout for native file pickers | 3.4.1 |
| PDF Page Count tool; structure-preserving Remove Password and safer Compress PDF | 3.4.0 |
| Bundled PDF toolkit (`/pdf`), image tools (`/image`), archive (`/zip`), checksums (`/checksum`), duplicate finder (`/dupes`) and batch rename (`/rename`) command plugins; native file/folder picker host service; VS Code, Zed, IntelliJ, and LibreWolf theming integrations | 3.3.0 |
| Plugin command capability + `/utils`, native file search/ranking/ops, Calculator 2.0, clipboard history upgrades, snippet auto-expansion, selection actions, quicklinks/`palette://`, system/process/dictionary/contacts/calendar/reminders/menus/now-playing, browser tabs/history/bookmarks plugin, TCC/updates/signing/CI polish | 3.2.0 |
| Agent operations policy/approval/audit, app-surface CLI/MCP tools (snippets, bookmarks, web apps, cron, agent), plugin scaffolding/test harness, prerelease tags from pushed branches | 3.1.0 |
| Provider/plugin platform — JSON-RPC 2.0 plugins, capabilities, bundled Swift plugins, Settings → Plugins, `palette` CLI/socket/MCP | 3.0.0 |
| Scheduled scripts (`/cron`), Linkwarden (`/lw`, `/lwc`, `/lwt`), GitHub branches (`/ghb`), auto wallpaper, one Appearance setting, port preview/search | 2.25.0 |
| Glass recording UI, stale-while-revalidate caches, 1000-entry provider scale tests | 2.24.0 |
| Recording area selector and boundary, local live verification harness | 2.23.0 |
| Multi-display capture chooser | 2.22.0 |
| Faithful/Vivid wallpaper palettes, zsh theming, editable theming templates | 2.21.0 |
| Fanned theme cards (`⌘⌥G`), wallpaper cards and wallpaper palettes, generated configs in each app's real syntax, Starship prompt theming, theme-id fix | 2.20.0 |
| Cross-app theming (tokens + browser policy), 942 themes, non-tracking menus, annotator selection, trigger hiding | 2.19.0 |
| Pinned screenshots, on-device OCR, learned ranking, provider groups, update nudge | 2.18.0 |
| Custom hotkey binder — `[[binding]]` launches an app, runs a shell command, opens a provider trigger, or opens a URL | 2.16.0 |
| Ask web search on by default; installed-font dropdowns; onboarding shows the real capture keys and Skip applies Essentials | 2.16.0 |
| Ask chat window — multi-turn, streaming, saved chats, markdown (code, tables, images), optional web search | 2.15.0 |
| NVIDIA NIM endpoint — 16 free chat models beside OpenCode Go | 2.15.0 |
| GitHub providers — `ghr` repositories, `ghp` pull requests, `ghi` issues, `gha` Actions runs, `ghn` notifications | 2.15.0 |
| Provider rail — full-height list of every provider, replacing the chip strip | 2.15.0 |
| Settings rebuilt — 7 panes, auto-apply, ⌘F search, scoped resets | 2.15.0 |
| Theme contrast enforced — accent, selection, badge and muted pairs measured | 2.15.0 |
| `/proj` can clone a repository and create a new project | 2.15.0 |
| `/gh` works outside a git repository | 2.15.0 |
| Ask answer window (single question, single answer) | 2.14.0 |
| Web app shortcuts registered by Palette, in-app | 2.14.0 |
| Ask model list mirrors the live endpoint (31 models) | 2.14.0 |
| Answer sound, Dock bounce and dock badge; ⌘Q dismisses instead of quitting | 2.14.0 |
| Atlas — fuzzy `/atlas <query>` search, review badge clears on ack, bulk `/atlas review` | 2.14.0 |
| Default search allowlist — the `Plain queries` column in Settings → Providers | 2.13.0 |
| `app_mode` for `!` bangs — open a search in a web app | 2.13.0 |
| Ask reliability — 120 s timeout, empty replies fall back to the next model | 2.13.0 – 2.13.1 |
| Atlas provider over the local index | 2.12.0 |
| Adaptive preview layout (`preview_layout = "auto"`) | 2.12.0 |
| Providers table in Settings | 2.12.0 |
| Cheatsheets provider (`/cheat`) | 2.11.0 |
| `/ssh` inside the embedded terminal | 2.11.0 |
| `/shots` paste image action | 2.11.0 |
| Universal default search across chosen providers | 2.10.0 |
| End-to-end harness — `PALETTE_SCRIPT` with `dump=` and `assert=` | 2.10.0 |
| Siri Silver and Siri Graphite themes, Liquid Glass surfaces | 2.9.0 |
| Settings tabs with search, tiered search ranking | 2.8.0 |
| Bookmarks, `!` bangs, microphone picker | 2.7.0 |
| Annotator pointer tool | 2.6.0 |
| Universal capture shortcuts and the annotate window | 2.4.0 |
| Editor-agnostic paths, two-step onboarding | 2.3.0 |
| `/awake` with timers and clamshell mode | 2.2.0 |
| Scratchpad, embedded terminal, first-run setup | 2.0.0 |
| Clipboard transforms, typography overrides, `/port` | 1.9.0 |
| One-shot `/ask` answers and `/askh` history (later replaced by the chat window) | 1.8.0 |

## Requirements

| Tool | Why | Install |
|---|---|---|
| `zellij` | `/zj` sessions | `brew install zellij` |
| `kitty` | terminal used by `/zj` | `brew install --cask kitty` |
| `bw` | Bitwarden provider plugin | `brew install bitwarden-cli` |
| `gh` | `/gh`, `/ghr`, `/ghp`, `/ghi`, `/gha`, `/ghn` | `brew install gh` |
| `devx` | `/ghb`, `/proj` | `brew install Myleshen/tap/devx` |

`/edit` and `/editf` need no external tools: Palette indexes and ranks paths
natively. Other tools are only required by their own providers. Missing tools
are surfaced as an install row inside the launcher; nothing is installed
silently.

## Build and install

```sh
make            # build a release app bundle at build/Palette.app
make install    # copy it to ~/Applications
make run        # build and launch the bundle in build/
make test       # run the test suite
```

The default local build (`make app`) is ad-hoc signed. macOS may ask for
Accessibility permission again after a rebuild; that is expected without a
Developer ID certificate. Because there is no signing identity to anchor to,
TCC grants are keyed only to the bundle identifier: any app built with the same
identifier can inherit a grant you gave Palette, and the app runs without the
hardened runtime or library validation. Only run builds you made or downloaded
from the release page. Release CI keeps that ad-hoc fallback unless the opt-in
Developer ID secrets are configured (see **Optional Developer ID signing and
notarization** under Publishing a release below).

### Homebrew

Palette ships through a public tap with two casks: `palette` (stable) and
`palette@beta` (prereleases, including unmerged beta PR branches). Both install the same `Palette.app`
and share its data, so install one or the other; the casks conflict. Homebrew
treats third-party taps as untrusted, so the first install may ask you to
approve it:

```sh
brew trust --tap Myleshen/tap
brew install --cask Myleshen/tap/palette        # stable
brew install --cask Myleshen/tap/palette@beta   # beta
```

To switch from stable to beta (or back), uninstall the current cask first:

```sh
brew uninstall --cask palette
brew install --cask Myleshen/tap/palette@beta

brew uninstall --cask palette@beta
brew install --cask Myleshen/tap/palette
```

Settings → General → **Updates** also has a **Release channel** picker. When
the selected channel has a target on the other channel, Palette offers **Switch
to Beta** or **Switch to Stable** and runs the same uninstall-then-install
Homebrew command in a detached background script. Because the casks quit
Palette on uninstall, Palette may disappear while Homebrew runs; the script
finishes the install and reopens Palette when Homebrew exits successfully.
No `--zap` is used, so your data stays. A failure posts a notification naming
the log at `~/.local/state/palette/update.log`.

The cask downloads the latest GitHub release for its channel, installs
`Palette.app` into `/Applications`, and clears the quarantine flag because the
app is ad-hoc signed rather than notarized. No Apple Developer subscription or
App Store listing is involved. Manual zip downloads may need System Settings >
Privacy & Security > Open Anyway. The installed bundle also carries the
`palette` helper at `/Applications/Palette.app/Contents/Helpers/palette` and
bundled agent skills (`palette` and `palette-plugin`); run its
`skills install palette palette-plugin` command to copy them into
`~/.agents/skills`.

Upgrade the installed channel with:

```sh
brew upgrade --cask palette        # stable
brew upgrade --cask palette@beta   # beta
```

Palette asks GitHub every 12 hours whether a newer release exists on the selected
channel. The channel follows the installed build (prerelease builds use Beta,
stable builds use Stable) until you pick one in Settings → General → **Updates**
→ **Release channel**, or set `[updates] channel = "stable"` / `"beta"`.
Stable checks the latest stable release and never offers prereleases; Beta
checks the releases list for the highest version, including newer prereleases
and a newer stable release.

When there is one, the menu bar offers **Palette <version> available — Update…**
plus **Dismiss Update Notice**. Dismissing hides those menu rows for that
version across relaunches (a newer version brings the notice back); Settings →
General → **Updates** always keeps the explicit **Update** / **Switch** button.
The menu action runs `brew update && brew upgrade --cask palette` (or
`palette@beta` on a
beta build) in the same detached background script. If the target is on the
other channel, the menu and Settings offer **Switch to Beta** / **Switch to
Stable** instead, running `brew uninstall --cask <installed> && brew install
--cask Myleshen/tap/<target>` in that script. Palette may quit when Homebrew
uninstalls the cask; the script finishes and reopens Palette, or posts a
failure notification naming `~/.local/state/palette/update.log`. Palette never
installs anything itself. Turn the check off in Settings → General → **Updates**
(or `[updates] automatic = false`).

To publish a new version: bump `CFBundleShortVersionString` and
`CFBundleVersion` in `Resources/Info.plist`, add a `CHANGELOG.md` entry, merge
the PR, then push a `v<version>` tag. Tagging is the release: CI runs the tests,
builds the zip, publishes it with the CHANGELOG entry as the notes, and updates
the cask in `Myleshen/homebrew-tap`. A prerelease tag may be published
automatically without prior approval so you can test it. A stable tag, or
promoting a prerelease to stable, requires Myleshen's explicit approval in that
turn — never publish or promote stable without it, even for a bug fix. New
features and major rewrites always go through beta first, then stable only
after explicit approval; bug fixes may go straight to stable only after
explicit approval. A SemVer prerelease (for example
`3.0.0-beta.1`; build metadata like `+build.1` does not make a prerelease)
publishes a GitHub prerelease and updates `palette@beta`; a stable version
updates `palette` and, on `main`, also moves an older `palette@beta` cask to the
stable version. Both casks declare the conflict in both directions, an older
track is marked `--latest=false` and never downgrades the stable cask, and the
release job fails fast if `TAP_DEPLOY_KEY` is missing. Stable tags must be on
`main` (3.x) or `release-2.x` (2.x patches and minor releases); prerelease tags
may be pushed from any branch that exists on `origin`, so an unmerged beta PR
branch can be tagged and released without merging. Prereleases record track
`beta`, update only `palette@beta` and are never marked latest. See
`CONTRIBUTING.md` and `packaging/homebrew/README.md`.

### Optional Developer ID signing and notarization

Ad-hoc signing stays the default when the secrets below are absent. To publish
a Developer ID signed, hardened-runtime, notarized and stapled build, add all
five of these repository (or `release` environment) secrets:

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE_P12` | base64 of a `.p12` holding your **Developer ID Application** certificate and its private key (`base64 -i cert.p12`) |
| `MACOS_CERTIFICATE_PASSWORD` | password for that `.p12` |
| `APPLE_ID` | Apple ID of the developer account |
| `APPLE_APP_SPECIFIC_PASSWORD` | app-specific password for `notarytool` |
| `APPLE_TEAM_ID` | 10-character team ID |

Setting some but not all five fails the release early with an
`Incomplete signing secrets` error; setting none keeps the ad-hoc fallback.
With all five, the workflow imports the certificate into a temporary keychain,
finds the `Developer ID Application` identity, builds with
`CODESIGN_IDENTITY=… make app` (hardened runtime, secure timestamp,
`Resources/Palette.entitlements`, nested helper and plugin executables signed
bottom-up without `--deep`), submits `Palette.app` to
`xcrun notarytool submit … --wait`, runs `xcrun stapler staple` and
`xcrun stapler validate`, checks `codesign --verify --strict` and
`spctl --assess --type execute`, and deletes the keychain. The post-release
smoke job runs `spctl` and `xcrun stapler validate` as well whenever the
downloaded app carries a Developer ID authority.

For a local signed build, export `CODESIGN_IDENTITY="Developer ID Application: …"`
before `make app`, then run `Scripts/verify-signing.sh build/Palette.app`.
Once the first notarized release ships, update the Homebrew cask `postflight`
and caveats in the tap (and `packaging/homebrew/` here) so they stop clearing
the quarantine flag and describing the app as ad-hoc; that manual follow-up is
intentionally not automatic. `TAP_DEPLOY_KEY` is still required in both modes.
See `openspec/decisions/0013-opt-in-developer-id-signing.md`.

### Release integrity

Releases are published as a draft first, carry GitHub build provenance, and
include a `SHA256SUMS` asset; a post-release job downloads them back and checks
the checksum, verifies provenance with `gh attestation verify`, verifies the
deep code signature and confirms the app version matches the tag. When the
optional Developer ID secrets are configured, the app in that zip is also
notarized and stapled and the job checks its notarization ticket with
`spctl` and `xcrun stapler validate`. To verify a
download yourself, grab the zip and `SHA256SUMS` from the release page, then
run:

```sh
gh attestation verify Palette-<version>.zip --repo Myleshen/palette
shasum -a 256 -c SHA256SUMS
```

## Uninstall

A plain uninstall removes the app and its login item. Palette's data lives
outside the bundle, like most Mac apps, so ask Homebrew to zap it too when you
want a clean slate:

```sh
brew uninstall --cask --zap palette   # or palette@beta
```

That removes `~/.config/palette` (settings, providers, themes),
`~/.local/state/palette` (clipboard history, database, logs),
`~/Library/Caches/Palette` (Bitwarden session, favicons, web-app icons), the
preferences plist and saved window state.

macOS keeps the privacy grants separately from the app, so finish the reset with:

```sh
tccutil reset Accessibility dev.myleshen.palette
tccutil reset ScreenCapture dev.myleshen.palette
```

`tccutil` is the only way to clear them; Homebrew casks cannot run commands on
uninstall. If it reports `No such bundle identifier`, the grants are already
gone. Dragging the app to the Trash removes neither the data nor the grants.

## First run

1. Launch Palette. It lives in the menu bar.
2. Press `⌥Space`.
3. Run a command that pastes (for example a clipboard entry and `⌘⏎`) and grant
   Accessibility when prompted. Copy-only actions work without it.

On first launch, onboarding shows the launcher and clipboard shortcuts and the
four capture keys Palette will take: `⌘⇧3` full screen, `⌘⇧4` region, `⌘⇧6`
window, and `⌘⇧5` recording. These replace macOS's own screenshot shortcuts
while Palette runs. Step 2 picks a starting provider set — Essentials,
Developer, or Everything. **Skip setup** applies Essentials as well, so
declining setup never leaves every provider in the rail.

Missing-tool and home-indexing prompts are sheets on the launcher panel (or
wait in Settings → Providers), never a launch-blocking dialog: the first
search answers immediately whether or not a prompt is open. Login-item and
database housekeeping run after the first search, off the launch path.

Configuration lives in `~/.config/palette`:

```
~/.config/palette/
  config.toml
  bookmarks.toml            # /bookmark entries, seeded with an example
  quicklinks.toml           # /ql URL templates with arguments, seeded with an example
  providers/                # legacy command provider.toml providers (optional)
  plugins/                  # user plugins override bundled ones by id
  themes/                   # optional user themes
```

The bundled `/edit` and `/editf` providers are first-party plugins (`neo` and
`neof`) shipped inside the app under `Resources/Plugins`; nothing is seeded
into `providers/`. On first run Palette writes a commented `config.toml`.

State (history, clipboard, frecency, cron run history, and plugin grants and
encrypted secrets in `plugins.db` with its `plugins.db.key`) lives in
`~/.local/state/palette` (or `$XDG_STATE_HOME/palette`). While Palette runs, its
CLI socket is `palette.sock` in that directory (0600, directory 0700). Caches
live in `~/Library/Caches/Palette`.

## Using it

| Key | Action |
|---|---|
| `⌥Space` | show / hide |
| `⌥V` | clipboard browser with live preview |
| `⌘⌥T` | embedded terminal |
| `⌘⌥G` | theme cards gallery (Colors) |
| `⌘⌥W` | theme cards gallery (Wallpapers) |
| `⌘⌥S` | scratchpad list |
| `⌘⌥A` | Ask |
| `↑` `↓` | move selection (or the focused rail/strip row) |
| `⏎` | primary action |
| `⌘⏎` | secondary action (usually paste, or reveal for paths) |
| `⌘K` | action list for the selection |
| `⌘1`…`⌘9` | open the nth result |
| `Tab` / `⇧Tab` | move focus search → list → rail → group strip; never changes the provider |
| `Esc` | leave the rail/strip/list, then clear the query, then dismiss |
| `⌘,` | open Settings |
| `⌘R` | reload config, themes, and providers after manual file edits |

Application rows expose Open, Show in Finder, Copy Bundle ID, and Copy Path in
`⌘K`; files and folders expose their own open/reveal/copy actions plus Rename…,
Duplicate, Move to…, Copy to…, and Move to Trash… in `⌘K`. Space toggles
selectable file rows and a selected-items row offers batch Copy Paths, Move to…,
Copy to…, and Move to Trash…; existing file and folder rows can be dragged out
to Finder or another app.

### Provider rail

A full-height rail sits on the left of the search field and cards. **Everything**
is pinned at the top and is the plain-query scope; **Apps** opens the app list.
Below them is one row per provider group and one per ungrouped provider. A group
(Bitwarden, GitHub, Linkwarden) opens its first member and shows a secondary strip of its
children above the list; the strip also appears in the top-bar layout. Clicking a
row opens that provider with an empty query. The rail is always 220 pt wide and
never collapses; it scrolls a whole row at a time instead. Prefixes work with or
without the rail.

The launcher has four focus zones: **search**, **list**, **rail**, and the group
**strip**. `Tab` walks search → list → rail → strip and wraps; `⇧Tab` reverses.
`Tab` never switches the provider — use the rail, the strip, `⌘1`…`⌘9`, or a
prefix for that. Arrow keys move the list selection, the rail row, or the group
child depending on the focused zone; `⏎` acts on the list selection unless the
rail or strip is focused, where it confirms the provider and moves to the list.
`Esc` returns to search first, then clears the query, then dismisses. One focus
ring marks the active zone, and only the selected provider/chip is painted with
the accent.

### Prefixes

A prefix routes the query to one provider. The shared prefix character is
configurable (`provider_prefix`, default `/`), and each provider declares a bare
trigger word:

| Prefix | Provider |
|---|---|
| `/edit <query>` | files and folders, opened in the configured editor |
| `/editf <query>` | folders only, opened in the configured editor |
| `/zj <query>` | zellij sessions; `⏎` attaches or creates in kitty |
| `/bw <query>` | Bitwarden passwords |
| `/bwu <query>` | Bitwarden usernames |
| `/bwt <query>` | Bitwarden TOTP codes |
| `/bwn <query>` | Bitwarden notes |
| `/bwo <query>` | Bitwarden URLs |
| `/lw <query>` | Linkwarden bookmarks; add, edit, move, pin, archive, delete |
| `/lwc <query>` | Linkwarden collections; search by name, rename, edit, delete |
| `/lwt <query>` | Linkwarden tags; search by name, create, rename, delete |
| `/clip <query>` | clipboard history, text/images/files |
| `/ocr <query>` | on-device text and QR/barcode reading of a clipboard image or screenshot |
| `/port <query>` | listening TCP ports, with process and PID |
| `/cmd <query>` | commands from `~/.config/palette/commands.toml` |
| `/proj <query>` | devx projects and worktrees; clone a repository, create a project |
| `/git <query>` | repositories with managed Git actions and panel output |
| `/term` | embedded terminal shell |
| `/scratch` | scratch notes and the editor |
| `/awake` | keep the Mac awake; timed or clamshell mode |
| `/recent` | recently used projects and files |
| `/snip <query>` | snippets with placeholder expansion |
| `/web <query>` | saved web apps; type a domain to add one |
| `/cron [query]` | scheduled scripts from `cron.toml`: list/filter, `add`, run now, view output, enable/disable, delete |
| `/bookmark <query>` | bookmarks from `bookmarks.toml`, opened as normal browser windows |
| `/tabs <query>` | open tabs from running Safari, Chrome, Chromium, Brave, Edge, Arc and Helium windows, plus Firefox, Zen, LibreWolf, Waterfox and Floorp sessions |
| `/history <query>` | recent browser history from Chromium-family, Safari and Firefox-family profiles, newest first |
| `/books <query>`, `/bmarks <query>` | browser bookmarks from Chromium-family, Safari and Firefox-family profiles, including folder paths |
| `/ql <keyword> <arguments>` | quicklinks from `quicklinks.toml`, opened as normal browser windows |
| `/selection` | actions for the last captured text or Finder selection |
| `/emoji <query>` | emoji picker; recently and frequently used emoji rank first |
| `/sys <query>` | lock, sleep, log out, screen saver, volume, mute, dark/light mode, Wi-Fi, eject volumes, empty trash, reload, quit |
| `/ps <query>` | running processes by name, PID or arguments; confirmed SIGTERM/SIGKILL |
| `/dict <word>` | system dictionary definition, copied with Enter |
| `/now` | current Music or Spotify track; play/pause, next, previous |
| `/contact <query>` | contacts by name, email or phone; email or copy details |
| `/cal <query>` | upcoming calendar events for the next 14 days |
| `/rem <query>` | incomplete reminders, soonest due first |
| `/menu <query>` | frontmost app's menu bar commands via Accessibility |
| `/theme <query>` | switch themes live |
| `/calc <expr>` | calculator: arithmetic, units, currency, time zones, dates, bases, CSS and colour (also works unprefixed) |
| `/timer <duration>` | countdown timer: `25m`, `1h30m`, `1:30`, or stop |
| `/shot` | screenshot the screen, a region, or a window |
| `/shots` | browse screenshots and recordings from the capture directory |
| `/cheat <query>` | cheatsheets (PDF, HTML, Markdown, text, images) from your configured folders |
| `/rec` | start or stop a screen recording |
| `/color` | pick a colour and copy its hex |
| `/win <query>` | switch to any open window |
| `/stats` | disk, memory, load, battery, uptime |
| `/ssh <query>` | hosts from `~/.ssh/config` |
| `/docker <query>` | containers: start, stop, restart, logs |
| `/gh <query>` | current repo, explicit `owner/repo`, or your open PRs |
| `/ghr <query>` | your repositories; open, clone, copy slug |
| `/ghp <query>` | pull requests you authored or that await your review |
| `/ghi <query>` | issues assigned to you |
| `/gha <query>` | workflow runs for the current repo or `owner/repo` |
| `/ghn <query>` | your GitHub notification inbox |
| `/ghb [project] [filter]` | local and cached origin branches for the current repo or a devx project: checkout, fetch origin, create devx worktree, copy branch name, open on GitHub |
| `/atlas <query>` | atlas artifacts and docs, inbox first |

A trailing slash browses a directory breadth-first: `/edit ~/dev/` shows the
direct children of `~/dev` first, then the next level.

Each capability also has a kernel-owned generic trigger: `/pw` routes to the
selected `passwords` implementation, `/code` to `codehost`, `/clip` to
`clipboard`, `/apps` to `appindex`, `/files` to `files`, `/snip` to `snippets`,
`/cap` to `capture`, and `/theme` to `theme`. Pick the implementation in
Settings → Plugins or with `[capabilities]` in `config.toml`; plugin-specific
triggers keep working alongside the generic trigger. `/clip` (clipboard) and
`/apps` (app index) stay kernel providers, as do `/shots` and `/ocr`; `/shot`
and `/rec` are bundled capture plugins whose UI and permissions stay in the
kernel.

Some utility providers ask macOS for privacy access the first time you use
them: `/contact` needs Contacts, `/cal` needs Calendars, `/rem` needs
Reminders, `/menu` needs Accessibility, `/tabs` needs Automation for each
running browser it reads through AppleScript (Safari, Chrome, Chromium, Brave,
Edge, Arc, Helium). Firefox-family tabs (Firefox, Zen, LibreWolf, Waterfox,
Floorp) are read from the `sessionstore` files instead, with no Automation
prompt. `/history` plus `/books` / `/bmarks` read browser profile files directly
— Safari's `History.db` and `Bookmarks.plist`, and Firefox-family
`places.sqlite` databases, need Full Disk Access for Palette if macOS blocks
access.
`/now` plus the `/sys` volume, appearance and log-out commands send Apple
events to Music, Spotify or System Events. Palette asks only when the command
runs; a denied permission shows a row saying where to allow it in System
Settings → Privacy & Security. Browser profiles are opened read-only (a locked
History or `places.sqlite` database is copied to a temporary file) and nothing
is read from a browser until `/tabs`, `/history` or `/books` is invoked.
Bluetooth toggling is not included because macOS has no built-in command-line
switch for it.

Unprefixed queries search apps (always) plus exactly the providers listed in
`[providers] global` (default `calc`, `search`, `web`, `win`, `zj`,
`bookmark`, `pins`, `system`, `timer`, `awake`, `cheat`). Settings → Providers →
**Plain queries** edits that allowlist, so you can add a provider or drop one — for
example remove `calc`. `/trigger` still targets one provider. `= 2+2` and bare
arithmetic also work while `calc` is on the list.

### Calculator

`/calc` (or a leading `=` in a plain query) forces the calculator. Plain
queries are only answered when they look like math: dates (`2026-05-20`,
`20/05/2026`), resolutions and ratios (`1920x1080`, `16:9`), phone numbers and
version numbers are left for other providers.

| Query | Answer |
|---|---|
| `2(3+4)`, `2pi`, `2^10`, `5!`, `1½`, `1,000,000 + 1` | implicit multiplication, factorial (up to `170!`), vulgar fractions, digit grouping |
| `100 + 10%`, `20% of 150`, `200*10%` | relative percent; standalone `50%` is `0.5` |
| `round(3.14159, 2)`, `log2(8)`, `exp(1)`, `sqrt(9)`, `cbrt(27)` | functions (`sin`, `cos`, `tan`, `ln`, `log`, `abs`, `floor`, `ceil`, `min`, `max`, `pow` also work) |
| `10 km to miles`, `100 f to c`, `2 gb to mb`, `60 mph to km/h` | length, mass, temperature, speed, volume, data, angle and pressure units |
| `10 usd to eur`, `50 EUR -> JPY` | live rates: ECB via Frankfurter, falling back to open.er-api.com; no result is guessed if both fail |
| `time in tokyo`, `10am est to pst`, `3pm london to tokyo` | city/IANA clocks and timezone conversion; the subtitle names the exact zones used |
| `days until 2026-12-25`, `2026-12-25 - 2026-01-01`, `today + 30 days` | date math |
| `0xff`, `0b1010`, `0o17`, `255 to hex`, `255 in binary`, `hex(255)` | bases |
| `16px to rem`, `1.5rem to px` | CSS sizing at a 16px root |
| `#000 on #fff`, `#5b7cfa to rgb`, `rgb(0, 0, 0) to hex` | WCAG contrast and colour formats |

Paste/copy actions copy the displayed result. Currency rates are cached in
memory for an hour; `to`, `in`, `as` and `->` are interchangeable separators.

### Search matching

Matching is fzf-style, not exact-substring. Type the letters you remember and
Palette scores runs, word boundaries, and gaps: `actmon` finds **Activity
Monitor**, `vsc` finds **Visual Studio Code**, `qbf` finds **The quick brown
fox**, `tst` finds a Bitwarden login named **Test**, and `drgn` finds **Dragon**.
This applies to apps, clipboard text and file names, web apps, providers,
themes, and Bitwarden vault fields. Clipboard search scans the whole configured
history instead of only doing a SQL prefix match, so non-contiguous searches
work there too. `/edit` and `/editf` rank in-process with the same fuzzy
matcher: every query term must match the file name or path, file-name matches
outrank directory-only matches, shallower paths break ties, and files you open
get a small log-frequency + recency boost (persisted under the cache dir).

Ranking also learns: when a short plain query reliably leads you to one row,
that row is boosted as a tie-breaker on later queries (never over a clearly
better text match), so `chr` can open the Chrome you actually choose. The query
is stored only as a hash, and Settings → Search → **Learning** has the toggle
and a **Forget** button.

The empty-query screen is deliberately the **app list**: apps in alphabetical
order (or most-used), with pinned apps and pinned web apps at the top. Unpinned
web apps, running sessions, and search suggestions stay out of that screen until
you type or pick their tab.

### Web search

Type any query that is not a file or app and Palette offers one row per
configured engine (Google, DuckDuckGo, GitHub, YouTube by default). `⏎` opens
the result in your default browser. Engines are ordinary config rows in
`[web_search]`; add or remove them in Settings or `config.toml`.

Give an engine a keyword and `!keyword query` searches it directly, in its own
browser when one is set: `!gh palette launcher`. A bang opens a normal browser
window, unless the engine has **Open in web app** on, which sends that search to
the web-app browser (SSB) instead; that needs a Chromium-based web-app browser,
set per engine or under **Web apps**. Type `!` on its own to list every engine
that has a keyword. Settings → Search edits each engine as a row: Name ·
`!keyword` · Search URL · Browser · Open in web app.

### Ask

`⌘⌥A` opens the Ask chat window (also **Palette → Ask…**). The launcher has no
Ask tab and no `/ask` provider; the window is the only surface. Ask is chat
only: a multi-turn transcript where each turn sends the conversation so far,
with no tools, shell, or file access.

`⏎` sends and `⇧⏎` adds a line. Each turn sends the conversation to an
OpenAI-compatible endpoint. Answers stream in and render markdown (headings,
lists, tables, fenced code with a Copy button, links, and https images). Stop
cancels; closing the window or pressing `⌘⌥A` again does not — the answer keeps
streaming, is saved, and badges the Dock until you reopen the window. If Palette
is in the background when it completes you also get a Notification Center banner
and the answer sound (permission is requested the first time it posts).

Supported endpoints:

- **OpenCode Go** (`https://opencode.ai/inference/go/openai/v1`) — every
  OpenAI-compatible Go chat model, free models first, paid models cheapest
  output first. A Go key is required.
- **NVIDIA** (`https://integrate.api.nvidia.com/v1`) — a curated set of NIM
  chat models on the free tier, all marked `FREE`. An NVIDIA key is required.
  Keys come from `NVIDIA_API_KEY` or the encrypted local key file.

The model picker groups models by endpoint. Fallback only tries endpoints that
have a key: free models first, then the cheapest paid OpenCode Go models.

Chats are saved in Palette's SQLite database, not `config.toml`. The sidebar
lists them newest first with the title (first question, cut at about 48
characters), model, and age; a search field appears once there are more than
five. Opening a chat restores the transcript, sources, and
model, with the composer ready for another turn. New chat is `⌘N`; delete a chat
from its hover button or context menu (with confirmation). The legacy
`ask_history` table is still written, but the window's saved chats are the
history surface.

The composer's globe enables one web lookup for the turn (default in
**Settings → Ask → Search the web once per turn**, on by default). Turning the
globe off skips the search for that turn; a message that contains an `https://`
link still fetches that page. A
search runs once on DuckDuckGo HTML, reads up to four result pages in parallel,
and sends the text to the model as an untrusted source note. The answer shows a
numbered **Sources** list (click opens the browser), and the sources are saved
with the chat. If search or a page fetch fails, the answer continues and shows
`Search unavailable`. Web fetches and markdown images only contact public
`https` addresses (loopback, private, local and legacy numeric hosts are
refused); markdown images are downsampled into a bounded cache.

API keys are stored in an encrypted user-only file under Palette's config
directory, not in `config.toml`. A key is visible in the Settings field only
before you save it; afterward Palette shows that a key exists and never displays
the value again. Keys are never written to `config.toml`, logs, or history.
`OPENCODE_GO_API_KEY` and `NVIDIA_API_KEY` are also accepted as environment
fallbacks.

### Settings

`⌘,` (or the menu-bar icon) opens a native Settings window with twenty-three
panes in five sidebar groups. Basics holds **General**, **Launcher**,
**Appearance**, and **Shortcuts**; Features holds **Search**, **Ask**,
**Linkwarden**, **Embedded Terminal**, **Bookmarks**, **Cheatsheets**,
**Web Apps**, **Screenshots**, **After a capture**, **Recordings**,
**Captures**, and **Scheduled scripts**; Theming holds **Theming** (Palette
theme, cross-app targets and browsers); Advanced holds **Provider Files**,
**Config Files**, and **Diagnostics**; System holds **About**, **Providers**,
and **Plugins**. General holds startup, permissions, power, notifications, the
editor/terminal apps used by providers, clipboard history, and the command
prefix; Launcher holds where the panel opens, the search placeholder, app order,
and the panel size; Appearance holds typography and glass; Theming holds the
Palette theme, cross-app targets and the browser policy; Shortcuts holds every
global shortcut, including capture, recording, and your own **Custom hotkeys**. **Search** holds the web-results toggle and one card per engine
(Name · Search URL · `!keyword` · Browser · Open in web app). **Ask** selects the
endpoint and model, saves a local API key, toggles fallback, answer
notifications (sound, Notification Center banner, Dock badge) and the per-turn
web search, and controls how many Q&A rows and how many days of history are
kept. **Linkwarden** stores the server URL and the API token. **Scheduled
scripts** edits `cron.toml` with shell discovery and validation. **Providers**
is one table with a row per provider — enable, the **Plain queries** checkbox,
name, trigger, aliases, and order in the same row. **Plugins** lists each
capability's effective implementation with a picker, each installed plugin with
its live status, an Enabled toggle, each declared permission with its current
state, Allow/Reset buttons only when there is something to change, and
diagnostics, an **Open plugins folder** button, and lifecycle diagnostics;
choices write `[capabilities]` and `[plugins] disabled` and reload without
restarting. The
Advanced panes open the provider and config files, export a backup, and list
startup diagnostics, separate from the provider table.
Hotkeys are recorded by pressing them, not typed. The recorder uses a short-lived
session event tap, so macOS-reserved combinations such as `⌘Space` are captured
instead of being swallowed by the system; it stops as soon as Settings loses
focus. Accessibility permission is needed for reserved-key capture. Shortcuts
are checked as you set them: an invalid or duplicate value shows an inline error,
the footer counts it, and the file keeps the last valid value. A browser that is
not installed is not written. Changes apply immediately — there is no Save or Cancel;
the footer reports **Saved** or the failure, and **Reset `<pane>`…** restores that
pane's defaults. `⌘F` searches panes and sections. Editing files by hand still
works, then press `⌘R`.

### Custom hotkeys

The built-in shortcuts stay as they are; a `[[binding]]` row adds a general
binder that maps one global key to an app, a shell command, a provider trigger,
a URL, or the actions for the current selection. Add rows in Settings →
**Shortcuts → Custom hotkeys**, or write them directly. An array of tables
means keys with `+` need no quoting:

```toml
[[binding]]
keys = "ctrl+alt+g"
action = "launch"      # launch | command | provider | url | selection
value = "Ghostty"
```

- `launch` opens an app by name, a path, or a URL.
- `command` runs the value in `/bin/zsh -lc` with no terminal window; failures
  are written to the app log.
- `provider` opens the panel with that trigger, e.g. `value = "calc"`.
- `url` opens the address in your default browser.
- `selection` opens actions for the frontmost app's selected text or Finder's
  selected files. It reads the selection itself, so no `value` is needed:

```toml
[[binding]]
keys = "ctrl+alt+s"
action = "selection"
```

Bindings use their own key range and do not replace the launcher, capture, or
web-app shortcuts. An invalid key, a repeated key, or one already taken by a
built-in shortcut shows an inline error in Settings, is skipped at runtime with
a log warning, and never takes the app down.

### Search position

`search_position = "top" | "center"` controls where the panel opens. `center`
keeps the top-first layout but opens the panel in the middle of the screen.
The older `bottom` value is accepted for compatibility and now maps to
`center`.

The launcher is always the same pill layout: a floating search capsule above a
provider rail and a content card. There is no alternate classic layout.

### Preview layout

`preview_layout = "auto"` is the default: the preview sits beside the list when
the fixed frame is wide enough and below it on portrait frames.
`beside` and `below` remain explicit overrides. The pane takes room from the
list card; it never resizes the window. The launcher opens at one fixed frame
per display — 60% of each screen axis, or the absolute caps when those are
smaller — and does not grow or shrink with result count, preview, provider bar
or mode. The embedded terminal opens at 90% of that width and 85% of its
height, centred; the scratchpad keeps the full launcher frame.

### Pinned items

`⌘K` on any result includes **Pin to Palette**; every pinned row also offers
**Unpin from Palette**. Pinned apps and pinned web apps rise to the top of the
default app screen and global search. Pins are stored in Palette’s SQLite state.

### Clipboard

`⌥V` opens a wide clipboard browser with a live preview pane; `/clip` opens the
same history in the normal window. Copied text, images, and Finder file
selections share one list, newest first, and typing is ordinary search text.

- `⏎` on any clipboard row **pastes immediately** into the app you came from,
  after which the clipboard browser closes. With Accessibility granted this is
  a real ⌘V; otherwise Palette copies the entry and opens the permission prompt.
- Text rows preview in full; long entries can be copied in full or pasted.
  **Paste as Plain Text** writes only plain text before pasting, so rich
  formatting on the clipboard never reaches the target.
- After a successful paste Palette restores whatever was on the clipboard
  before, provided you have not copied something else in the meantime. Toggle
  this with `restore_after_paste` or Settings → General → **Restore clipboard
  after paste**.
- Images store a thumbnail and dimensions, with Copy/Paste Image.
- Files keep their paths, icon, size, and a `bat` render for text files, with
  Copy/Paste Files and Reveal in Finder.
- `/clip` searches text, image labels, file names and tags. Narrow the list with
  `kind:image`, `kind:text`, `kind:files`, `tag:work`, `pin:true` or
  `is:pinned`; every other word stays ordinary fuzzy search text.
- **Add Keywords…** / **Edit Keywords…** (`⌘K`) attaches comma-separated tags
  such as `work, email` to any entry. Tags show as `#work #email` under the row
  and match both plain search and `tag:` filters.

Pinned entries keep their badge and rank higher in search, while the list
itself stays chronological. `⌘K` toggles **Pin** and **Delete** for every kind.
Pinned entries, keywords and the newest timestamp survive when the same content
is copied again. The unpinned caps default to 5,000 text entries, 50 images and
20 file selections, configurable in Settings; images are stored as PNG and
files as paths in Palette’s SQLite state with owner-only permissions (database
0600, clipboard folders 0700). Anything marked concealed, transient or
auto-generated by another app, or carrying 1Password’s marker, is never
recorded. By default Palette also ignores copies from 1Password, Bitwarden
desktop, Apple Passwords and Keychain Access; change the list with
`[clipboard] ignored_apps` in `config.toml` or Settings → General → **Ignored
clipboard apps**.

Secrets Palette copies itself clear after `clear_after_ms` (30 seconds by
default). For everything else, `auto_clear_seconds` (0 disables) clears the
clipboard that many seconds after a Palette write or paste, provided the
clipboard still holds what Palette put there; restoring the previous clipboard
takes precedence when both are on.

Values copied from Bitwarden are always written as concealed and clear after 30
seconds, so they never enter Palette’s clipboard history.

The vault listing and the CLI session key are sealed with AES-GCM under
`~/Library/Caches/Palette/Bitwarden` for thirty days, scoped to the active CLI
profile. Restarting Palette inside that window does not ask for the master
password again; **Refresh Bitwarden Cache** forces a fresh read without logging
you out. The master password itself is never stored.

### Screenshots and recordings

`/shot` captures the screen, a region, or a window; `/rec` starts and stops a
recording. Both are bundled capture plugins, while the capture UI, Screen
Recording permission, display chooser, annotator, recording options/control bar
and OCR stay in the kernel. They use the system capture engine and land in the
configured capture directory. `⌘⇧3`, `⌘⇧4` and `⌘⇧6` capture the screen, a region and a
window from anywhere (they replace the macOS keys), `⌘⇧5` records, and a
menu-bar **Stop recording · m:ss** item shows while a recording runs. All four
live in Settings → **Shortcuts** and can be cleared or rebound.

With more than one display, a screenshot asks which display first in a small
chooser showing each display's thumbnail and name, with the display under the
pointer pre-selected. **Return** captures it, **Escape** cancels, arrow keys
and **Tab** move, and clicking a row captures that display. A single display
skips the chooser; nothing is remembered between captures. The same display
thumbnails and pointer-display default appear in the recording options panel.

A capture plays a shutter sound and shows a thumbnail for a couple of seconds
(both toggles in Settings → **Screenshots**), so it is obvious that it worked. `/shots`
lists everything in the capture directory, newest first and grouped by day —
screenshots and recordings together — with a thumbnail (a poster frame for
videos) on every row and in the preview pane, plus open, annotate, copy image,
paste image and reveal. **Paste image** puts the selected screenshot on the
pasteboard and pastes it into the app you came from. Thumbnails are generated
once per file and cached by path and modification date, so the rows reuse the
same cache as the preview.

Recordings can target the whole screen, a single display, or a fixed region, and
optionally include audio from the system default input or a chosen microphone
(`[capture] recording_microphone`), set under Settings → **Recordings**. Every
start — the hotkey, `/rec` and the menu — asks first in a compact options panel
(audio, microphone, display, area) that remembers the audio, microphone and
area choices; its display cards show thumbnails and names and start on the
display under the pointer. Choosing **Selection** offers **Choose area…**, which
turns the screen into a crosshair drag selector with a live size readout:
Return or releasing a valid drag confirms, Escape cancels, and an existing
region is pre-filled. The panel summarises the chosen rectangle and disables
Record until there is one. While a recording runs, a click-through outline with
a small REC marker stays around the selected region or display; it is excluded
from the recording and disappears when the recording stops, fails or Palette
quits. Whole-screen recordings have no sub-area outline. The recording never
includes the panel that asked, and a recording adopted after relaunch has no
in-process outline.
`[capture] gallery = "all" | "palette"` decides whether `/shots` lists everything
in the folder or only Palette's own `shot-*` and `rec-*` files.

The status menu has a capture section — **Start**, **Stop** with elapsed time,
**Copy Last Path**, **Reveal Last Capture**, **Show Last Recording** and **Show
Last Screenshot** — and every capture action reports the same way: in the panel
when it is open, otherwise a Notification Center banner plus a brief menu-bar
flash.

**Pins** float a screenshot above every other app and pass clicks straight
through, so it never gets in the way; hold `⌥` to show the grip and drag, resize
or scroll to zoom. Pin from the annotator (`⇧⌘P`), from a `/shots` row, or from
the menu bar, and up to 8 pins cascade down the screen (the oldest closes).

Images are read on device: clipboard images, the last screenshot, pins and the
annotator offer **Copy Text** (Vision OCR) and **Open Detected Link** from QR,
EAN and Code128 codes; `/ocr` lists the text found in the clipboard image or a
given path. Nothing leaves the Mac.

**Annotate** rows in `/shot` open the editor on the capture: pointer, arrow,
rectangle, text and crop, six colours, `⌘Z` undo, `⌘C` copy, `⌘S` save over the
original and `⌘⇧S` save as a copy. The pointer is the default tool: click a mark
to select it (dashed outline), drag to move it, press `delete` to remove it.
Text is typed in place — pick the text tool, click, type, press return — with a
size stepper for new text. `⌘+`, `⌘-` and `⌘0` zoom the canvas, which scrolls
while zoomed. Marks are stored as fractions of the image, so they look the same
at any window size, and cropping remaps them instead of dropping them.

Recordings open in a player window when they stop: play, scrub, reveal in
Finder, or copy the path. The preview keeps its size and position and no longer
hides when you switch apps. Both behaviours are toggles in Settings →
**Screenshots** (`edit_after_capture`, `preview_recording`), and the first
capture asks for Screen Recording permission once per build.

### Cheatsheets

`/cheat` lists PDF, HTML, Markdown, text and image files from the folders you add
in Settings → **Cheatsheets**, one level deep. Selecting a row previews it with
QuickLook inside the launcher; `⌥P` enlarges the preview. Rows also open the file
and reveal it in Finder. Folders and extensions are ordinary config:

```toml
[cheatsheets]
folders = ["~/Documents/cheatsheets", "~/dev/handbook"]
extensions = ["pdf", "html", "htm", "md", "markdown", "txt", "png", "jpg", "jpeg"]
```

### Atlas

`/atlas` lists what `atlas` has indexed in `~/.config/atlas/state.json`:
artifacts and docs, each shown as `project · path`. Inbox items sort first and
carry a **review** badge. `⏎` opens a row, Markdown and HTML rows preview in the
pane, and **Mark Reviewed** in `⌘K` runs `atlas review <path>`. The provider
only reads atlas's data and derives the marker, modification time and preview
path the same way atlas does, so atlas itself needs no change. Tick **Plain queries**
in Settings → Providers to let it answer unprefixed queries too.

`/atlas review` (optionally `/atlas review <filter>`) switches to the inbox-only
bulk view. Inbox documents get a checkbox: in list focus (Tab) Space toggles the
highlighted row, or click the checkbox, and the top row live-counts **Review N
selected**. Confirming that row runs one `atlas review <paths...>` call for just
the ticked documents; **Mark all M reviewed** confirms and runs `atlas review
--all`. Both keep the panel open, notify how many documents were reviewed, and
clear the selection; pressing Escape on the confirmation keeps the selection.
`⏎` on a document still opens it.

### Bitwarden

`/bw`, `/bwu`, `/bwt`, `/bwn`, and `/bwo` come from the bundled `bitwarden`
plugin implementing the `passwords` capability; `/pw` is the generic password
trigger and routes to it by default. The five triggers share one in-memory
session. The first read of a vault is cached for **thirty days** in an AES-GCM
encrypted file under `~/Library/Caches/Palette/Bitwarden`; the key is a
per-user `0600` file. The cache is `0600` on disk, which stops other users but
not another process running as you; anything that can read your home directory
can read the cache. Prefix switches, typing, and copy actions reuse the
snapshot instead of spawning `bw list` again. Choose **Refresh Bitwarden Cache**
in the menu-bar menu when the vault changed elsewhere; the next search reads it
fresh. The cache is scoped to `BITWARDENCLI_APPDATA_DIR`, so test and real
profiles never mix.

### Linkwarden

`/lw`, `/lwc`, and `/lwt` talk to your self-hosted Linkwarden over its REST
API. Save the API token in Settings → Linkwarden; it lives in an encrypted
user-only local file, is never shown again, logged, or written to `config.toml`.
Set `LINKWARDEN_TOKEN` for a shell-launched build to override the saved token.
The server defaults to `https://linkwarden.myleshenp.dev`; change
`[linkwarden] base_url` in `config.toml` or set `LINKWARDEN_URL`. `/lw` lists
up to the 500 newest bookmarks and searches as you type on the server; `/lwc`
and `/lwt` match by name and filter bookmarks locally, so search works even
with Meilisearch disabled. All three support full create, edit, move, pin,
archive, and delete actions, with destructive actions confirmed.

### Scheduled scripts

`/cron` reads `~/.config/palette/cron.toml`, a list of `[[scripts]]` entries
with `id`, `name`, `command`, `schedule` (five-field cron, local time), absolute
`shell`, `cwd`, `keep` (default 5) and `enabled`. Palette runs an in-app
scheduler while it is open, coalesces missed runs after sleep or relaunch to one
per script, never overlaps the same script, captures the last 256 KB of
stdout+stderr into SQLite, and notifies on both success and failure. The
provider lists and filters scripts and can add, run now, view last output,
enable/disable and delete them; Settings → Scheduled scripts edits the same
file with shell discovery and validation. Invalid rows stay visible and are
skipped, and the scheduler reloads as soon as Settings saves.

### Web apps

`/web` keeps your own web-app shortcuts, independent of any browser-specific
“install as app” feature. An **Add Web App…** row is always present; choose it
(and paste a URL), or type a domain directly:

1. `/web figma.com`
2. choose **Add Web App “Figma”**
3. give it a name, then optionally a shortcut such as `ctrl+alt+f`

Local development URLs work too: `/web http://localhost:5173` or
`/web http://127.0.0.1:8080`.

Web apps open in Helium by default, in their own Chromium **app window**
(`--app=…`) with a dedicated Palette profile, not as a normal browser tab.
Change the browser in Settings → Search; only Chromium-based browsers are
listed and Palette will not save one that is not installed.

A shortcut needs at least two modifiers. Palette registers it itself, so the
same app-window launcher opens the URL. Use `⌘K` on a saved app to open it,
copy its URL, set/change or clear its shortcut, or remove it. Opens are counted
by the normal frecency store, so frequently used apps rise to the top.
Definitions live in Palette’s SQLite state, not in `config.toml`.

### Bookmarks

`/bookmark` lists entries from `~/.config/palette/bookmarks.toml`, which is
seeded with a commented example on first run:

```toml
[[bookmark]]
name = "GitHub"
url = "https://github.com"
browser = "Safari"          # empty = system default browser
keywords = ["code", "repos"]
```

A bookmark opens the URL as a **normal browser window**, not the `/web` app
mode, and in the browser you pick. Edit rows in Settings → **Bookmarks**;
they are written back to the file as you edit.

### Quicklinks

`/ql` lists URL templates from `~/.config/palette/quicklinks.toml`, which is
seeded with a commented example on first run:

```toml
[[quicklink]]
title = "GitHub Search"
url = "https://github.com/search?q={query}"
keyword = "gh"
keywords = ["code", "repos"]

[[quicklink]]
title = "Open Repository"
url = "https://github.com/{argument 1}"
keyword = "repo"
```

- `/ql` shows every quicklink; type to filter by title, keyword, keywords or
  URL. Pressing Return on a link that needs arguments without typing any
  prompts for them, then opens the URL.
- `/ql gh palette` resolves the `gh` link with the argument `palette`. A plain
  query that starts with a keyword (`gh palette`) resolves it too; without a
  keyword or title match, quicklinks only appear when they match the query.
- Placeholders: `{query}` and `{argument}` (all arguments), `{argument 1}`
  (one whitespace-separated argument, 1-based), `{clipboard}` or
  `{{clipboard}}`, and `{{date}}`, `{{time}}`, `{{datetime}}`, `{{uuid}}`,
  `{{home}}`, `{{user}}`. Substituted values are URL-encoded (`%20` for a
  space); unknown placeholders fail validation instead of being dropped.
- Only `http`, `https` and `mailto` templates are allowed. `file:`,
  `javascript:`, `data:` and other schemes are skipped on load, and nothing is
  ever run in a shell.

Quicklink rows open in a normal browser window (no web-app mode) and their
secondary action copies the expanded URL. `quicklink` is in the default
`[providers] global` list, so keyword matches join plain search. Edit
`quicklinks.toml` by hand and press `⌘R` to reload; a malformed file shows a
**Fix quicklinks.toml** setup row instead of failing silently.

### Actions for Selection

Bind a global key to `action = "selection"` to act on whatever is selected in
the frontmost app:

```toml
[[binding]]
keys = "ctrl+alt+s"
action = "selection"
```

With text selected, `/selection` offers **Search** rows for each configured web
engine, **Open URL** when the selection is a single `http(s)` link,
**Copy/Paste Selection**, **Ask About Selection** (opens Ask with the text as
the question), and every clipboard transform with Copy/Paste Result actions.
With files selected in Finder, it lists each item with **Open**, **Reveal in
Finder**, **Copy Path** and **Copy File**, plus **Copy Files**/**Copy Paths**
when several items are selected.

Selected text is read through the macOS Accessibility API, so Palette needs
Accessibility permission (Settings → General → Permissions); without it,
`/selection` shows a permission row whose Return jumps to Settings and requests
access. Finder files are read with AppleScript and need Automation permission
for Finder; a refusal is shown as a row, never dropped. `/selection` reopens the
last captured context, and **Read Selection Again** recaptures it (using the
app that was frontmost before Palette opened while the panel stays open).

### `palette://` links

Palette registers the `palette` URL scheme (`CFBundleURLTypes` in
`Info.plist`) so scripts, bookmarks and other apps can open the launcher
pre-filled. Only these forms are accepted; anything else is refused with
visible feedback:

| URL | Opens |
|---|---|
| `palette://search?q=hello%20world` | launcher with `hello world` |
| `palette://provider/gh?q=swift%20ui` | launcher at `/gh swift ui` |
| `palette://quicklink/gh?arg=palette%20ui` | launcher at `/ql gh palette ui` |

```sh
open 'palette://search?q=hello%20world'
open 'palette://provider/calc?q=2%2B2'
open 'palette://quicklink/gh?arg=palette'
```

Trigger words and quicklink keywords are one bare token (`A-Za-z0-9._-`);
query strings and arguments are capped at 2000 characters, and control
characters are rejected. Links only pre-fill the launcher: nothing runs a
command or opens an arbitrary URL directly.

### Clipboard transforms

`⌘K` on any text entry includes **Transform Text…**. Pick a transform and the
result opens with a full preview; `⏎` copies it and `⌘⏎` pastes it. Built-ins:
trim, JSON pretty/minify, YAML format, TOML format, Base64 encode/decode, URL
encode/decode, shell quote, path quote, uppercase/lowercase, sort/dedupe lines,
strip ANSI, Markdown link, and slug. Transforms are local and deterministic; no user script runs from a
clipboard copy.

### Scratchpad and terminal

`/scratch` lists saved notes and opens a persistent editor with a title field.
It accepts pasted text, supports normal selection and editing, and provides
**Paste**, **Copy All**, **Clear**, and **Save & Close**. Clipboard text entries
also have **Open in Scratchpad** in `⌘K`. The `⌘⌥S` shortcut opens this note list
(not the editor), with **New Scratch Note** first; picking a note opens the
editor, and `Esc` clears the list query and then dismisses as usual.

`/term` opens a persistent multiplexer session in the content panel using
SwiftTerm. By default it attaches Zellij's **Palette** session, then falls back
to tmux, then a plain shell. Closing the panel detaches the client; the session
and any long-running command keep running, and the next `/term` reattaches.
`⌘W` closes the panel. `/cmd` items also expose **Run in Panel**, which runs the
command in that same shell.

`/ssh <query>` lists hosts from `~/.ssh/config`; `⏎` runs `ssh <alias>` in the
embedded terminal, one session per host, so re-running the same host reattaches
to the existing connection. **Open in the external terminal** stays available as
the secondary action.

`[terminal_session]` controls this:

```toml
[terminal_session]
multiplexer = "auto"   # auto | zellij | tmux | none
name = "Palette"
shell = ""             # empty = fish if installed, else zsh
font = ""              # empty = kitty font, then theme mono
font_size = 0          # 0 = kitty size, then 13
```

The embedded terminal auto-detects Kitty's `font_family` and `font_size`.
Set a Nerd Font here (or install the one Kitty uses) so Zellij/fish icons render
correctly.

Palette sets `SHELL` to the chosen shell when it starts the multiplexer, so new
Zellij or tmux panes use fish too. An existing Zellij/tmux server keeps its old
environment; restart that session once after changing the shell.

### Developer commands

`/cmd` reads `~/.config/palette/commands.toml`. Each `[[command]]` declares a
title, keywords, executable, arguments, optional working directory, terminal or
GUI mode, and whether to ask for confirmation. Nothing is an inline shell string
in `config.toml`.

```toml
[[command]]
title = "Go Test"
keywords = ["go", "test"]
executable = "go"
args = ["test", "./..."]
cwd = "~/dev/project"
terminal = true
confirm = false
```

### Scratch notes, recent items, and snippets

`/scratch` lists named scratch notes plus **New Scratch Note**. Each note has a
title and body; edits are saved when you close the editor. Use `⌘⌥S` to open the
most recent note directly. `/recent` lists projects and files you have opened
through Palette, newest first.

`/snip` reads `~/.config/palette/snippets.toml`:

```toml
[[snippet]]
title = "Email signature"
keywords = ["mail"]
trigger = ";sig"
text = "Best,\nMyles\n{{date}}{{cursor}}"
```

Snippets are never executed. `⌘K` copies the expanded text, copies the raw
template, or opens the expansion in the scratchpad. Supported placeholders:
`{{date}}`, `{{time}}`, `{{datetime}}`, `{{clipboard}}`, `{{uuid}}`,
`{{home}}`, `{{user}}`, and `{{cursor}}` (removed from the text; marks where
the caret lands when auto-expanding).

Auto-expansion is **off by default**. Turn it on in Settings → General →
**Snippets**, or in `config.toml`:

```toml
[snippets]
auto_expand = true
delimiters = " \t\n"   # characters that finish a trigger; default space, tab, newline
```

With it on, typing a snippet's `trigger` followed by a delimiter in any app
replaces the trigger with the expanded snippet and keeps the delimiter.
`trigger` is separate from the search keywords and must be one printable token
of up to 32 characters without whitespace; snippets without one never
auto-expand, and duplicate triggers use the first snippet in the file. The
character before the trigger must be the start of typing, whitespace, or
punctuation (`my;sig` does not fire; `;sig` after a space or `(` does). A
trigger containing a delimiter is ignored, and delimiters must be typed
explicitly (the default set is space, tab, and newline). Auto-expansion needs
**Accessibility** and **Input Monitoring** permission for Palette; it never
runs in secure input/password fields or in Palette's own window, ignores its
own synthetic keys, and resets its small in-memory key buffer on focus change,
mouse clicks, shortcuts, and caret-moving keys. Trigger text is never logged.

### Keep awake

`/awake` (or the **Keep Awake** rail row) keeps the Mac awake for 15
minutes, 30 minutes, 1, 2, 4, or 8 hours, or until you stop it. It also has a
**Clamshell Mode (Lid Closed)** toggle and a menu-bar **Keep Awake** submenu.

Normal keep-awake runs `/usr/bin/caffeinate` as a detached child, so it needs
no password and keeps the Mac awake even after Palette quits. Timed sessions
expire on their own; an indefinite session lasts until you choose **Stop**.
Palette records the session in `keepawake.json` under its state directory and
restores the toggle and remaining time on the next launch. Clamshell mode is
different: macOS treats a lid close as forced sleep, so Palette arms a tiny
root guard through the standard administrator prompt. The guard keeps lid sleep
disabled while the flag exists, even after Palette quits. It disarms and exits
on battery power; launchd rechecks every 30 seconds and re-arms it when AC
returns. Turning clamshell off, or reaching the 12-hour safety cap, disarms it
for good. Never leave an awake, closed MacBook in a bag.

### Projects, ports, and Git

- `/proj` lists devx projects and worktrees when devx is installed, with Open in
  Neovide, Open Terminal, Open Workspace, New/Remove Worktree, and Apply Config.
  With an empty query it also offers **Clone a repository…** (`devx project
  clone` into a scan root) and **New project…** (create a directory, `git init`,
  and `devx project add`). Without devx it falls back to Git repositories
  directly under `~/dev`.
- `/port` lists listening TCP ports with process, PID, user, and working
  directory. Open `localhost:PORT`, copy the port/PID, or terminate with SIGTERM
  and explicitly force-kill with SIGKILL; both kills require confirmation.
- `/git` lists repositories and exposes status, branch, stage all, commit with a
  message, fast-forward-only pull, push, recent log, and LazyGit. Status, log,
  and mutations run as managed subprocesses and return their output to the
  panel; only **Open LazyGit** launches a terminal. Complex Git work still
  belongs in LazyGit; Palette never force-pushes or rewrites history.
- `/gh` shows the current checkout's PRs and issues, an explicit `owner/repo`,
  or your open PRs when there is no repository. `/ghr` lists your repositories
  with **Clone into …** through devx and **Copy slug**; `/ghp` separates PRs you
  authored from ones awaiting your review; `/ghi` lists issues assigned to you;
  `/gha` lists workflow runs with **View Log**, **Re-run Failed Jobs**, and
  **Cancel Run**; `/ghn` is the notification inbox with **Mark Done**. The
  family ships as the bundled `github` plugin implementing `codehost`; it needs
  the `gh` CLI and `gh auth login`. `/ghb` uses `devx branches` and `git`
  instead of `gh`: it lists **Local** and **Origin** branches for the current
  checkout or `/ghb <project> [filter]`, marks the current branch, and offers
  **Checkout**, **Create devx worktree**, **Copy Branch Name**, and **Open on
  GitHub**, plus a **Fetch origin** row that runs
  `devx branches <project?> --fetch --json`.

### App and file actions

Application rows offer **Open**, **Show in Finder**, **Copy Bundle ID**, **Copy
Path**, **Quit App**, and, for apps under `/Applications`, **Move App to the
Trash…** with a confirmation. Project, path, recent, command, port, Git, and
Finder-file rows include **Open in Embedded Terminal** at the row's directory.
Clipboard file previews use QuickLook, so PDFs, images, archives, and other
formats render directly in the preview pane.

### Typography

`[typography]` overrides the active theme. Empty strings and zero sizes inherit
from the theme, which in turn falls back to the system font. Settings →
Appearance has installed-font dropdowns for the UI and mono families, size
controls for UI, mono and preview text, a live preview, and **Reset to Theme**. **Inherit** is the empty
value. A configured family that is no longer installed stays selected and is
marked **(missing)** instead of being silently reset.

```toml
[typography]
ui_family = "Avenir Next"
mono_family = "Menlo"
ui_size = 15
mono_size = 13
preview_size = 13
```

### Provider aliases, order, and visibility

`[providers]` stores rail order, extra trigger words, the allowlist of providers
that answer plain queries, and providers you want to hide. Settings → Providers
is one table with a row per provider: enable it, tick **Plain queries** to
include it in plain search, see its trigger, edit aliases, and set order in the
same row.
The rail and Tab cycling only include enabled
providers. Aliases are added as words in that row; the canonical trigger never
changes. Duplicate aliases or triggers are rejected as you set them.

```toml
[providers]
order = ["apps", "clip", "port", "git", "proj"]
disabled = []
global = ["calc", "search", "web", "win", "zj",
          "bookmark", "quicklink", "pins", "system", "timer", "awake", "cheat"]

[providers.aliases]
apps = ["launch", "a"]
clip = ["cb"]
```

### Themes

`/theme` switches live. Built-ins include Default Dark/Light, Catppuccin
Mocha/Latte, Gruvbox Dark/Light, and **Aetheria Pink** (the pink/violet Noctalia
palette). Settings can choose the dark/light pair and auto/dark/light mode; theme
TOML files live in `~/.config/palette/themes`.

**Theme cards** (`⌘⌥G` for Colors, `⌘⌥W` for Wallpapers, or `/theme cards`) open a
fanned deck of the active mode: ←/→ or scroll flips, typing filters within that
mode, Tab shows mode favourites, ⌃F marks a card, Return applies, Esc closes.
`P` or Space opens a full-screen preview of the card in front (palette blocks,
all 16 ANSI colours, a live launcher mock; wallpapers fill the panel with their
palette dots), and Esc collapses it back to the fan. Choosing a wallpaper card
sets it as the desktop picture and, when cross-app theming is on *and* the
palette source is Wallpaper, re-samples the new picture and applies that palette;
otherwise only the picture changes.

**Cross-app theming** (Settings → Theming, off by default) writes the palette into
kitty, Ghostty, zellij, Neovim, fish, Starship, bat, delta, btop and yazi, plus
VS Code, Zed, IntelliJ and LibreWolf, with one-step Revert. Terminal/editor
targets use a marked block in the app's config (Starship gets a remapped copy);
btop and yazi stay manual; VS Code, Zed, IntelliJ and LibreWolf install app
integrations (a theme extension, a native Zed theme and settings key, an
IntelliJ plugin, and a LibreWolf native host plus a prompt to install the
Palette Theme extension manually in about:addons). VS Code needs one window
reload after first install; IntelliJ needs one restart after the plugin install,
and LibreWolf one restart after installing the extension; then they update live
(Zed's themes-dir watcher reloads changes itself). The
generated files, the exact reload each app needs, marker blocks, backup/Revert,
wallpaper rules and Starship's remapped copy are documented in
[THEMING.md](THEMING.md#6-cross-app-theming).

**Auto wallpaper** rotates `wallpaper_directory` on a configurable interval
(10 minutes–24 hours) in `sequential`, `shuffled` or `shuffle_each_cycle` order,
sets each picture on every display and Space, applies its palette, and stores
rotation state in SQLite so restarts resume the interval; manual picks reseed
it and external desktop changes reset it. The single **Appearance** setting
(Auto / Dark / Light) drives both the palette variant and macOS appearance for
themes and wallpapers; legacy `system_appearance` keys are ignored and dropped
on the next save. See [THEMING.md](THEMING.md#6-cross-app-theming).

## Configuration

Minimal `config.toml`:

```toml
hotkey = "opt+space"
provider_prefix = "/"
terminal = "kitty"
terminal_app = "kitty"
editor_open_with = "neovide"
clipboard_hotkey = "opt+v"
terminal_hotkey = "cmd+option+t"     # empty disables
theme_gallery_hotkey = "cmd+opt+g"   # empty disables
wallpaper_gallery_hotkey = "cmd+opt+w" # empty disables
scratchpad_hotkey = "cmd+option+s"   # empty disables
ask_hotkey = "cmd+option+a"          # empty disables
screenshot_hotkey = "cmd+shift+3"
recording_hotkey = "cmd+shift+5"
search_position = "top"        # top | center
web_app_browser = "Helium"
app_sort = "alphabetical"      # alphabetical | frequent

# Global shortcut → action. Add one table per key.
[[binding]]
keys = "ctrl+alt+g"
action = "launch"              # launch | command | provider | url
value = "Ghostty"

[window]
preview_layout = "auto"        # auto | beside | below
provider_bar = "top"           # top | left | hidden
favicons = true                # fetch web-app site icons

[timer]
presets = [5, 10, 15, 25, 30, 45, 60]   # minutes, shown in /timer
sound = true                   # chime when a timer finishes
notify = true                  # system notification when a timer finishes

[typography]
ui_family = ""                 # empty inherits the theme
mono_family = ""
ui_size = 0
mono_size = 0
preview_size = 13               # 9…24; preview pane, snippets, Ask body

[providers]
order = ["apps", "clip", "port", "git", "proj"]
disabled = []
global = [
  "calc", "search", "web", "win", "zj",
  "bookmark", "quicklink", "pins", "system", "timer", "awake", "cheat",
]                              # plain queries search exactly these; apps always

[providers.aliases]
apps = ["launch"]

[capabilities]
# passwords = "sh.1password"   # generic /pw routes here

[plugins]
disabled = []
[plugins.prefer]
# pw = "sh.1password"          # trigger or capability key, case-insensitive
[plugins.pin]
# "sh.1password" = ">=1.0,<2"

[terminal_session]
multiplexer = "auto"
name = "Palette"
shell = ""
font = ""
font_size = 0

[cheatsheets]
folders = []                   # /cheat lists these one level deep
extensions = ["pdf", "html", "htm", "md", "markdown", "txt", "png", "jpg", "jpeg"]

[web_search]
enabled = true

[[web_search.engines]]
name = "Google"
url = "https://www.google.com/search?q={query}"
keyword = "g"

[[web_search.engines]]
name = "DuckDuckGo"
url = "https://duckduckgo.com/?q={query}"
keyword = "ddg"

[[web_search.engines]]
name = "GitHub"
url = "https://github.com/search?q={query}"
keyword = "gh"

[[web_search.engines]]
name = "YouTube"
url = "https://www.youtube.com/results?search_query={query}"
keyword = "yt"
app_mode = true                # !yt opens in the web-app browser

[theme]
mode = "auto"                 # dark | light | auto
dark = "siri-graphite"
light = "siri-silver"

[scopes.projects]
roots = ["~/dev", "~/dot-files"]
exclude = ["**/node_modules/**", "**/.git/**", "**/.build/**", "**/target/**"]
include_hidden = false
max_depth = 12

[clipboard]
enabled = true
max_text = 5000
max_images = 50
max_files = 20
poll_ms = 500
clear_after_ms = 30000
retention_days = 30
restore_after_paste = true
auto_clear_seconds = 0
ignored_apps = ["com.1password.1password", "com.bitwarden.desktop", "com.apple.Passwords", "com.apple.keychainaccess"]

[snippets]
auto_expand = false   # type a trigger + delimiter in any app to expand it
```

See [ARCHITECTURE.md](ARCHITECTURE.md) for the full model, [THEMING.md](THEMING.md)
for themes, and [PROVIDERS.md](PROVIDERS.md) for writing your own provider.

`terminal` is the binary `/zj` launches; `terminal_app` is the GUI terminal used
for Bitwarden login/install prompts. Both default to `kitty`; `Terminal` is also
supported.

## Extending

Palette v3 plugins are directories with a `plugin.toml` manifest and an
executable speaking newline-delimited JSON-RPC 2.0 over stdio. A plugin
declares one or more capabilities — `passwords`, `codehost`, `clipboard`,
`appindex`, `files`, `snippets`, `capture`, `theme`, `command` — and one or
more triggers per capability. `command` plugins declare their own utility
triggers (for example `uuid`, `hash`, `epoch`, `base64`, `jwt`, `url`) and have
no kernel-owned generic trigger; `command` cannot be selected in
`[capabilities]`, and multiple plugins claiming one trigger use the normal
precedence (`[plugins.prefer]`, then higher `priority`, then smaller `id`). The
wire protocol, manifest schema, host services, permission
list and error codes are in [ARCHITECTURE-PLUGINS.md](ARCHITECTURE-PLUGINS.md);
the full manifest and protocol reference is in
[PROVIDERS.md](PROVIDERS.md#1-plugin-manifest), and a complete third-party-style
example is [Resources/Examples/plugins/sh.1password](Resources/Examples/plugins/sh.1password/README.md).

### Create a plugin

A plugin lives in `~/.config/palette/plugins/<id>/`; the directory name must
equal `plugin.toml`'s `id`. This minimal plugin adds a `/hello` trigger with a
copy action and a custom action. It uses the `snippets` capability only for the
declared trigger; `/hello` calls the plugin's `search` and `invoke` methods.

To start from a scaffold instead of writing the files by hand (the helper
validates the manifest, writes into `~/.config/palette/plugins` by default and
never installs or launches the plugin):

```sh
Palette.app/Contents/Helpers/palette plugins new com.example.hello --name "Hello Plugin" --template python
# --template python|swift|command, --dir PARENT_DIR, --force to replace an existing directory
```

`--template command` scaffolds a Python plugin with `capabilities = ["command"]`:
add one `[[triggers]]` entry per command word you want and branch on
`hints.trigger` (see `/uuid`, `/hash`, `/epoch`, `/base64`, `/jwt`, `/url` in
the bundled `utils` plugin).

Then edit `plugin.toml` and `main.py`. The manual version is:

1. Create the directory, manifest and executable entry:

```sh
mkdir -p ~/.config/palette/plugins/com.example.hello
cd ~/.config/palette/plugins/com.example.hello
cat > plugin.toml <<'EOF'
id = "com.example.hello"
name = "Hello Plugin"
version = "1.0.0"
protocol = 1
entry = ["./main.py"]
capabilities = ["snippets"]
permissions = ["clipboard"]
priority = 10

[[triggers]]
trigger = "hello"
capability = "snippets"
label = "Hello"
short_name = "Hello"
icon = "hand.wave"
EOF
cat > main.py <<'EOF'
#!/usr/bin/env python3
import json
import sys


def send(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def main():
    # 1. Plugin -> host: declare what this plugin is and implements.
    send({"jsonrpc": "2.0", "method": "initialize", "params": {
        "protocol": 1,
        "plugin": {"id": "com.example.hello", "name": "Hello Plugin", "version": "1.0.0"},
        "capabilities": ["snippets"],
        "triggers": [{"trigger": "hello", "capability": "snippets", "label": "Hello"}],
    }})

    # 2. Host -> plugin: initialize request. It must be the first request.
    first = sys.stdin.readline()
    if not first:
        return
    request = json.loads(first)
    if request.get("method") != "initialize" or "id" not in request:
        send({"jsonrpc": "2.0", "id": request.get("id"), "error": {"code": -32006, "message": "initialize must be first"}})
        return
    if (request.get("params") or {}).get("protocol") != 1:
        send({"jsonrpc": "2.0", "id": request["id"], "error": {"code": -32007, "message": "unsupported protocol"}})
        return
    send({"jsonrpc": "2.0", "id": request["id"], "result": {"protocol": 1, "ok": True}})

    # 3. Serve host requests until stdin closes.
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        request = json.loads(line)
        method = request.get("method")
        request_id = request.get("id")
        params = request.get("params") or {}

        if method == "cancel":
            continue
        if method == "search":
            query = str(params.get("query", "")).strip()
            greeting = "Hello, " + (query or "world") + "!"
            send({"jsonrpc": "2.0", "id": request_id, "result": {
                "items": [{
                    "id": "hello-1",
                    "title": greeting,
                    "subtitle": "from com.example.hello",
                    "actions": [
                        {"id": "copy", "title": "Copy greeting", "kind": "copy_text", "value": greeting},
                        {"id": "details", "title": "Show details", "kind": "custom"},
                    ],
                }],
                "partial": False,
            }})
        elif method == "invoke":
            action = params.get("action") or {}
            if action.get("id") == "details":
                send({"jsonrpc": "2.0", "id": request_id, "result": {"ok": True, "message": "Hello from the plugin"}})
            else:
                send({"jsonrpc": "2.0", "id": request_id, "result": {"ok": True}})
        elif method == "reload":
            send({"jsonrpc": "2.0", "id": request_id, "result": {"ok": True}})
        elif request_id is not None:
            send({"jsonrpc": "2.0", "id": request_id, "error": {"code": -32601, "message": "Method not found: " + str(method)}})


if __name__ == "__main__":
    main()
EOF
chmod +x main.py
```

The handshake is two-way: the plugin sends its `initialize` notification,
then answers the host's `initialize` request with `{protocol: 1, ok: true}`.
After that the host sends `search` and `invoke` requests; respond with the
matching request `id` and `result` or `error`. `cancel` is a notification and
needs no response. Keep stdout for JSON-RPC frames only and log diagnostics to
stderr.

2. Validate and exercise locally (the app does not need to be running; use
`build/Palette.app/Contents/Helpers/palette` for a local build or
`swift run PaletteCLI ...` from source):

```sh
Palette.app/Contents/Helpers/palette plugins validate ~/.config/palette/plugins/com.example.hello
Palette.app/Contents/Helpers/palette plugins test ~/.config/palette/plugins/com.example.hello --query palette
```

`plugins test` validates the manifest, runs the handshake plus `search` and
`invoke`, and reports declared versus granted permissions. Host service calls
are denied by default (`-32001`); it uses a temporary `PALETTE_CONFIG_DIR` and
never touches `plugins.db`, real config or secrets, with bounded output and
timeout. `--allow PERM` grants a permission for the run, `--trigger WORD`
searches a specific manifest trigger instead of the first (for multi-command
plugins such as `utils`), `--action ID` invokes a specific action and
`--timeout SECONDS` bounds runtime.

3. Install another plugin by copying its directory (the directory name must
equal `id`), from git, or by linking a local development checkout (all local;
they validate before installing and refuse an existing id unless `--force` is
passed):

```sh
Palette.app/Contents/Helpers/palette plugins install git+https://example.com/plugin.git --ref main
Palette.app/Contents/Helpers/palette plugins install git+https://example.com/plugin.git --ref <commit-sha>  # also --rev
Palette.app/Contents/Helpers/palette plugins link ~/dev/my-plugin
Palette.app/Contents/Helpers/palette plugins doctor
```

`plugins install` accepts a branch, tag or commit hash (`--ref` or `--rev`),
validates refs and extraction before touching an existing install, rejects
symlinks that point outside the plugin directory, preserves executable bits,
reports the resolved commit and records it in
`$XDG_STATE_HOME/palette/plugin-installs.json` (0600). `plugins link` validates
the local directory and atomically symlinks it into `~/.config/palette/plugins/<id>`
so edits are live. `plugins doctor` runs offline and reports invalid
manifests, dangling or stale entries, trigger collisions, config warnings and
plugin database/key/socket problems (exit 1 on errors).

4. Palette watches `~/.config/palette/plugins/` and reloads manifests
automatically (`⌘R` forces a full reload). Type `/hello palette` in the
launcher. The first use shows the declared permissions (Allow / Allow once /
Deny); Settings → Plugins shows live status (**on demand**, **ready**,
**disabled**, or a reason), each permission decision, Allow/Reset actions and
diagnostics. `palette plugins list` prints the same installed state from the
CLI, and `palette plugins enable <id>` / `disable <id>` toggle
`[plugins] disabled`.

To use host secrets, add `secret.<key>` to `permissions` (for example
`secret.api_key`), send a request such as
`{"jsonrpc":"2.0","id":"p1","method":"secret","params":{"op":"get","key":"api_key"}}`,
and read `result.value` from the matching response; map it into the environment
with `[env]` when the manifest declares `API_KEY = "secret.api_key"`. Secrets are
sealed in `plugins.db` and never belong in argv, rows or logs. The
[1Password example](Resources/Examples/plugins/sh.1password/README.md) shows the
full capability, consent and secret flow. If you also want this plugin to serve
the generic `/snip` trigger via `[capabilities] snippets = "com.example.hello"`,
implement the `snippets.list`, `snippets.expand` and `snippets.save` operations
from [ARCHITECTURE-PLUGINS.md](ARCHITECTURE-PLUGINS.md) §4.

### Bundled plugins

First-party plugins ship under `Resources/Plugins/<id>/` inside the app bundle.
A user plugin with the same `id` under `~/.config/palette/plugins/<id>/`
overrides the bundled one.

| ID | Capability | Triggers | Executable / notes |
|---|---|---|---|
| `bitwarden` | `passwords` | `bw`, `bwu`, `bwt`, `bwn`, `bwo` | `bitwarden-plugin`; needs `bw` |
| `github` | `codehost` | `gh`, `ghp`, `ghi`, `gha`, `ghn`, `ghr`, `ghb` | `github-plugin`; needs `gh` (and `devx` for `ghb`) |
| `neo` | `files` | `edit` | `files-plugin`; native paths engine (no fd/fzf), kind `any` |
| `neof` | `files` | `editf` | `files-plugin`; directories only, kind `directories` |
| `snip` | `snippets` | `snip` | `snippets-plugin`; `snippets.toml` |
| `theme` | `theme` | `theme` | `theme-plugin`; reads themes, applies through kernel |
| `shot` | `capture` | `shot` | `capture-plugin`; capture UI stays in kernel |
| `rec` | `capture` | `rec` | `capture-plugin`; capture UI stays in kernel |
| `utils` | `command` | `uuid`, `hash`, `epoch`, `base64`, `jwt`, `url` | `utils-plugin`; offline utilities; no permissions, copy/paste via declarative actions |
| `browser` | `command` | `tabs`, `history`, `books`, `bmarks` | `browser-plugin`; Safari/Chromium tabs via AppleScript/Automation, Firefox-family tabs via sessionstore (Firefox, Zen, LibreWolf, Waterfox, Floorp), history and bookmarks read-only from Chromium, Safari and Firefox-family profiles (Safari and Gecko `places.sqlite` need Full Disk Access if blocked); no plugin permissions, open/copy via declarative actions |
| `pdf` | `command` | `pdf` | `pdf-plugin`; PDF toolkit: page count, split, extract pages, merge, add/remove password, images to PDF, rotate, delete pages, extract text, compress; permissions `notify`, `files.read`, `files.write` |
| `image` | `command` | `image` | `image-plugin`; convert PNG/JPEG/HEIC/TIFF, downscale, recompress with quality; permissions `notify`, `files.read`, `files.write` |
| `archive` | `command` | `zip` | `archive-plugin`; zip file/folder with `/usr/bin/ditto`, validate and extract `.zip` safely; permissions `notify`, `files.read`, `files.write` |
| `checksum` | `command` | `checksum` | `checksum-plugin`; streaming SHA-256/SHA-1/MD5, copies SHA-256 to clipboard; permissions `clipboard`, `notify`, `files.read` |
| `dedupe` | `command` | `dupes` | `dedupe-plugin`; size + SHA-256 duplicate groups in a folder, report under the Palette state dir, never deletes; permissions `notify`, `files.read`, `files.write` |
| `batch-rename` | `command` | `rename` | `batch-rename-plugin`; prefix, suffix, find/replace or sequential numbering with preview and collision-safe renames; permissions `notify`, `files.read`, `files.write` |

The file-tool plugins use the native host pickers (`pickFiles`/`pickDirectory`,
bridged to `NSOpenPanel`) so no path typing is needed. Outputs land beside the
source with collision-safe names (`report 2.pdf`, `folder 2`), writes go
through a temp file and rename, and every success or error is surfaced through
a notification plus an invoke result. Passwords use `secure_text` and are never
logged or stored. `/pdf`: `/pdf` lists PDF Page Count, Split PDF, Extract Pages,
Merge PDFs, Add Password, Remove Password, Images to PDF, Rotate Pages, Delete
Pages, Extract Text and Compress PDF. Remove Password copies pages into a fresh
unencrypted document so annotations, forms, links and metadata survive where
PDFKit can verify the copy (it only falls back to a redraw if not). Compress
writes `<name>-compressed.pdf` only when a verified copy is smaller and keeps
page text, annotations and outlines; otherwise it keeps the original and says why.
`/image`: Convert Image, Resize Image, Compress Image.
`/zip`: Zip File, Zip Folder, Unzip Archive. `/checksum`: File Checksums (the
notification lists all three hashes and SHA-256 is copied to the clipboard).
`/dupes`: Find Duplicate Files (hidden files and symlinks are skipped; the
report is written to `$PALETTE_STATE_DIR/filetools/dedupe/` as
`duplicates-<UTC stamp>.txt`). `/rename`: Batch Rename Files (previews the
changes in a confirm dialog, skips hidden files/folders/symlinks, bumps
colliding names instead of overwriting, and rolls back earlier renames when a
later rename fails).

`shot` and `rec` share priority 47, so `/cap` picks `rec` by default; choose
`shot` with `[capabilities] capture = "shot"` or `[plugins.prefer] cap = "shot"`.
`clipboard` (`/clip`) and `appindex` (`/apps`) stay kernel providers, and so do
`/shots` (browse captures) and `/ocr`; capture TCC permission, the display
chooser, annotator, recording options/control/boundary and OCR remain in the
kernel while the capture plugins only render rows and call the capture host
service.

### Installing a plugin

Copy a plugin's directory so the directory name equals its `id`, or install a
git repository through the CLI:

```sh
mkdir -p ~/.config/palette/plugins
cp -R Resources/Examples/plugins/sh.1password ~/.config/palette/plugins/sh.1password
# or
Palette.app/Contents/Helpers/palette plugins install git+https://example.com/plugin.git

Palette.app/Contents/Helpers/palette plugins validate ~/.config/palette/plugins/sh.1password
```

`plugins validate` runs locally without the app, prints one line per
diagnostic and exits non-zero on errors. The app also validates every manifest
on load and lists failures under Settings → Plugins; invalid manifests never
run. Enabled plugins start lazily on first use and are shown as **on demand**;
while their process is running they show **ready**, and a disabled plugin shows
**disabled**.

The first time a plugin is used Palette shows the permissions its manifest
declares in plain English, with **Allow**, **Allow Once** and **Deny**. The
answer is stored per `(plugin id, version)`; a denied call returns
permission-denied and a visible row. Settings → Plugins shows each declared
permission with its current state (**Allowed**, **Denied**, **Allowed for this
session** or **Not requested (asks on first use)**). **Allow permissions**
appears until all declared permissions are allowed, and **Reset permissions**
appears only when a stored or session decision exists; both update the row
immediately. Plugins declare
`secret.<key>` permissions for keyed secrets, read and write them through the
host `secret` service, and receive them in their environment only when
`plugin.toml` maps an environment name to a granted key
(`[env] OP_TOKEN = "secret.op_token"`). Secrets are sealed with AES-GCM in
`~/.local/state/palette/plugins.db` (0600) using a random 32-byte key in
`plugins.db.key` (0600); legacy plaintext rows are sealed in place when read,
and the key never leaves the Mac (anyone who can read both files can decrypt
them). Secrets never appear in argv. A plugin's `run` and `openPathWith` row
actions are dropped unless the plugin declared and was granted `terminal` for
that version. Settings → Plugins currently exposes permissions and
enable/disable; the example plugin's README shows how to seed its secret until a
secret editor ships.

### Palette CLI, socket and MCP

The headless helper is built as the `PaletteCLI` product and packaged at
`Palette.app/Contents/Helpers/palette`. It talks to the running app over the
Unix socket `$XDG_STATE_HOME/palette/palette.sock` (default
`~/.local/state/palette/palette.sock`, mode 0600 inside a 0700 directory):

```sh
HELPER=Palette.app/Contents/Helpers/palette
$HELPER search "github pr" --json --limit 20 --trigger ghp
$HELPER action "<stable-item-id>" --action open
$HELPER watch "github pr"                  # JSON updates until final or Ctrl-C
$HELPER plugins list
$HELPER plugins enable <id>
$HELPER plugins disable <id>
$HELPER plugins validate [path]            # local, no app needed
$HELPER plugins install git+<url> [--ref <branch|tag|commit>] [--force]  # local
$HELPER plugins new <id> [--name NAME] [--template python|swift|command] [--dir PARENT_DIR] [--force]
$HELPER plugins test <path> [--query TEXT] [--trigger TRIGGER] [--action ID] [--allow PERM]... [--timeout SECONDS]
$HELPER plugins link <path> [--force]      # local dev symlink
$HELPER plugins doctor                     # local health check
$HELPER snippets list [--json]
$HELPER snippets get <id>
$HELPER snippets save [--id ID] --title TITLE (--text TEXT | --text-file PATH) [--keywords CSV] [--language LANG] [--json]
$HELPER snippets delete <id>
$HELPER bookmarks list
$HELPER bookmarks add <name> <url> [--browser B] [--keywords CSV]
$HELPER bookmarks remove <url>
$HELPER webapps list
$HELPER webapps add <url> [--name NAME] [--shortcut SHORTCUT]
$HELPER webapps remove <id>
$HELPER cron list | run <id> | enable <id> | disable <id> | remove <id>
$HELPER agent list [--json]
$HELPER agent allow|deny|revoke <capability>...
$HELPER agent audit [--limit N] [--json]
$HELPER mcp                                # MCP stdio server
```

`search` returns the same rows in the same order as the panel (`--json` prints
`{items, parsed}`; the default prints one readable row per line). `watch`
streams `partial: true` JSON updates followed by `partial: false` and sends
`cancel` on Ctrl-C. `action` accepts a stable item id or a full row object;
row objects resolve only against rows in the host cache or panel, caller-supplied
actions are ignored, and executing actions (`run`, or `openPathWith` with
`create`) are refused over the socket. `plugins validate`, `plugins install`,
`plugins new`, `plugins test` and the `skills` commands run locally; every
other command requires Palette to be running, exits 2 with `Palette is not
running` otherwise, and never auto-launches the GUI. Environment overrides
(`XDG_CONFIG_HOME`, `XDG_STATE_HOME`, `PALETTE_HOME`, `PALETTE_CONFIG_DIR`,
`PALETTE_STATE_DIR`) resolve paths the same way in app and helper.

The app-surface commands edit `snippets.toml`, `bookmarks.toml`, web apps in
SQLite and `cron.toml` through the running app; each prints its `--json`
option in usage. `palette agent list|allow|deny|revoke|audit` manages the
local agent operations policy: capabilities are `snippets.read/write`,
`bookmarks.read/write`, `webapps.read/write`, `cron.read/write` and `cron.run`.
Read-only capabilities are allowed by default; mutating and run capabilities
require explicit approval in the app (Allow Once / Always Allow / Deny / Always
Deny) unless granted with `palette agent allow <capability>`. `deny` forces
denial and `revoke` clears a grant or deny. Policy and audit files live in the
Palette state directory as `agent-policy.json` and `agent-audit.jsonl` (0600 in
a 0700 directory; the audit rotates at 1 MiB to `.1`). Every tool call is
audited with the client's self-reported label and version (an audit label, not
identity), method, capability, decision, outcome and target or error; denied
calls return JSON-RPC `-32001` and approval prompts show the client label and a
warning. Policy mutation is local CLI only and is never exposed over the socket
or MCP.

`palette mcp` runs the stdio MCP server exposing `palette_search`,
`palette_action`, `palette_clipboard`, `palette_theme`, `palette_snippets`,
`palette_bookmarks`, `palette_webapps`, `palette_cron` and read-only
`palette_agent` (`op: list|audit`, optional `limit`); policy mutation is not an
MCP tool. See [PROVIDERS.md](PROVIDERS.md#6-plugins-and-the-palette-cli-v3)
for details.

### Agent skills and MCP

Palette bundles two agent skills under `Resources/Skills/` (also installed in
the app bundle at `Palette.app/Contents/Resources/Skills/`): `palette` for the
`palette` CLI, socket, MCP tools and agent operations policy, and
`palette-plugin` for scaffolding, testing, validating and installing plugins.
Manage them with the helper:

```sh
HELPER=Palette.app/Contents/Helpers/palette
$HELPER skills list                 # palette, palette-plugin
$HELPER skills path                 # bundled skills directory
$HELPER skills install palette palette-plugin   # copies both into ~/.agents/skills
$HELPER skills install palette --dir ~/.agents/skills --force
```

`skills install` takes one or more skill names and copies them into `--dir`
(default `~/.agents/skills`, or `PALETTE_AGENT_SKILLS_DIR` when set), refusing
to replace an existing skill unless `--force` is passed; it runs locally without
the app. `skills list` prints `name - description` lines from each bundled
`SKILL.md`; `skills path` prints the bundled skills directory. Point your agent
at the installed directory (for example `~/.agents/skills/palette/SKILL.md`),
or use `--dir ~/.config/opencode/skills` for OpenCode or
`--dir ~/.claude/skills` for Claude Code. The bundled
[Resources/Skills/README.md](Resources/Skills/README.md) lists the agent
directories.

To use Palette's MCP server from an agent, add it as a stdio server running the
helper with the `mcp` subcommand. The bundled `palette` skill has the same
configs:

**OpenCode** (`~/.config/opencode/opencode.jsonc` or project `opencode.json`):

```json
{
  "mcp": {
    "palette": {
      "type": "local",
      "command": ["/Applications/Palette.app/Contents/Helpers/palette", "mcp"],
      "enabled": true
    }
  }
}
```

**Claude Code** (project `.mcp.json`, or
`claude mcp add --scope user palette -- /Applications/Palette.app/Contents/Helpers/palette mcp`):

```json
{
  "mcpServers": {
    "palette": {
      "type": "stdio",
      "command": "/Applications/Palette.app/Contents/Helpers/palette",
      "args": ["mcp"]
    }
  }
}
```

**Codex** (`~/.codex/config.toml` or a trusted project `.codex/config.toml`):

```toml
[mcp_servers.palette]
command = "/Applications/Palette.app/Contents/Helpers/palette"
args = ["mcp"]
```

A generic stdio MCP client uses command
`/Applications/Palette.app/Contents/Helpers/palette`, args `["mcp"]` and
newline-delimited JSON-RPC 2.0. The server exposes `palette_search`,
`palette_action`, `palette_clipboard`, `palette_theme`, `palette_snippets`,
`palette_bookmarks`, `palette_webapps`, `palette_cron` and read-only
`palette_agent`; mutating calls need local approval and denied calls return
`-32001`. Palette must be running for socket-backed calls. Adjust the command
path if Palette lives elsewhere (use `build/Palette.app/Contents/Helpers/palette`
for a local build).

### Legacy command providers

Legacy `provider.toml` command providers are still supported through a
translation shim in the plugin host: any executable speaking newline-delimited
JSON over stdin/stdout, discovered from `~/.config/palette/providers/<id>/provider.toml`.
A complete Python example ships in `Resources/Examples/hello`. The old
`engine = "paths"` `provider.toml` format is rejected with a migration
diagnostic; use the bundled files plugins or a command provider instead.

```toml
# ~/.config/palette/providers/hello/provider.toml
id = "hello"
name = "Hello"
trigger = "hello"
command = ["./hello.sh"]
timeout_ms = 1000
```

A user plugin or provider with the same `id` as a bundled one overrides it.
Plugins are discovered from `~/.config/palette/plugins`; legacy providers from
`~/.config/palette/providers`. Palette reloads manifests automatically when
they change, and `⌘R` forces a full reload.

## Development

```sh
swift build
swift test
make e2e           # end-to-end flows against build/Palette.app
make run
make debug-app     # build and launch Palette Debug.app
```

`make debug-app` builds `build/Palette Debug.app` with its own bundle id
(`dev.myleshen.palette.debug`) and its own config and state under
`~/Library/Application Support/Palette Debug`, then opens it through
LaunchServices. A debug run never reads or writes the installed app's files, and
permission prompts attribute to **Palette Debug** rather than the terminal that
started it. `make debug` is the same target.

Layout:

```
Sources/PaletteCore        models, config, theme, query, ranking, storage contracts
Sources/PalettePathEngine  native walker, SQLite snapshot cache, FSEvents watcher, path ranker
Sources/PalettePlatform    macOS services: hotkey, panel, clipboard, launch
Sources/PaletteProviders   native providers (clipboard, apps, linkwarden, cron, …)
Sources/PaletteRuntime     manifests, plugin host and legacy command shim
Sources/PalettePluginSDK   NDJSON JSON-RPC plugin server/client helpers
Sources/BitwardenPlugin*   bundled Bitwarden plugin core and executable
Sources/GitHubPlugin*      bundled GitHub plugin core and executable
Sources/FilesPlugin*       bundled files plugin core and executable
Sources/SnippetsPlugin*    bundled snippets plugin core and executable
Sources/ThemePlugin*       bundled theme plugin core and executable
Sources/CapturePlugin*     bundled capture plugin core and executable
Sources/PaletteCLI         headless palette helper (packaged as Helpers/palette)
Sources/PaletteApp         SwiftUI/AppKit shell
Tests/                     unit, conformance, socket/CLI/MCP and integration tests
```

## Troubleshooting

**Nothing happens on the hotkey.** Another app may own it. Change `hotkey` in
`config.toml`, or quit the conflicting app.

**File results are stale.** The file index refreshes in the background when
FSEvents reports a change (debounced to one walk per quiet second) and at most
every `refresh_interval` seconds (default 300). The last snapshot is kept in
SQLite under the cache directory for 24 h. Use `⌘R` to force a reload.

**Paste does nothing.** Grant Accessibility in System Settings → Privacy &
Security → Accessibility, then relaunch.

**A provider's tool is not found.** GUI apps do not inherit your shell `PATH`.
Palette probes `/opt/homebrew/bin`, `/usr/local/bin`, and `~/.local/bin`; if
your tools live elsewhere, set `tools_path` in `config.toml`.

**A provider misbehaves.** Check `~/.local/state/palette/logs/palette.log` and
the provider's stderr in the same log. Settings → Plugins lists plugin status
and diagnostics; `palette plugins validate <dir>` and `palette plugins list`
check manifests and effective selections from the CLI.

## License

Palette is released under the [MIT License](LICENSE). © 2026 Myleshen.
