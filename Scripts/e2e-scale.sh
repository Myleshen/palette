#!/bin/bash
# Local app-level scale harness: launches build/Palette.app against a fully
# sandboxed home, 1000-entry fixture data and fake tool binaries, then checks
# one query per provider through PALETTE_SCRIPT. Not part of CI.
#
#   make e2e-scale          # or: Scripts/e2e-scale.sh
#   PALETTE_E2E_SCALE_KEEP=1 Scripts/e2e-scale.sh
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP="$ROOT/build/Palette.app/Contents/MacOS/Palette"
KEEP="${PALETTE_E2E_SCALE_KEEP:-0}"
REAL_HOME="${HOME:-/Users/$(whoami)}"
REAL_TMPDIR="${TMPDIR:-/tmp/}"
case "$REAL_TMPDIR" in */) ;; *) REAL_TMPDIR="$REAL_TMPDIR/" ;; esac

bg() { nice -n 10 taskpolicy -b "$@"; }
bundle_is_stale() {
  [ ! -x "$APP" ] && return 0
  find Sources Resources Package.swift Package.resolved \
    -newer "$APP" -type f 2>/dev/null | grep -q .
}
if bundle_is_stale; then
  bg make app
fi

WORK="$(mktemp -d "${REAL_TMPDIR}palette-e2e-scale.XXXXXX")"
HOME_DIR="$WORK/home"
CONFIG_DIR="$WORK/config"
STATE_DIR="$WORK/state"
CACHE_DIR="$WORK/cache"
SUPPORT_DIR="$WORK/support"
BIN="$WORK/bin"
PAYLOAD_DIR="$WORK/payloads"
SHOT_DIR="$WORK/dumps"
CHEAT_DIR="$WORK/cheatsheets"
app_pid=""
keep_work=0
failed=0
passed=0
skipped=0

