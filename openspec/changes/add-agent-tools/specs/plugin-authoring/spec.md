# Plugin Authoring Specification

## ADDED Requirements

### Requirement: Plugin scaffolding

`palette plugins new <id> [--name NAME] [--template python|swift]
[--dir PARENT_DIR] [--force]` SHALL scaffold a plugin directory with a valid
`plugin.toml`, an executable `main.py` or Swift template wrapper, and a README,
validate the manifest, default the parent to the plugins directory, refuse an
existing directory unless `--force` is passed, and SHALL NOT install or launch
the plugin.

#### Scenario: Scaffold a Python plugin

- **WHEN** the user runs `palette plugins new com.example.demo --name Demo --template python`
- **THEN** the directory contains a valid `plugin.toml`, executable `main.py` and README, and validation passes

#### Scenario: Scaffold a Swift plugin

- **WHEN** the user runs `palette plugins new com.example.demo --template swift --dir ~/dev`
- **THEN** the plugin directory is created under `~/dev` with a Swift template wrapper and valid manifest

#### Scenario: Existing directory refused

- **WHEN** the target directory already exists and `--force` is not passed
- **THEN** the command fails without overwriting files

#### Scenario: Scaffold does not install

- **WHEN** scaffolding succeeds
- **THEN** no plugin is installed into the running app or launched

### Requirement: Plugin test harness

`palette plugins test <path> [--query TEXT] [--action ID] [--allow PERM]...
[--timeout SECONDS]` SHALL run locally without the app, validate the manifest,
run the plugin handshake plus search and invoke, report declared versus granted
permissions, default-deny host service calls with `-32001`, use a temporary
`PALETTE_CONFIG_DIR`, never touch `plugins.db`, real config or secrets, and
bound output and runtime.

#### Scenario: Harness runs search

- **WHEN** the user runs `palette plugins test ./demo --query hello`
- **THEN** the harness completes the handshake, prints the search rows and reports declared versus granted permissions

#### Scenario: Host call denied by default

- **WHEN** the plugin calls a host service such as `writeClipboard` without `--allow clipboard`
- **THEN** the host responds with `-32001` and reports the denied permission

#### Scenario: Permission granted for the run

- **WHEN** the user passes `--allow clipboard`
- **THEN** the harness grants `clipboard` for that run and reports it as granted

#### Scenario: Isolated from real data

- **WHEN** the harness starts the plugin
- **THEN** the plugin receives a temporary `PALETTE_CONFIG_DIR` and `plugins.db`, real config and secrets are not touched

#### Scenario: Timeout and output bounds

- **WHEN** the plugin hangs or floods output beyond the limit
- **THEN** the harness stops it within `--timeout` and truncates output

### Requirement: Existing plugin validation and installation

`palette plugins validate` and `palette plugins install` SHALL keep their
existing local validation, diagnostics, install, `--ref` and `--force`
behaviour.

#### Scenario: Validate still works

- **WHEN** the user runs `palette plugins validate <dir>` on an invalid manifest
- **THEN** it prints diagnostics and exits non-zero as before
