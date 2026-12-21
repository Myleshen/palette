# 1Password example plugin (`sh.1password`)

A third-party-style Palette v3 plugin that implements the `passwords`
capability using the [1Password CLI](https://developer.1password.com/docs/cli/)
(`op`). It speaks the public NDJSON JSON-RPC 2.0 protocol and only uses the
host's documented services (`secret`, `writeClipboard`, `action`).

## Requirements

- 1Password CLI installed and on `PATH`: `brew install 1password-cli`
- Python 3 on `PATH` (the entry script uses `#!/usr/bin/env python3`)
- A 1Password service account token with read access to the vault(s) you want
  to search

## Install

Copy this directory into the user plugins directory without changing the repo:

```sh
mkdir -p ~/.config/palette/plugins
cp -R Resources/Examples/plugins/sh.1password ~/.config/palette/plugins/sh.1password
```

The directory name must stay `sh.1password` — it must equal the manifest `id`.
The app copies `Resources/Examples` into
`Palette.app/Contents/Resources/Examples`, so you can also copy it from the
installed app bundle. Palette discovers the plugin on the next refresh (or
relaunch), and `/pw` reaches it.

## Consent and secrets

On first use Palette asks for the manifest's declared permissions:

- `clipboard` — copy passwords, usernames and notes
- `notify` — show copy status messages
- `secret.api_token` — read the 1Password service account token

Allow / Allow once / Deny is stored per `(plugin id, version)`, and Settings →
Plugins has **Allow permissions** and **Reset permissions** buttons. Denying
`secret.api_token` or `clipboard` is surfaced as a visible permission row, never
silently ignored. Palette does not expose a secret-value editor in 3.0.0, so
store the token as `api_token` for `sh.1password` in the plugin database after
Palette has created it (the database is `0600`; use any parameterised client):

```sh
python3 - <<'PY'
import os, pathlib, sqlite3
state = pathlib.Path(os.environ.get("XDG_STATE_HOME", pathlib.Path.home() / ".local/state")) / "palette"
db = sqlite3.connect(state / "plugins.db")
token = input("1Password service account token: ").strip()
db.execute(
    "INSERT INTO secrets (plugin_id, key, value) VALUES ('sh.1password', 'api_token', ?) "
    "ON CONFLICT(plugin_id, key) DO UPDATE SET value = excluded.value",
    (token,),
)
db.commit()
PY
```

The plugin reads the secret through the host `secret` service (after the
`secret.api_token` grant) and passes it to `op` only through the
`OP_SERVICE_ACCOUNT_TOKEN` environment variable — never in argv or row JSON.
Do not copy the token into `plugin.toml` or a shell profile.

## Behavior

- `/pw` runs `op item list --format=json`, matches the query against titles,
  usernames, URLs and vault names, and lists rows with stable ids (`1p:<item>`).
- Row actions: **Copy Password** (custom action `copy-password`, fetched via
  `op item get <id> --fields password --reveal` and written concealed with a
  30 s clear), **Copy Username** (`copy-username`, non-concealed), and
  **Open Website** (declarative `open_url` action). Notes items copy their note.
- Missing token → visible setup row. Missing `op` → visible install row with
  the `brew install 1password-cli` command. `op` failures → visible error row.
- Capability operations `passwords.status`, `passwords.unlock`,
  `passwords.list`, `passwords.get`, `passwords.totp` and `passwords.open` are
  implemented for hosts that call them.

## Validate and test

```sh
swift run PaletteCLI plugins validate Resources/Examples/plugins/sh.1password
build/Palette.app/Contents/Helpers/palette plugins validate Resources/Examples/plugins/sh.1password
swift test --filter OnePasswordExamplePluginTests
```