cleanup() {
  if [ -n "$app_pid" ] && kill -0 "$app_pid" 2>/dev/null; then
    kill -TERM "$app_pid" 2>/dev/null || true
    sleep 0.4
    kill -KILL "$app_pid" 2>/dev/null || true
  fi
  pkill -f "$BIN/" 2>/dev/null || true
  if [ "$KEEP" = "1" ] || [ "$keep_work" = "1" ]; then
    echo "kept run directory: $WORK"
  else
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT INT TERM

now_ms() {
  /usr/bin/perl -MTime::HiRes=time -e 'printf "%.0f\n", time * 1000'
}

seq4() {
  seq 0 999 | awk '{printf "%04d\n", $1}'
}

real_configs_snapshot() {
  local path
  for path in \
    "$REAL_HOME/.config/palette/config.toml" \
    "$REAL_HOME/.config/palette/bookmarks.toml" \
    "$REAL_HOME/.config/palette/snippets.toml" \
    "$REAL_HOME/.config/palette/commands.toml" \
    "$REAL_HOME/.config/atlas/state.json" \
    "$REAL_HOME/.config/devx/config.toml" \
    "$REAL_HOME/.ssh/config"; do
    if [ -f "$path" ]; then
      shasum -a 256 "$path" | awk '{print $1 " " $2}'
    else
      echo "missing $path"
    fi
  done
}

write_script() {
  local name="$1"
  cat > "$BIN/$name"
  chmod 755 "$BIN/$name"
}

# --- Sandbox -----------------------------------------------------------------
mkdir -p \
  "$HOME_DIR/dev/tree" "$HOME_DIR/dev/repos" "$HOME_DIR/dev/projects" \
  "$HOME_DIR/dev/atlas" "$HOME_DIR/dot-files" "$HOME_DIR/.ssh" \
  "$HOME_DIR/.config/atlas" "$HOME_DIR/.config/devx" \
  "$HOME_DIR/Applications" "$HOME_DIR/Pictures/Palette" \
  "$HOME_DIR/worktrees/main" "$HOME_DIR/worktrees/links" \
  "$CONFIG_DIR/themes" "$CONFIG_DIR/providers/scale-ext" \
  "$STATE_DIR" "$CACHE_DIR" "$SUPPORT_DIR" "$BIN" "$PAYLOAD_DIR" \
  "$SHOT_DIR" "$CHEAT_DIR"

real_before="$(real_configs_snapshot)"

# 1000 files for the paths provider.
for i in $(seq4); do
  printf 'scale file %s\n' "$i" > "$HOME_DIR/dev/tree/file-$i.txt"
done

# 60 real git repos with 17 dirty files each = 1020 dirty-file rows.
for r in $(seq -w 0 59); do
  git init -q "$HOME_DIR/dev/repos/repo-$r"
  for d in $(seq -w 1 17); do
    : > "$HOME_DIR/dev/repos/repo-$r/dirty-$d.txt"
  done
done

# One repository with ten linked worktrees.
git init -q "$HOME_DIR/worktrees/main"
git -C "$HOME_DIR/worktrees/main" -c user.email=e2e@example.com -c user.name=Palette \
  commit --allow-empty -q -m init
for i in $(seq -w 0 9); do
  git -C "$HOME_DIR/worktrees/main" worktree add -q --detach "$HOME_DIR/worktrees/links/wt-$i"
done

# 1000 projects and the fake devx listing.
seq4 | awk -v d="$HOME_DIR/dev/projects" '{print d "/p" $1}' | xargs mkdir -p
seq4 | awk -v d="$HOME_DIR/dev/projects" '{printf "p%s\t%s/p%s\n", $1, d, $1}' > "$PAYLOAD_DIR/devx.txt"

# 1000-entry atlas state plus 1000 markdown files.
for i in $(seq4); do
  printf '# Note %s\n\nScale fixture.\n' "$i" > "$HOME_DIR/dev/atlas/note-$i.md"
done
awk -v d="$HOME_DIR/dev/atlas" 'BEGIN {
  printf "{\"files\":{"
  for (i = 0; i < 1000; i++) {
    if (i > 0) printf ","
    p = sprintf("%s/note-%04d.md", d, i)
    printf "\"%s\":{\"title\":\"Note %04d\",\"summary\":\"Scale atlas entry\",\"project\":\"atlas\",\"kind\":\"artifact\",\"last_seen\":\"2026-12-18T00:00:%02dZ\"}", p, i, i % 60
  }
  printf "}}"
}' > "$HOME_DIR/.config/atlas/state.json"

# 1000 theme TOMLs.
for i in $(seq4); do
  printf 'name = "Scale %s"\nappearance = "dark"\n\n[palette]\nbg = "#101010"\nfg = "#f0f0f0"\naccent = "#4488ff"\n' "$i" \
    > "$CONFIG_DIR/themes/scale-$i.toml"
done

# 1000-row bookmarks / snippets / commands / SSH config / cheatsheets / captures.
awk 'BEGIN { for (i = 0; i < 1000; i++) printf "[[bookmark]]\nname = \"Scale Bookmark %04d\"\nurl = \"https://example.com/%d\"\nkeywords = [\"scale\", \"bookmark\"]\n\n", i, i }' \
  > "$CONFIG_DIR/bookmarks.toml"
awk 'BEGIN { for (i = 0; i < 1000; i++) printf "[[snippet]]\ntitle = \"Scale Snippet %04d\"\nkeywords = [\"scale\", \"snippet\"]\ntext = \"scale snippet %d\"\n\n", i, i }' \
  > "$CONFIG_DIR/snippets.toml"
awk 'BEGIN { for (i = 0; i < 1000; i++) printf "[[command]]\ntitle = \"Scale Command %04d\"\nkeywords = [\"scale\", \"command\"]\nexecutable = \"/bin/true\"\nargs = [\"%d\"]\nterminal = false\n\n", i, i }' \
  > "$CONFIG_DIR/commands.toml"
