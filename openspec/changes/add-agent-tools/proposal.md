# Add agent tools, plugin authoring and prerelease branch tags

## Why

Agents connected to Palette could search and act, but they could not manage
snippets, bookmarks, web apps or scheduled scripts, and every new capability
would have bypassed the user's trust boundary. Plugin authors had to hand-write
manifests and smoke-test the wire protocol manually, and a beta built on an
unmerged PR branch could not be tagged because the release workflow only
accepted tags on `main` or `release-2.x`.

## What changes

- Add a local-only agent operations policy, approval prompts and append-only
  audit log for capabilities `snippets.read/write`, `bookmarks.read/write`,
  `webapps.read/write`, `cron.read/write` and `cron.run`. Read-only
  capabilities are allowed by default; mutating and run capabilities require
  explicit approval or a local `palette agent allow <capability>` grant, with
  `deny`, `revoke`, `list` and `audit` commands. Policy mutation is never
  exposed over the socket or MCP; denied calls return JSON-RPC `-32001`.
- Add socket-backed CLI and MCP surfaces for snippets, bookmarks, web apps and
  cron, plus a read-only `palette_agent` MCP tool.
- Add `palette plugins new` scaffolding and `palette plugins test` local test
  harness while leaving `plugins validate` and `plugins install` unchanged.
- Allow prerelease tags on any pushed `origin/*` branch so an unmerged beta PR
  branch can be tagged and released; stable tags still require `main` or
  `release-2.x`. Prereleases record track `beta`, update only `palette@beta`
  and never set GitHub's latest release. The release approval policy is:
  prereleases may be published automatically without prior approval; stable
  releases are never published or promoted without Myleshen's explicit approval
  in that turn, including bug fixes; new features and major rewrites go through
  beta first, then stable only after explicit approval; bug fixes may go
  straight to stable only after explicit approval. Add the new test suites to
  the CI smoke filter.
- Bump the version to `3.1.0-beta.1` (`CFBundleVersion` 105), update the plugin
  host fallback version, and document the release in `CHANGELOG.md`, `README.md`,
  `PROVIDERS.md` and the bundled agent skills.

## Out of scope

- Exposing policy mutation over the socket or MCP, or changing the plugin wire
  protocol.
- Changing the Homebrew cask names, stable release monotonic guards, build
  provenance, attestation or post-release smoke verification.
- Editing or archiving existing active OpenSpec changes.

## Capabilities

### New Capabilities

- `agent-tools`: local agent operations policy, approvals, audit log,
  app-surface CLI commands and MCP tools for snippets, bookmarks, web apps,
  cron and agent policy inspection.
- `plugin-authoring`: plugin scaffolding and local test harness commands.

### Modified Capabilities

- `release-process`: prerelease tags may come from any pushed origin branch
  and use a distinct `beta` track while stable tag ancestry rules stay intact.
