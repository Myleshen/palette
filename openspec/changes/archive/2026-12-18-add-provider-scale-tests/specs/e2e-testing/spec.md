## ADDED Requirements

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