awk 'BEGIN { for (i = 0; i < 1000; i++) printf "Host host-%04d\n  HostName host-%04d.example.com\n  User scale\n  Port 22\n\n", i, i }' \
  > "$HOME_DIR/.ssh/config"
for i in $(seq4); do
  printf '# Cheat %s\n' "$i" > "$CHEAT_DIR/cheat-$i.md"
  : > "$HOME_DIR/Pictures/Palette/shot-$i.png"
done

# 1000 fake .app bundles.
for i in $(seq4); do
  bundle="$HOME_DIR/Applications/Scale App $i.app/Contents"
  mkdir -p "$bundle"
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict><key>CFBundleDisplayName</key><string>Scale App %s</string><key>CFBundleName</key><string>Scale App %s</string><key>CFBundleIdentifier</key><string>dev.palette.scale.app%s</string></dict></plist>\n' \
    "$i" "$i" "$i" > "$bundle/Info.plist"
done

# 1000-row clipboard SQLite store (created before the app opens the file).
mkdir -p "$STATE_DIR"
sqlite3 "$STATE_DIR/palette.sqlite" <<'SQL'
CREATE TABLE IF NOT EXISTS clipboard (
    id TEXT PRIMARY KEY,
    hash TEXT NOT NULL UNIQUE,
    text TEXT NOT NULL,
    created REAL NOT NULL,
    pinned INTEGER NOT NULL DEFAULT 0,
    kind TEXT NOT NULL DEFAULT 'text',
    width INTEGER NOT NULL DEFAULT 0,
    height INTEGER NOT NULL DEFAULT 0
);
WITH RECURSIVE seq(x) AS (SELECT 0 UNION ALL SELECT x + 1 FROM seq WHERE x < 999)
INSERT INTO clipboard (id, hash, text, created, pinned, kind, width, height)
SELECT printf('id-%04d', x), printf('hash-%04d', x),
       printf('ScaleClip %04d - clipboard scale fixture', x),
       CAST(strftime('%s', 'now') AS REAL) - 1000 + x, 0, 'text', 0, 0
FROM seq;
SQL

# --- Fake binaries and payloads ---------------------------------------------
awk 'BEGIN {
  printf "["
  for (i = 0; i < 1000; i++) {
    if (i > 0) printf ","
    printf "{\"nameWithOwner\":\"scale-owner/repo-%04d\",\"description\":\"Scale repository %04d\",\"isPrivate\":%s,\"updatedAt\":\"2026-12-18T00:00:00Z\",\"url\":\"https://github.com/scale-owner/repo-%04d\"}", i, i, (i % 2 == 0 ? "true" : "false"), i
  }
  printf "]"
}' > "$PAYLOAD_DIR/gh-repos.json"
awk 'BEGIN { for (i = 0; i < 1000; i++) printf "p%d\ncserver%d\nLpalette\nn127.0.0.1:%d\n", 1000 + i, i, 3000 + i }' > "$PAYLOAD_DIR/lsof.txt"
awk 'BEGIN { for (i = 0; i < 1000; i++) { st = (i % 3 == 0 ? "exited" : "running"); printf "container-%04d\t%s\talpine:3\t%s\n", i, st, (st == "running" ? "Up 1 minute" : "Exited (0) 1 minute ago") } }' > "$PAYLOAD_DIR/docker.tsv"
awk 'BEGIN { for (i = 0; i < 1000; i++) printf "scale-session-%04d\n", i }' > "$PAYLOAD_DIR/zellij.txt"
awk 'BEGIN { printf "["; for (i = 0; i < 1000; i++) { if (i > 0) printf ","; printf "{\"id\":\"bw-%04d\",\"name\":\"Scale Item %04d\",\"login\":{\"username\":\"user%04d@example.com\",\"password\":\"secret-%04d\",\"uris\":[{\"uri\":\"https://vault.example.com/%04d\"}]}}", i, i, i, i, i } printf "]" }' \
  > "$PAYLOAD_DIR/bw-items.json"

