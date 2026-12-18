# e2e-testing Specification

## Purpose

Local verification harnesses for Palette: the live app/desktop harness and the provider scale suite. They run on demand outside CI and prove real rendered behaviour, palette contrast, provider performance and cleanup without touching the user's real data.

## Requirements

### Requirement: Local-only live harness

Palette SHALL provide an opt-in local harness (`make e2e-live` →
`Scripts/e2e-live.sh`) that drives the built app in one scripted launch against
a sandbox home/config/state/cache, exercises real kitty, Neovim/Neovide, fish,
Starship and zellij instances, and never runs in CI or touches the user's real
configs or sessions. It SHALL print a per-check PASS/FAIL/SKIP summary, exit
non-zero when any check fails, and be safe to re-run.

#### Scenario: One scripted launch

- **WHEN** `make e2e-live` runs
- **THEN** Palette is launched once in script mode and the harness prints one PASS/FAIL line per check plus a total summary

#### Scenario: Sandboxed config and cleanup

- **WHEN** the harness applies palettes or runs provider queries
- **THEN** every generated file and config include stays under the sandbox home and the real user configs remain unchanged

#### Scenario: Re-run is safe

- **WHEN** the harness runs a second time with the same persistent session
- **THEN** it reuses the dedicated session, answers all waits, and leaves no Palette or Neovide process running

### Requirement: Dedicated zellij session

The harness SHALL use a persistent zellij session named `palette-testing-local`
with a live tab containing a Neovim pane and a fish + Starship prompt pane
under zellij's tab/status bars. It SHALL create the session when missing,
reuse a healthy one across runs, and recreate only `palette-testing-local` when
unhealthy. The harness SHALL never switch the theme of, attach to, or delete
the user's own zellij sessions (`Palette`, `Work`, `Scratchpad`, etc.).

#### Scenario: Session layout

- **WHEN** the live session is created or reused
- **THEN** `palette-testing-local` has a live tab with prompt and editor terminal panes and Bars are present

#### Scenario: Theme reload allowlist

- **WHEN** `PALETTE_ZELLIJ_SESSIONS=palette-testing-local` is set and Palette applies a palette
- **THEN** the zellij theme switch targets only `palette-testing-local`, and the harness verifies the user's session list is unchanged before and after

#### Scenario: Default reload behaviour is unchanged

- **WHEN** `PALETTE_ZELLIJ_SESSIONS` is unset
- **THEN** a zellij theme apply still switches every running session

### Requirement: Palette-generated files and contrast contract

The harness SHALL verify that `palette.json`, `kitty.conf`, `nvim.lua`,
`fish.fish`, `zellij.kdl`, `starship-theme.toml` and the sandbox managed
includes agree on the applied palette. It SHALL verify the selection band
contrasts with the background at 2.0:1 or more, selection text clears 4.5:1,
curated themes and Vivid clear the ANSI readability/distinctness gates, and
each sandbox config carries exactly one managed block.

#### Scenario: Selection band is visible

- **WHEN** a theme or wallpaper palette is checked
- **THEN** `selection_bg` on `bg` is at least 2.0:1 and `selection_fg` on `selection_bg` is at least 4.5:1 in the generated and live state

#### Scenario: Generated files agree

- **WHEN** a palette is applied with all phase-one targets enabled
- **THEN** kitty, nvim, fish, zellij and Starship files carry the same background, foreground, ANSI slots and selection pair

### Requirement: Live application checks and reload

The harness SHALL verify live state against the applied palette: Neovim
highlights through a `--listen` socket, kitty colours through its remote
control, fish sourced colour variables and `STARSHIP_CONFIG`, Starship's own
module renderer, and the zellij prompt/session. Applying a second theme while
the live processes run SHALL change the palette without restarting those
processes.

#### Scenario: Second theme recolours live apps

- **WHEN** a second theme is applied while the Neovim pane, Neovide, kitty window and fish session are alive
- **THEN** live Neovim highlights and kitty colours match the second palette, they differ from the first palette, and the Neovim/Neovide/kitty processes keep the same PIDs

#### Scenario: Live Neovim selection

- **WHEN** the live Neovim state is queried after an apply
- **THEN** Normal, Visual, VisualNOS, syntax and diagnostic highlight groups match the generated palette roles and the Visual band contrast cleared the floor

### Requirement: Vivid contract verification

The harness SHALL apply a fixed wallpaper fixture in Faithful and Vivid via a
script hook and verify `palette.json` records each variant, Vivid differs from
Faithful with higher mean saturation and no lower minimum ANSI contrast, Vivid
keeps a dark background with no pastel-white washout, and both pass the
selection contrast floors. Assertions SHALL target this contract rather than a
fixed hex set.

#### Scenario: Vivid versus Faithful

- **WHEN** the wallpaper fixture is applied Faithful then Vivid
- **THEN** the Vivid ANSI slots are distinct, more saturated than Faithful, clear 4.4:1 against the background, and the generated and live files update for both applies

### Requirement: Window capture

When Screen Recording is granted to Palette, the harness SHALL capture the
live screen through Palette's own `/usr/sbin/screencapture` child, crop the
kitty and Neovide windows by PID, and sample the pixels for the selection
band, syntax colours and Vivid washout. Palette SHALL be launched through
LaunchServices so TCC attributes the capture correctly.

#### Scenario: Captures available

- **WHEN** the app has Screen Recording permission and the kitty/Neovide windows are on screen
- **THEN** the harness crops each window by PID and asserts the selection band is present with at least 2:1 contrast and syntax colours appear

### Requirement: TCC-denied capture fallback

