## ADDED Requirements

### Requirement: CI and release pipeline trust boundaries

Untrusted pull-request metadata SHALL NOT be interpolated directly into shell
commands. Release credentials SHALL be scoped to the release job, fail closed
when absent, and be removed after use. SSH SHALL verify GitHub's published host
keys with strict checking, and release tooling SHALL verify pinned tarball
integrity before execution.

#### Scenario: Crafted pull-request metadata

- **WHEN** a pull-request ref or event value contains shell metacharacters
- **THEN** the workflow passes it through a quoted environment variable rather than the script text

#### Scenario: Missing release credential

- **WHEN** `TAP_DEPLOY_KEY` is not configured
- **THEN** the release job fails before build or publish without printing the secret

#### Scenario: Host key mismatch

- **WHEN** the SSH host does not match GitHub's pinned host keys
- **THEN** the cask push is refused and the temporary key file is removed

#### Scenario: Pinned tool tampering

- **WHEN** the OpenSpec tarball fails its SHA-512 integrity check
- **THEN** the release check refuses to run it

### Requirement: Socket action trust boundary

A socket `action` request SHALL resolve rows only from host cache or panel
state; caller-supplied row fields and actions SHALL NOT be trusted or executed.
Executing actions SHALL be refused over the socket, and an `openPathWith` action
that creates a file SHALL be refused.

#### Scenario: Forged row action

- **WHEN** a client sends a row object with a crafted action that is not in the host cache
- **THEN** the request is refused and the crafted action never executes

#### Scenario: Executing action over socket

- **WHEN** a cached row exposes a `run` action and the client invokes it
- **THEN** the socket reports the action is not available and runs nothing

#### Scenario: Create action over socket

- **WHEN** a cached row's `openPathWith` action has `create = true`
- **THEN** the socket refuses the action

### Requirement: Plugin executing-action permission

A plugin row's executing actions (`run` and `openPathWith`) SHALL be accepted
only when the plugin declared and was granted the `terminal` permission for
that version; ungranted executing actions SHALL be dropped before display or
execution.

#### Scenario: Plugin without terminal grant

- **WHEN** a plugin row returns a `run` action but the plugin lacks a granted `terminal` permission
- **THEN** the action is dropped and cannot be invoked

#### Scenario: Plugin with terminal grant

- **WHEN** the plugin declared and the user granted `terminal`
- **THEN** its `run` and `openPathWith` actions remain available

### Requirement: Encrypted plugin secrets

Per-plugin secrets SHALL be stored in `plugins.db` sealed with AES-GCM using a
random 32-byte per-user key stored beside the database as `plugins.db.key`
with mode `0600`. Legacy plaintext rows SHALL be returned and sealed in place
when read. Losing the key file SHALL make sealed values unreadable rather than
silently returning plaintext.

#### Scenario: Writing a plugin secret

- **WHEN** a plugin writes a secret through the `secret` service
- **THEN** the database stores an encrypted value and the key file is `0600`

#### Scenario: Legacy plaintext row

- **WHEN** an existing database has a plaintext secret and it is read
- **THEN** the plaintext value is returned and the stored row is sealed in place

#### Scenario: Missing key file

- **WHEN** the key file is missing while sealed rows exist
- **THEN** reading the secret fails with an error instead of returning a value

### Requirement: Default clipboard exclusions

The default clipboard ignore list SHALL exclude 1Password, Bitwarden desktop,
Apple Passwords and Keychain Access bundle identifiers. Concealed or transient
pasteboard marks SHALL still win over the ignore list.

#### Scenario: Default password-manager copy

- **WHEN** the config omits `ignored_apps` and the frontmost app is 1Password
- **THEN** the copy is not recorded

#### Scenario: User overrides ignore list

- **WHEN** `[clipboard] ignored_apps` sets an explicit array
- **THEN** the configured array replaces the default exclusions
