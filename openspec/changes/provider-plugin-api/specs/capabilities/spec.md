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
- **THEN** the plugin is not started and Settings → Plugins shows the field and
  the unknown name

#### Scenario: Validation from the CLI

- **WHEN** the user runs `palette plugins validate` on a directory
- **THEN** every diagnostic prints on its own line and the command exits
  non-zero when any of them is an error

### Requirement: Capability declarations

A plugin SHALL declare each capability it implements and MAY declare a trigger
per capability. Palette SHALL route a trigger to the plugin that declares it,
and SHALL route a capability's generic trigger to the selected implementation of
that capability rather than to a fixed integration.

#### Scenario: Declared trigger

- **WHEN** a plugin declares the `passwords` capability with trigger `pw`
- **THEN** typing `/pw` queries that plugin

#### Scenario: Generic trigger without an implementation

- **WHEN** a capability has no installed or enabled implementation and the user
  types its generic trigger
- **THEN** the list shows one row that names the capability and says what to
  install, instead of an empty list

### Requirement: Permission consent

Palette SHALL show the permissions a plugin declares the first time that plugin
is used, SHALL record the answer per plugin version, and SHALL allow the answer
to be changed later. A call to a service the user denied SHALL fail with the
permission-denied error and a visible explanation, never with an empty result.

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
- **THEN** it is not started, its trigger reports that the capability is
  unavailable, and its settings remain editable

#### Scenario: Manifest change

- **WHEN** an installed plugin's manifest changes on disk
- **THEN** Palette reloads it without a restart and keeps the rest of the
  plugins running