When Screen Recording is not granted effectively, capture hooks SHALL write a
`.tcc-blocked` marker without failing the script or produce blank frames. The
harness SHALL detect blank captures, print an explicit TCC-BLOCKED SKIP, and
rely on generated-file and live state checks.

#### Scenario: TCC denied

- **WHEN** Screen Recording is not granted effectively to Palette (hook marker or all-black captures)
- **THEN** the harness reports TCC-BLOCKED explicitly and does not fail solely for missing content

### Requirement: Provider smoke matrix

A separate provider matrix script SHALL drive the launcher through provider
queries in the same Palette launch and assert expected rows or section labels
from dumps for apps, files/edit, clip, emoji, calc, atlas, theme, bookmarks,
cheatsheets, web, port and zj. Providers needing credentials or network SHALL
be skipped with a visible reason; the matrix SHALL be data-driven so it can
grow.

#### Scenario: Provider rows appear

- **WHEN** the matrix queries `/calc 2+2*3`, `/emoji heart`, `/theme catppuccin`, `/bookmark palette`, `/cheat e2e`, `/web example.com` and `/zj palette-testing-local`
- **THEN** each dump contains a matching row from the expected provider or section

#### Scenario: Credential and missing providers are named

- **WHEN** the matrix runs
- **THEN** `/gh` and the unregistered `prts` trigger are reported as SKIP with a reason rather than failing silently

### Requirement: Test-only script hooks

The script grammar SHALL expose only test-oriented hooks needed by the live
harness: `wait_file=<path>[;timeout=<s>]` to synchronize phases,
`theming_wallpaper=<faithful|vivid>[@<fixture>]` to apply a wallpaper variant
from a fixture, `live_capture_screen=<path>` and
`live_capture_window=<owner|pid:N|pidfile:path>|<title>|<path>`. These hooks
SHALL be documented in `TESTING.md` and remain inert outside script mode.

#### Scenario: Synchronized phases

- **WHEN** the script reaches `wait_file=<path>` and the harness has not created that path yet
- **THEN** the script waits up to the timeout before continuing and records a script failure on timeout

#### Scenario: Window lookup by PID file

- **WHEN** `live_capture_window=pidfile:<path>||<output>` runs after the harness writes a launched app's PID
- **THEN** the hook captures the on-screen window owned by that PID, falling back to a screen rectangle if window-id capture is refused

### Requirement: Provider scale test coverage

`swift test` SHALL include a provider scale suite that runs every list-style
provider against at least 1000 entries from a shared temp fixture workspace,
asserts its result count or documented cap, exercises a filtering/ranking path,
and measures cold versus cached query time with loose CI-safe budgets.

#### Scenario: Shared 1000-entry fixtures

- **WHEN** `ProviderScaleTests` runs
- **THEN** one temp workspace is built once per run with 1000-entry fixtures
  for paths, clipboard, git, GitHub, Atlas, emoji, themes, bookmarks, snippets,
  commands, external NDJSON, apps, SSH, cheatsheets, screenshots, port, Docker,
  Zellij, Bitwarden and projects, and removed when the class finishes

#### Scenario: Every provider reaches its expected rows

- **WHEN** each provider test queries its fixture
- **THEN** it asserts the expected row count or cap and a filtering or ranking
  result from the full fixture set

#### Scenario: Cached second query

- **WHEN** a shell-out provider with a 150 ms fake command is queried twice
- **THEN** the first query pays the command latency and the second returns from
  its snapshot in single-digit milliseconds

### Requirement: Registry scale deadlines

The scale suite SHALL register the scale providers, allowlist them for plain
queries, and verify registry search stays inside the 300 ms global deadline
with zero timed-out providers and every bound `/trigger` search stays inside
the 10 s bound deadline.

#### Scenario: Global search inside the deadline

- **WHEN** the scale registry answers an empty query and a text query
- **THEN** both finish within the 300 ms deadline plus loose scheduling slack
  and report no timed-out providers

#### Scenario: Bound searches inside ten seconds

- **WHEN** the scale registry answers each bound `/trigger` query
- **THEN** every query returns rows within 10 s

### Requirement: Local app-level scale harness

Palette SHALL provide an opt-in local harness (`make e2e-scale` →
`Scripts/e2e-scale.sh`) that launches the built app bundle against a sandbox
home and 1000-entry seeded data, and prints a per-provider PASS/FAIL/SKIP table
with returned rows and wall time.

#### Scenario: Per-provider scripted assertions

- **WHEN** `make e2e-scale` runs each provider case
- **THEN** Palette runs with a `PALETTE_SCRIPT` that queries the provider, waits
  for the expected rows or title, asserts the minimum, and writes a dump and
  snapshot

#### Scenario: Credential provider is skipped visibly

- **WHEN** the Bitwarden case needs an interactive unlock
- **THEN** the harness prints SKIP with a reason instead of failing silently

#### Scenario: Harness failure exits non-zero

- **WHEN** any provider assertion, leak check or isolation check fails
- **THEN** the harness reports FAIL and exits non-zero

### Requirement: Scale harness isolation and cleanup

The scale harness SHALL isolate the app with `CFFIXED_USER_HOME`, `HOME`,
`PALETTE_HOME`, `PALETTE_CONFIG_DIR`, `PALETTE_STATE_DIR`, `PALETTE_CACHE_DIR`,
`PALETTE_SUPPORT_DIR` and fake binaries first on `PATH`, and SHALL prove no
leaks.

#### Scenario: Nothing leaked

- **WHEN** a successful run finishes
- **THEN** no Palette process or fake child survives, real config/SSH/Atlas/
  devx files match their before-run checksums, and the sandbox temp directory
  is removed unless `PALETTE_E2E_SCALE_KEEP=1` keeps it
