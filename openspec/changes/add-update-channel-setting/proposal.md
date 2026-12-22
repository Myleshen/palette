# Add Settings release channel picker and channel switching

## Why

The update channel is currently derived only from the installed build: stable
installs check stable releases and beta installs check beta releases, with no
way to choose the other channel from Settings. Switching channels also means
copying uninstall and install commands by hand, even though Palette already
runs Homebrew in the embedded terminal for updates.

## What changes

- Settings → General → Updates gains a Stable / Beta **Release channel** picker,
  persisted as `[updates] channel = "stable"|"beta"` and unset by default so the
  installed build's channel is followed. General reset unsets it again.
- The selected channel drives update checks and commands. Stable checks
  `/releases/latest` and never offers prereleases; Beta checks the releases list
  and accepts prereleases, keeping the highest semantic version.
- When the selected channel differs from the installed build's channel and a
  target is available there, Palette offers a **Switch** action using Homebrew's
  uninstall-then-install commands in the embedded terminal with a relaunch note.
  Same-channel updates keep `brew upgrade --cask <cask>`; neither switch nor
  update uses `--zap`.
- Copy Update Command, notifications, menu/settings status and cache restore
  follow the selected channel and target, and stale in-flight checks are
  discarded when the channel changes.

## Out of scope

- Changing the Homebrew tap layout, release workflow or cask definitions.
- Automatically relaunching Palette after a channel switch.
- Migrating or archiving existing active OpenSpec changes.

## Capabilities

### Modified Capabilities

- `settings`: General → Updates offers and persists the release channel picker
  and resets it with the pane.
- `release-process`: update checks, offers, commands, notifications and caching
  follow the selected channel and support cross-channel switches.