write_script gh <<EOF
#!/bin/sh
case "\$*" in
  *"repo list"*) /bin/cat "$PAYLOAD_DIR/gh-repos.json" ;;
  *) printf '[]\n' ;;
esac
EOF
write_script bw <<EOF
#!/bin/sh
/bin/sleep 0.05
/bin/cat "$PAYLOAD_DIR/bw-items.json"
EOF
write_script lsof <<EOF
#!/bin/sh
/bin/sleep 0.05
case "\$*" in
  *"-d cwd"*) exit 0 ;;
  *) /bin/cat "$PAYLOAD_DIR/lsof.txt" ;;
esac
EOF
write_script docker <<EOF
#!/bin/sh
/bin/sleep 0.05
if [ "\$1" = "ps" ]; then /bin/cat "$PAYLOAD_DIR/docker.tsv"; fi
EOF
write_script zellij <<EOF
#!/bin/sh
/bin/sleep 0.05
if [ "\$1" = "list-sessions" ]; then /bin/cat "$PAYLOAD_DIR/zellij.txt"; fi
EOF
write_script devx <<EOF
#!/bin/sh
/bin/sleep 0.05
if [ "\$1" = "project" ] && [ "\$2" = "list" ]; then /bin/cat "$PAYLOAD_DIR/devx.txt"; fi
EOF
write_script kitty <<'EOF'
#!/bin/sh
exit 0
EOF

cat > "$CONFIG_DIR/providers/scale-ext/main.py" <<'PY'
#!/usr/bin/env python3
import json
import sys

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    message = json.loads(line)
    kind = message.get("type")
    if kind == "query":
        items = [
            {
                "id": "scale-%04d" % i,
                "title": "Scale External %04d" % i,
                "subtitle": "NDJSON scale fixture",
                "actions": [{"id": "copy", "title": "Copy", "kind": "copy_text", "value": "scale-%04d" % i}],
            }
            for i in range(1000)
        ]
        print(json.dumps({"type": "results", "id": message.get("id"), "items": items}), flush=True)
        print(json.dumps({"type": "done", "id": message.get("id")}), flush=True)
    elif kind == "shutdown":
        break
PY

cat > "$CONFIG_DIR/providers/scale-ext/provider.toml" <<EOF
id = "scale-ext"
name = "Scale External"
trigger = "scale"
engine = "command"
command = ["/usr/bin/env", "python3", "$CONFIG_DIR/providers/scale-ext/main.py"]
timeout_ms = 5000
idle_timeout_s = 30
EOF

cat > "$CONFIG_DIR/config.toml" <<EOF
provider_prefix = "/"
terminal = "kitty"
terminal_app = "kitty"
editor_open_with = "neovide"
tools_path = []

[window]
favicons = false

[capture]
directory = "$HOME_DIR/Pictures/Palette"
screenshot_format = "png"
screenshot_action = "save"
recording_format = "mov"
delay = 0
hide_palette = true
capture_cursor = false
show_clicks = false
sound = false
thumbnail = false
edit_after_capture = false
preview_recording = false
gallery = "all"

[cheatsheets]
folders = ["$CHEAT_DIR"]
extensions = ["md", "txt"]

[indexing]
home_consent = true

[scopes.home]
roots = ["$HOME_DIR"]
max_depth = 4

[providers]
global = []

[updates]
automatic = false

[theming]
enabled = false
source = "theme"
theme = ""
follow_wallpaper = false
dark_mode = "dark"
wallpaper_directory = "$HOME_DIR/wallpapers"
transparent = "off"
system_appearance = "off"
targets = ["kitty", "ghostty", "zellij", "nvim", "fish", "zsh", "starship"]
EOF

