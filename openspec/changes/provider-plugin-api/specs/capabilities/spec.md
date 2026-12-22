## ADDED Requirements

### Requirement: Plugin protocol version

A plugin SHALL exchange newline-delimited JSON-RPC 2.0 messages over standard
input and output, and SHALL declare an integer protocol version. Palette SHALL
refuse a plugin whose version it does not implement, SHALL name the required
version, and SHALL keep the plugin installed but not searched.

#### Scenario: Compatible plugin

- **WHEN** a plugin declares protocol `1` and the manifest declares protocol `1`
- **THEN** Palette completes the handshake and routes the plugin's triggers to it

#### Scenario: Incompatible plugin

- **WHEN** a plugin declares protocol `2`
- **THEN** Palette answers with the unsupported-protocol error, does not send a
  query, and lists the plugin as incompatible with the version it requires

### Requirement: Plugin manifest validity

Palette SHALL validate a plugin manifest before running anything. Identity,
version, protocol, entry argv, capabilities, triggers, permissions and
requirements SHALL be checked. A manifest with an error SHALL never run and
SHALL appear as a diagnostic that names the offending field; an unknown key
SHALL only warn.

#### Scenario: Invalid capability

- **WHEN** a manifest declares a capability Palette does not implement
- **THEN** the plugin does not start and Settings → Plugins shows the field and
  the unknown name

#### Scenario: Validation from the CLI

- **WHEN** the user runs `palette plugins validate` on a directory
- **THEN** every diagnostic prints on its own line and the command exits
  non-zero when any of them is an error

### Requirement: Capability declarations

A plugin SHALL declare each capability it implements and MAY declare one or more
triggers per capability. Palette SHALL route a declared trigger to the plugin
that declares it, and SHALL route a capability's generic trigger to the selected
implementation of that capability rather than to a fixed integration.

#### Scenario: Declared trigger

- **WHEN** a plugin declares the `passwords` capability with trigger `pw`
- **THEN** typing `/pw` queries that plugin

#### Scenario: Multiple declared triggers

- **WHEN** a plugin declares the `passwords` capability with triggers `bw`,
  `bwu`, `bwt`, `bwn` and `bwo`
- **THEN** every one of those triggers is accepted and routed to that plugin

#### Scenario: Multiple codehost triggers

- **WHEN** a plugin declares the `codehost` capability with triggers `gh`,
  `ghp`, `ghi`, `gha`, `ghn`, `ghr` and `ghb`
- **THEN** every one of those triggers is accepted and routed to that plugin

#### Scenario: Generic trigger without an implementation

- **WHEN** a capability has no installed or enabled implementation and the user
  types its generic trigger
- **THEN** the list shows one row that names the capability and says what to
  install, instead of an empty list

### Requirement: Generic capability triggers

Palette SHALL own one generic trigger per capability: `passwords` (`pw`),
`codehost` (`code`), `clipboard` (`clip`), `appindex` (`apps`), `files`
(`files`), `snippets` (`snip`), `capture` (`cap`) and `theme` (`theme`). Each
SHALL route to the selected eligible implementation, or to the kernel provider
for `clipboard` and `appindex`.

#### Scenario: Plugin capability triggers

- **WHEN** the user types `/pw`, `/code`, `/files`, `/snip`, `/cap` or `/theme`
- **THEN** each query routes to the selected implementation for that capability

#### Scenario: Kernel capabilities

- **WHEN** the user types `/clip` or `/apps`
- **THEN** the kernel clipboard or app index provider answers

### Requirement: Bundled plugin coverage

Palette SHALL ship first-party JSON-RPC plugins: `bitwarden` (`passwords`:
`bw`, `bwu`, `bwt`, `bwn`, `bwo`), `github` (`codehost`: `gh`, `ghp`, `ghi`,
`gha`, `ghn`, `ghr`, `ghb`), `neo`/`neof` (`files`: `edit`/`editf`), `snip`
(`snippets`: `snip`), `theme` (`theme`: `theme`) and `shot`/`rec` (`capture`:
`shot`/`rec`). Clipboard, app index, `/shots` and `/ocr` SHALL stay in the kernel.

#### Scenario: Bundled triggers

- **WHEN** the user types `/bwt`, `/ghb`, `/editf`, `/snip`, `/theme`, `/shot`
  or `/rec`
