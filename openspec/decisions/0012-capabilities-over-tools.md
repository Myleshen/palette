# 0012. Model capabilities, not one prefix per tool

- Status: proposed
- Date: 2026-11-29

## Context

Today each integration owns triggers: Bitwarden has `bw`, `bwu`, `bwt`, `bwn`,
`bwo`; the GitHub family has `gh`, `ghr`, `ghp`, `ghi`, `gha`, `ghn`. Triggers
are the integration's name, so a second password manager needs a second set of
triggers and the user has to relearn five words to do the same job. The
underlying work — list logins, copy a password, produce a TOTP — is identical.

The platform goal is that 1Password, Bitwarden or a local `pass` wrapper can be
swapped without the user changing habits, and that a plugin author implements one
role instead of a bespoke UI.

## Options considered

- **One prefix per tool (status quo, generalised).** `pw-bw`, `pw-1p`, `gh`,
  `gl`. Zero kernel knowledge of what a password is; the plugin owns everything.
  But verbs stay per-integration, plain-search ranking has no idea two plugins do
  the same job, and swapping tools is retraining. It also scales badly: eight
  capabilities × three tools is twenty-four triggers to keep distinct.
- **Generic capabilities with a user-selected implementation.** The kernel knows
  `passwords`, `codehost`, `clipboard`, `appindex`, `files`, `snippets`,
  `capture`, `theme`. Each has a fixed contract, a generic trigger and one
  selected implementation. Plugin-specific triggers remain allowed for
  compatibility and for capabilities a plugin extends.
- **Both, with capabilities as sugar over tool prefixes.** Two routing models to
  document, test and explain, and the kernel still needs to know the capability
  semantics for the second one.

## Decision

Capabilities. A capability fixes the operations, the row fields and the actions
(§4 of the RFC); the user picks the implementation; the trigger, keybinding and
row layout stay put when the implementation changes. A plugin declares one or
more capabilities and may keep its own trigger alongside the generic one, which
is how `bw`/`gh` survive the migration.

## Consequences

- The kernel gains a small vocabulary (eight capability names and their row
  fields). That is the price of stable triggers, and it is bounded: a new
  capability is a design decision, not a plugin feature.
- A capability contract has to be conservative. If it cannot express a
  provider's rows, the fix is a contract change reviewed in this repo, not a
  private escape hatch.
- Swapping a password manager is a setting, not a new prefix; plain search can
  rank two implementations of one capability without special cases.
- Two plugins can claim one trigger and one capability; precedence, disable and
  fallback must be defined and visible (RFC §6).
- Capability-specific UI (unlock rows, secret kinds, repo/ref badges) lives in
  the kernel once and is shared by every implementation.

## Links

- [ARCHITECTURE-PLUGINS.md §4](../../ARCHITECTURE-PLUGINS.md#4-capability-contracts)
- [0011](0011-plugin-transport-jsonrpc.md)
- [../changes/provider-plugin-api/specs/capabilities/spec.md](../changes/provider-plugin-api/specs/capabilities/spec.md)
