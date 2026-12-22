## MODIFIED Requirements

### Requirement: Capture policy

The clipboard monitor SHALL record a new pasteboard item only when it is not
marked concealed or transient and the frontmost app is not in
`[clipboard] ignored_apps`. Defaults SHALL include 1Password, Bitwarden
desktop, Apple Passwords and Keychain Access. A concealed or transient mark
SHALL win over the ignore list, and the ignore list SHALL win over an unmarked
copy. An invalid non-array `ignored_apps` SHALL report an error and keep the
defaults.

#### Scenario: Password manager copy

- **WHEN** a copy is marked concealed by any app
- **THEN** no history row is written

#### Scenario: Ignored app

- **WHEN** the frontmost bundle id is in `ignored_apps` and the copy is unmarked
- **THEN** no history row is written

#### Scenario: Default password managers

- **WHEN** `ignored_apps` is omitted and the frontmost app is 1Password, Bitwarden desktop, Apple Passwords or Keychain Access
- **THEN** the copy is not recorded

#### Scenario: Invalid ignored_apps type

- **WHEN** `[clipboard] ignored_apps` is not an array of strings
- **THEN** a config error is reported and the default ignore list remains in effect

#### Scenario: No frontmost app

- **WHEN** the frontmost bundle id is unavailable
- **THEN** the copy is recorded unless it is marked concealed or transient