- **THEN** the matching bundled plugin answers

#### Scenario: Capture plugin tie

- **WHEN** both bundled capture plugins implement `capture` with equal priority
  and no selection or preference is configured
- **THEN** `/cap` routes to `rec`, and selecting `shot` in `[capabilities]` or
  `[plugins.prefer]` routes `/cap` to `shot`

### Requirement: Capture capability boundary

Capture plugins SHALL expose only `capture.begin`, `capture.stop`, `capture.list`
and `capture.open` plus row search and actions. Palette SHALL keep capture UI,
Screen Recording permission, display choice, annotator, recording options,
control bar, boundary overlay and OCR in the kernel, and `/shots` and `/ocr`
SHALL remain kernel providers.

#### Scenario: Capture action asks the kernel

- **WHEN** the user activates a `/shot` or `/rec` row
- **THEN** the plugin calls the capture host service and the kernel runs the
  capture UI and permission checks

#### Scenario: Capture listing shape

- **WHEN** `capture.list` returns rows
- **THEN** each row carries `kind`, `path` and optional `durationMs`, and
  `capture.open` opens a path through the kernel

### Requirement: Capability selection and fallback

Palette SHALL select one implementation per capability from
`[capabilities] <capability> = "<plugin-id>"` or the Settings → Plugins picker.
When the selected plugin is unavailable Palette SHALL fall back to the next
eligible implementation and show a row naming it and the reason; the kernel
SHALL keep serving `clipboard` and `appindex` generic triggers.

#### Scenario: Selected implementation routes the generic trigger

- **WHEN** the `passwords` capability selects `sh.1password` and the user types
  `/pw github`
- **THEN** the query goes to `sh.1password` with capability `passwords` and
  trigger `pw`
- **AND** switching the selection changes where `/pw` routes without editing
  the trigger

#### Scenario: Selected implementation disabled

- **WHEN** `[capabilities] passwords = "sh.1password"` and `sh.1password` is
  disabled while `bitwarden` is installed
- **THEN** `/pw` routes to `bitwarden`
- **AND** a visible row says `sh.1password is disabled — using bitwarden`
- **AND** a diagnostic records the fallback

#### Scenario: Fallback ordering

- **WHEN** the explicit selection is unavailable and several plugins implement
  the capability
- **THEN** `[plugins] prefer` (keyed by trigger or capability) wins, then higher
  `priority`, then the lexicographically smaller plugin id

#### Scenario: Two plugins claim one trigger

- **WHEN** two installed plugins declare the same trigger and no preference is
  configured
- **THEN** the higher-priority plugin answers, the lexicographically smaller id
  breaks a tie, the loser stays installed and listable, and a diagnostic names
  both

#### Scenario: Kernel fallback

- **WHEN** no plugin implements `clipboard` or `appindex` and the user types
  `/clip` or `/apps`
- **THEN** the kernel clipboard or app index provider answers, as it did before
  plugins existed


### Requirement: Permission consent

Palette SHALL show the permissions a plugin declares the first time that plugin
is used, SHALL record the answer per plugin version, and SHALL allow the answer
to be changed later in Settings → Plugins. A call to a service the user denied
SHALL fail with the permission-denied error and a visible explanation, never
with an empty result.

#### Scenario: Granting clipboard access

- **WHEN** a plugin first calls a clipboard operation and the user allows it
- **THEN** the call succeeds and later calls do not prompt for that version

#### Scenario: Denied permission

- **WHEN** the user denies `notify` and the plugin sends a notification
- **THEN** nothing is shown as if it succeeded, the error is logged, and the
  plugin's row reports that the permission was denied

### Requirement: Keyed secrets

Palette SHALL store plugin secrets per plugin and key, SHALL require the matching
`secret.<key>` permission before reading or writing one, and SHALL NOT pass a
secret in a plugin's command-line arguments. A secret SHALL reach the
environment only when the manifest maps an environment name to a granted key.

#### Scenario: First secret read

- **WHEN** a plugin calls `secret.get` for a key it declared and the user grants
  it
- **THEN** the value is returned to that plugin only

#### Scenario: Undeclared key

- **WHEN** a plugin calls `secret.get` for a key it did not declare
- **THEN** the call fails with the permission-denied error and no value

