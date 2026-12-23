# 0013. Opt-in Developer ID signing and notarization

- Status: accepted
- Date: 2026-12-23

## Context

[ADR 0008](0008-adhoc-signing.md) ships Palette ad-hoc signed because there was
no Apple Developer account. That remains the default and costs nothing, but a
maintainer with a Developer ID should be able to produce a signed, notarized
and stapled release without changing the release flow or forcing an account on
every contributor. The Homebrew cask currently clears the quarantine flag
because the app is ad-hoc signed.

## Options considered

- **Replace ad-hoc signing with mandatory Developer ID.** Cleaner artifacts,
  but every local build and release would require an Apple account and
  secrets.
- **Keep ad-hoc only.** No account needed, but TCC grants reset on updates and
  Gatekeeper relies on the cask clearing quarantine.
- **Opt-in, secret-gated Developer ID path.** The release workflow signs,
  notarizes and staples only when all five signing secrets are configured;
  otherwise it keeps the ad-hoc build.

## Decision

The release workflow takes an opt-in Developer ID path. When
`MACOS_CERTIFICATE_P12`, `MACOS_CERTIFICATE_PASSWORD`, `APPLE_ID`,
`APPLE_APP_SPECIFIC_PASSWORD` and `APPLE_TEAM_ID` are all set, it imports the
certificate into a temporary keychain, builds with
`CODESIGN_IDENTITY=<Developer ID Application identity> make app` (hardened
runtime, secure timestamp, `Resources/Palette.entitlements`, nested helper and
plugin executables signed individually, no `--deep`), notarizes with
`xcrun notarytool submit --wait`, staples with `xcrun stapler staple`, verifies
with `codesign --verify --strict`, `spctl --assess --type execute` and
`xcrun stapler validate`, and removes the keychain. A partial secret set fails
the release before building. With none of the secrets, the workflow keeps the
ad-hoc fallback from ADR 0008. `Scripts/verify-signing.sh` checks a local
bundle the same way.

## Consequences

- Without secrets nothing changes: ad-hoc builds, quarantine clearing in the
  cask, and TCC re-grants after updates stay as documented in ADR 0008.
- With secrets, Developer ID releases get a stable signature across updates
  and pass Gatekeeper without clearing quarantine.
- After the first notarized release, the Homebrew cask `postflight` and
  caveats in `packaging/homebrew/` and the tap need a manual follow-up to drop
  the ad-hoc wording and quarantine clearing; the release workflow does not
  rewrite them automatically.
- A notarized release requires a paid Apple Developer account and the five
  secrets in the `release` environment.

## Links

- [0008. Ad-hoc signing](0008-adhoc-signing.md)
- [specs/release-process](../specs/release-process/spec.md)
- [specs/security](../specs/security/spec.md)
