# Agent Tools Specification

## ADDED Requirements

### Requirement: Agent capability policy

Palette SHALL expose the agent capabilities `snippets.read`, `snippets.write`,
`bookmarks.read`, `bookmarks.write`, `webapps.read`, `webapps.write`,
`cron.read`, `cron.write` and `cron.run`. Read-only capabilities SHALL be
allowed by default; mutating and run capabilities SHALL require explicit
approval or a local grant. `deny` SHALL force denial and `revoke` SHALL clear
a grant or deny.

#### Scenario: Read-only capability default

- **WHEN** an agent calls a `snippets.read` or `cron.read` operation without a policy entry
- **THEN** the call is allowed without an approval prompt

#### Scenario: Mutating capability needs approval

- **WHEN** an agent calls `snippets.write` or `cron.run` with no grant or deny entry
- **THEN** Palette asks for Allow Once, Always Allow, Deny or Always Deny before running it

#### Scenario: Local deny wins

- **WHEN** `palette agent deny cron.run` is set and an agent calls `cron.run`
- **THEN** the call is denied with JSON-RPC `-32001` without an approval prompt

#### Scenario: Revoke clears a decision

- **WHEN** `palette agent revoke snippets.write` is run after a grant or deny
- **THEN** the next mutating call asks for approval again

### Requirement: Local policy commands

The local CLI SHALL provide `palette agent list [--json]`,
`palette agent allow|deny|revoke <capability>...` and
`palette agent audit [--limit N] [--json]`. Policy and audit files SHALL live
in the Palette state directory as `agent-policy.json` and `agent-audit.jsonl`
with file mode 0600 in a 0700 directory, and the audit log SHALL rotate at
1 MiB to `.1`.

#### Scenario: List shows decisions

- **WHEN** the user runs `palette agent list --json`
- **THEN** it prints the capabilities and their current allow, deny or prompt state

#### Scenario: Policy file permissions

- **WHEN** Palette or the CLI writes `agent-policy.json` or `agent-audit.jsonl`
- **THEN** the file is created with mode 0600 in a 0700 state directory

#### Scenario: Audit rotation

- **WHEN** the audit log reaches 1 MiB and a new entry is appended
- **THEN** the existing log rotates to `agent-audit.jsonl.1` and a fresh log starts

### Requirement: Approval prompt and denial semantics

An approval prompt SHALL show the self-reported client label, the capability
and a warning. Declining or a policy deny SHALL return JSON-RPC `-32001` and
SHALL NOT run the operation. Allow Once SHALL apply only to the current
session; Always Allow and Always Deny SHALL persist for the capability.

#### Scenario: Prompt shows client label

- **WHEN** a mutating call arrives from a client reporting label `agent` version `1.0`
- **THEN** the approval prompt displays that label and version with a warning

#### Scenario: Denied call returns -32001

- **WHEN** the user chooses Deny or Always Deny
- **THEN** the caller receives JSON-RPC error `-32001` and the data is unchanged

### Requirement: Agent audit log

Every agent tool call SHALL append an audit entry recording the self-reported
client label and version (an audit label, not identity), method, capability,
decision, outcome and target or error. The audit log SHALL be append-only from
the app and CLI and readable with `palette agent audit [--limit N] [--json]`.

#### Scenario: Allowed call is audited

- **WHEN** an agent successfully saves a snippet
- **THEN** the audit contains the client label/version, method, capability, allow decision, success outcome and target

#### Scenario: Denied call is audited

- **WHEN** an agent call is denied with `-32001`
- **THEN** the audit records the denial decision and error

### Requirement: Policy mutation is local only

Policy mutation SHALL be available only through the local `palette agent`
CLI. It SHALL NOT be exposed as a socket method or MCP tool, so an agent
cannot grant itself capabilities or alter the audit log.

#### Scenario: MCP has no policy mutation

- **WHEN** an agent lists MCP tools
- **THEN** only read-only `palette_agent` is present and no allow, deny or revoke tool exists

#### Scenario: Socket refuses policy mutation

- **WHEN** a client sends a policy mutation request over the Unix socket
- **THEN** the app refuses it and the policy is unchanged

### Requirement: Snippets app surface

Palette SHALL expose socket-backed `palette snippets list [--json]`,
`get <id>`,
`save [--id ID] --title TITLE (--text TEXT | --text-file PATH) [--keywords CSV] [--language LANG] [--json]`
and `delete <id>`, operating on `snippets.toml` through the running app.

#### Scenario: Save a snippet

- **WHEN** the user runs `palette snippets save --title Deploy --text "make deploy"`
- **THEN** the snippet is stored in `snippets.toml` and returned by `snippets list`

#### Scenario: App not running

- **WHEN** `palette snippets list` runs while Palette is closed
- **THEN** it exits 2 with `Palette is not running`

### Requirement: Bookmarks and web apps app surfaces

Palette SHALL expose socket-backed `palette bookmarks list`,
`add <name> <url> [--browser B] [--keywords CSV]`, `remove <url>`,
`palette webapps list`, `add <url> [--name NAME] [--shortcut SHORTCUT]` and
`remove <id>`, operating on `bookmarks.toml` and web apps in SQLite through the
running app.

#### Scenario: Add and remove a bookmark

- **WHEN** the user runs `palette bookmarks add Docs https://example.com --keywords docs`
- **THEN** the bookmark is stored in `bookmarks.toml` and can be removed by URL

#### Scenario: Add a web app

- **WHEN** the user runs `palette webapps add https://example.com --name Example`
- **THEN** the web app appears in `palette webapps list`

### Requirement: Cron app surface

Palette SHALL expose socket-backed `palette cron list`, `run <id>`,
`enable <id>`, `disable <id>` and `remove <id>` operating on `cron.toml` and
scheduled-script state through the running app.

#### Scenario: Disable a scheduled script

- **WHEN** the user runs `palette cron disable <id>`
- **THEN** the script is disabled in `cron.toml` and `palette cron list` shows it disabled

#### Scenario: Run a script now

- **WHEN** the user runs `palette cron run <id>` and approves the `cron.run` capability
- **THEN** the script runs immediately and the call is audited

### Requirement: MCP app and agent tools

The MCP server SHALL expose `palette_snippets`, `palette_bookmarks`,
`palette_webapps` and `palette_cron` with operations matching the CLI, plus
read-only `palette_agent` accepting `op: list|audit` and optional `limit`.
Denied operations SHALL return JSON-RPC `-32001`.

#### Scenario: Read audit over MCP

- **WHEN** an agent calls `palette_agent` with `op: audit` and `limit: 10`
- **THEN** it returns at most ten audit entries

#### Scenario: Denied MCP mutation

- **WHEN** an agent calls `palette_cron` to run a script and the user denies approval
- **THEN** the tool returns a `-32001` denial and nothing runs
