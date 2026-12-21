## ADDED Requirements

### Requirement: Linkwarden token storage

The Linkwarden API token SHALL be stored with AES-GCM in a user-only file under
Application Support using a random key kept outside the config directory, with
`0600` permissions. It SHALL never be written to config.toml, logs or history,
SHALL never be displayed again after saving, and `LINKWARDEN_TOKEN` SHALL
override the saved token for a process. The Ask key storage SHALL use the same
encrypted secret store and preserve its documented obfuscation caveat.

#### Scenario: Save and restart

- **WHEN** a token is saved then the app restarts
- **THEN** the token is read from the encrypted file and is not shown in Settings

#### Scenario: Environment override

- **WHEN** LINKWARDEN_TOKEN is set
- **THEN** provider requests use the environment token without rewriting the saved file

#### Scenario: Token excluded from config export

- **WHEN** config.toml or a backup is exported
- **THEN** it contains no Linkwarden token material or key file

#### Scenario: Corrupt secret file

- **WHEN** the encrypted token values or key cannot be read
- **THEN** writes are refused with a visible error and the unreadable file is preserved for recovery