# --- Query matrix ------------------------------------------------------------
# label|query|wait_until|assert minimum rows|timeout|seeded entries|skip reason
CASES=(
  "neo|/neo|itemCount>999|1000|20|1000|"
  "neof|/neof p0999|firstTitle~=p0999|1|20|1079 dirs|"
  "apps|Scale App 0999|firstTitle~=Scale App 0999|1|10|1000||wait=1.5; refresh"
  "clip|/clip ScaleClip|itemCount>999|1000|10|1000|"
  "git|/git|itemCount>59|60|20|1020 dirty files|"
  "ghr|/ghr|itemCount>999|1000|15|1000|"
  "atlas|/atlas|itemCount>99|100|10|1000|"
  "theme|/theme|itemCount>999|1000|10|1000|"
  "bookmark|/bookmark|itemCount>999|1000|10|1000|"
  "snip|/snip|itemCount>999|1000|10|1000|"
  "cmd|/cmd|itemCount>999|1000|10|1000|"
  "ssh|/ssh|itemCount>999|1000|10|1000|"
  "cheat|/cheat|itemCount>79|80|10|1000|"
  "shots|/shots|itemCount>59|60|10|1000|"
  "port|/port|itemCount>999|1000|15|1000|"
  "docker|/docker|itemCount>999|1000|15|1000|"
  "zj|/zj|itemCount>999|1000|15|1000|"
  "proj|/proj|itemCount>999|1000|20|1000|"
  "scale|/scale|itemCount>999|1000|15|1000|"
  "emoji|/emoji|itemCount>999|1000|10|3967|"
  "bw|/bw||0|10|1000|needs interactive unlock; the unit scale test covers 1000 vault items with a fake bw"
)

printf '%-10s %-15s %-6s %-9s %s\n' "PROVIDER" "SEEDED" "ROWS" "WALL_MS" "RESULT"
printf '%-10s %-15s %-6s %-9s %s\n' "--------" "--------------" "------" "---------" "------"

run_case() {
  local label="$1" query="$2" wait="$3" minimum="$4" timeout="$5" entries="$6" skip="$7" extra="$8"
  if [ -n "$skip" ]; then
    skipped=$((skipped + 1))
    printf '%-10s %-15s %-6s %-9s %s\n' "$label" "$entries" "-" "-" "SKIP — $skip"
    return
  fi
  local dump="$SHOT_DIR/$label.json"
  local png="$SHOT_DIR/$label.png"
  local log="$SHOT_DIR/$label.log"
  local threshold=$((minimum - 1))
  local script="show; query=$query; "
  if [ -n "$extra" ]; then script+="$extra; "; fi
  script+="wait_until=$wait;timeout=$timeout; assert=itemCount>$threshold; dump=$dump; snapshot=$png; exit"
  local started ended wall status rows

  started="$(now_ms)"
  CFFIXED_USER_HOME="$HOME_DIR" \
  HOME="$HOME_DIR" \
  PALETTE_HOME="$HOME_DIR" \
  PALETTE_CONFIG_DIR="$CONFIG_DIR" \
  PALETTE_STATE_DIR="$STATE_DIR" \
  PALETTE_CACHE_DIR="$CACHE_DIR" \
  PALETTE_SUPPORT_DIR="$SUPPORT_DIR" \
  PALETTE_FORCE_HOTKEYS=0 \
  PALETTE_PLUGIN_CONSENT=allow \
  PATH="$BIN:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/opt/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  TMPDIR="$WORK/" \
  XDG_CONFIG_HOME="$HOME_DIR/.config" \
  XDG_DATA_HOME="$HOME_DIR/.local/share" \
  XDG_CACHE_HOME="$HOME_DIR/.cache" \
  PALETTE_SCRIPT="$script" \
    nice -n 10 taskpolicy -b "$APP" >"$log" 2>&1 &
  app_pid=$!

  local ticks=0 limit=$(( (timeout + 20) * 4 ))
  while kill -0 "$app_pid" 2>/dev/null && [ "$ticks" -lt "$limit" ]; do
    sleep 0.25
    ticks=$((ticks + 1))
  done
  if kill -0 "$app_pid" 2>/dev/null; then
    kill -9 "$app_pid" 2>/dev/null || true
    app_pid=""
    ended="$(now_ms)"
    wall=$((ended - started))
    failed=$((failed + 1))
    printf '%-10s %-15s %-6s %-9s %s\n' "$label" "$entries" "-" "$wall" "FAIL — timed out"
    tail -8 "$log" | sed 's/^/    /'
    return
  fi
  status=0
  wait "$app_pid" || status=$?
  app_pid=""
  ended="$(now_ms)"
  wall=$((ended - started))

  if [ "$status" -ne 0 ] || ! grep -q "SCRIPT OK" "$log"; then
    failed=$((failed + 1))
    printf '%-10s %-15s %-6s %-9s %s\n' "$label" "$entries" "-" "$wall" "FAIL — exit $status"
    { grep -E "SCRIPT|FAILED|error" "$log" || tail -8 "$log"; } | tail -8 | sed 's/^/    /'
    return
  fi
  if [ ! -s "$dump" ] || [ ! -s "$png" ]; then
    failed=$((failed + 1))
    printf '%-10s %-15s %-6s %-9s %s\n' "$label" "$entries" "-" "$wall" "FAIL — missing dump or snapshot"
    return
  fi
  rows="$(plutil -extract itemCount raw -o - "$dump" 2>/dev/null || echo 0)"
  if [ "$rows" -lt "$minimum" ]; then
    failed=$((failed + 1))
    printf '%-10s %-15s %-6s %-9s %s\n' "$label" "$entries" "$rows" "$wall" "FAIL — expected >= $minimum rows"
    return
  fi
  if ! grep -q "without activation" "$log"; then
    failed=$((failed + 1))
    printf '%-10s %-15s %-6s %-9s %s\n' "$label" "$entries" "$rows" "$wall" "FAIL — panel took activation"
    return
  fi
  passed=$((passed + 1))
  printf '%-10s %-15s %-6s %-9s %s\n' "$label" "$entries" "$rows" "$wall" "PASS"
  if [ "$label" = "neo" ]; then
    # Keep the app log line proving the quiet presentation path.
    :
  fi
}