### Requirement: Streamed results

A plugin SHALL be able to send rows for one query in several messages and to end
the stream explicitly or with an error. Partial rows SHALL appear in the list
without waiting for the end of the query, and the selected row SHALL stay
selected when later rows arrive.

#### Scenario: Partial rows

- **WHEN** a plugin sends three rows with `partial` true and a fourth with
  `partial` false
- **THEN** the first three are visible before the last arrives

#### Scenario: Failure after rows

- **WHEN** a plugin sends rows and then an error for the same query
- **THEN** the rows stay visible and the error is reported without clearing them

### Requirement: Plugin lifecycle

Palette SHALL start a plugin lazily, stop it when idle, restart it with backoff
after a crash, reload it when its manifest changes, and honour enable, disable
and version-pin configuration. A plugin that fails repeatedly SHALL be marked
degraded with a reason instead of disappearing.

#### Scenario: Disabled plugin

- **WHEN** a plugin is disabled
- **THEN** it does not start, its trigger reports that the capability is
  unavailable, and its settings remain editable

#### Scenario: Lazy and disabled status labels

- **WHEN** an enabled plugin has not spawned yet or has exited idle
- **THEN** Settings → Plugins and `palette plugins list` show `on demand`; while
  its process is running they show `ready`, and a disabled plugin shows
  `disabled`

#### Scenario: Live plugin status refresh

- **WHEN** a plugin's status changes while Settings → Plugins is open
- **THEN** the row updates in place without reopening or rebuilding the Settings
  window

#### Scenario: Permission decision state

- **WHEN** a plugin declares permissions
- **THEN** Settings → Plugins lists each permission in plain English with its
  current decision (Allowed, Denied, Allowed for this session, or Not requested
  / asks on first use), shows Allow permissions only while not all declared
  permissions are allowed, shows Reset permissions only when a stored or session
  decision exists, and updates the row after either action

#### Scenario: Manifest change

- **WHEN** an installed plugin's manifest changes on disk
- **THEN** Palette reloads it without a restart and keeps the rest of the
  plugins running

### Requirement: Headless plugin validation and git install

Palette SHALL ship a headless `palette` helper (built as `PaletteCLI`, packaged
at `Palette.app/Contents/Helpers/palette`) whose `plugins validate [path]` and
`plugins install git+<url> [--ref <branch|tag>] [--force]` commands run without
the app. Validation SHALL print one diagnostic per line and exit non-zero on
errors; install SHALL shallow-clone, validate, refuse an existing id unless
`--force`, and atomically move the plugin into
`$XDG_CONFIG_HOME/palette/plugins/<id>/`.

#### Scenario: Validate without the app

- **WHEN** the user runs `palette plugins validate <dir>` while Palette is not running
- **THEN** it checks `plugin.toml` locally, prints diagnostics and exits
  non-zero only on errors

#### Scenario: Install from git

- **WHEN** the user runs `palette plugins install git+file:///path/to/repo`
- **THEN** the plugin is cloned, validated, installed under the user plugins
  directory without `.git`, and an existing id is refused unless `--force`

### Requirement: Socket CLI and MCP clients

While running, Palette SHALL listen on
`$XDG_STATE_HOME/palette/palette.sock` (socket 0600, directory 0700) speaking
NDJSON JSON-RPC 2.0. The `palette` helper SHALL provide `search`, `action`,
`watch`, `plugins list|enable|disable` and `mcp`; every socket command SHALL
exit 2 with `Palette is not running` when the app is not running and SHALL NOT
launch the GUI. MCP tools `palette_search`, `palette_action`,
`palette_clipboard` and `palette_theme` SHALL map onto socket methods.

#### Scenario: App not running

- **WHEN** the user runs `palette search "x"` with Palette closed
- **THEN** the command prints `Palette is not running` and exits 2

#### Scenario: Search matches the panel

- **WHEN** the user runs `palette search "github pr" --json --trigger ghp` with
  Palette running
- **THEN** the helper returns the same rows in the same order as the panel

#### Scenario: MCP tools

- **WHEN** an MCP client calls `tools/list` on `palette mcp`
- **THEN** the server lists `palette_search`, `palette_action`,
  `palette_clipboard` and `palette_theme`