for entry in "${CASES[@]}"; do
  IFS='|' read -r label query wait minimum timeout entries skip extra <<<"$entry"
  run_case "$label" "$query" "$wait" "$minimum" "$timeout" "$entries" "$skip" "$extra"
done

# --- Leak and isolation checks ----------------------------------------------
echo
leftover="$(pgrep -f "$APP" 2>/dev/null || true)"
fake_leftover="$(pgrep -f "$BIN/" 2>/dev/null || true)"
if [ -n "$leftover" ] || [ -n "$fake_leftover" ]; then
  echo "FAIL leaks — leftover Palette: ${leftover:-none}, fake child: ${fake_leftover:-none}"
  failed=$((failed + 1))
else
  echo "PASS leaks — no Palette process or fake child survived"
fi

real_after="$(real_configs_snapshot)"
if [ "$real_before" = "$real_after" ]; then
  echo "PASS isolation — real config/SSH/Atlas/devx files unchanged"
else
  echo "FAIL isolation — real config changed:"
  diff <(printf '%s\n' "$real_before") <(printf '%s\n' "$real_after") | sed 's/^/    /' || true
  failed=$((failed + 1))
fi

total=$((passed + failed + skipped))
echo
echo "e2e-scale: $passed passed, $failed failed, $skipped skipped ($total providers)"
if [ "$failed" -ne 0 ]; then
  keep_work=1
  echo "e2e-scale failed"
  exit 1
fi
if [ "$KEEP" = "1" ]; then
  echo "PASS cleanup — sandbox kept at $WORK (PALETTE_E2E_SCALE_KEEP=1)"
else
  rm -rf "$WORK"
  if [ -e "$WORK" ]; then
    echo "FAIL cleanup — sandbox still exists at $WORK"
    exit 1
  fi
  echo "PASS cleanup — sandbox removed at $WORK"
fi
echo "e2e-scale ok"
