#!/bin/bash
# Local-only live verification harness: applies real palettes to real kitty,
# Neovim/Neovide, fish, Starship and a dedicated zellij session
# (`palette-testing-local`), verifies the generated files and live app state,
# and runs the provider smoke matrix in the same Palette launch. Never touches
# the user's own configs or zellij sessions.
#
#   make e2e-live     # or: Scripts/e2e-live.sh
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP="$ROOT/build/Palette.app/Contents/MacOS/Palette"
BUNDLE="$ROOT/build/Palette.app"
CHECKER_SRC="$ROOT/Scripts/e2e-live/checker.swift"
PROVIDERS="$ROOT/Scripts/e2e-live/providers.sh"
FIXTURE="$ROOT/Tests/Fixtures/e2e-live/test_buffer.c"
WALLPAPER_FIXTURE="$ROOT/Tests/Fixtures/e2e-live/wallpaper-muted.png"
SESSION="palette-testing-local"
THEME_A="ghostty-catppuccin-mocha"
THEME_B="ghostty-gruvbox-dark"
FISH="/opt/homebrew/bin/fish"
NVIM="/opt/homebrew/bin/nvim"
NEOVIDE="/opt/homebrew/bin/neovide"
KITTY="/opt/homebrew/bin/kitty"
ZELLIJ="/opt/homebrew/bin/zellij"

bg() { nice -n 10 taskpolicy -b "$@"; }

REAL_HOME="${HOME:-}"
REAL_TMPDIR="${TMPDIR:-/tmp/}"
case "$REAL_TMPDIR" in */) ;; *) REAL_TMPDIR="$REAL_TMPDIR/" ;; esac

LIVE_DIR="${PALETTE_E2E_LIVE_DIR:-${TMPDIR:-/tmp/}palette-e2e-live}"
LIVE_DIR="${LIVE_DIR%/}"
HOME_DIR="$LIVE_DIR/home"
TMP_DIR="$LIVE_DIR/tmp"
RUN_DIR="$LIVE_DIR/run"
CAP_DIR="$LIVE_DIR/captures"
CONFIG_DIR="$HOME_DIR/.config/palette"
THEME_DIR="$CONFIG_DIR/theme"
STATE_DIR="$LIVE_DIR/state"
CACHE_DIR="$LIVE_DIR/cache"
SUPPORT_DIR="$LIVE_DIR/support"
ZELLIJ_CFG="$HOME_DIR/.config/zellij"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/palette-e2e-live-run.XXXXXX")"
CHECK_LOG="$WORK/checks.log"
: > "$CHECK_LOG"
pcount=0
fcount=0
scount=0
app_pid=""
KITTY_PID=""
NEOVIDE_PID=""

tally_line() {
  case "$1" in
    PASS\ *) pcount=$((pcount + 1)) ;;
    FAIL\ *) fcount=$((fcount + 1)) ;;
    SKIP\ *) scount=$((scount + 1)) ;;
  esac
}
emit_line() {
  printf '%s\n' "$1" | tee -a "$CHECK_LOG"
  tally_line "$1"
}
pass() { emit_line "PASS $1${2:+ — $2}"; }
fail() { emit_line "FAIL $1${2:+ — $2}"; }
skip() { emit_line "SKIP $1${2:+ — $2}"; }

run_checker() {
  local out st=0 line
  out="$("$WORK/checker" "$@" 2>&1)" || st=$?
  if [ -n "$out" ]; then
    while IFS= read -r line; do
      emit_line "$line"
    done <<< "$out"
  fi
  if [ "$st" -ne 0 ] && ! printf '%s\n' "$out" | grep -q '^FAIL '; then
    fail "checker.$1" "exit $st"
  fi
  return 0
}

cleanup() {
  if [ -n "$app_pid" ] && kill -0 "$app_pid" 2>/dev/null; then
    kill -TERM "$app_pid" 2>/dev/null || true
    sleep 0.4
    kill -KILL "$app_pid" 2>/dev/null || true
  fi
  if [ -n "$KITTY_PID" ] && kill -0 "$KITTY_PID" 2>/dev/null; then
    kill -TERM "$KITTY_PID" 2>/dev/null || true
  fi
  if [ -n "$NEOVIDE_PID" ] && kill -0 "$NEOVIDE_PID" 2>/dev/null; then
    kill -TERM "$NEOVIDE_PID" 2>/dev/null || true
  fi
  sleep 0.4
  pkill -f "$WORK/nvim-neovide.sock" 2>/dev/null || true
  pkill -f "$WORK/nvim-kitty.sock" 2>/dev/null || true
  if [ "${E2E_LIVE_KEEP:-0}" = "1" ]; then
    echo "kept run directory: $WORK"
  else
    rm -rf "${WORK:?}"
  fi
}
trap cleanup EXIT INT TERM

finalize() {
  local code="${1:-0}"
  if [ "$fcount" -gt 0 ]; then code=1; fi
  emit_line ""
  emit_line "e2e-live summary: $pcount passed, $fcount failed, $scount skipped"
  if [ "$code" -eq 0 ]; then
    emit_line "e2e-live ok"
  else
    emit_line "e2e-live failed"
  fi
  cleanup
  trap - EXIT INT TERM
  exit "$code"
}

abort() {
  fail "$1" "${2:-}"
  if [ -f "$STATE_DIR/logs/palette.log" ]; then
    echo "--- palette log (tail) ---"
    tail -30 "$STATE_DIR/logs/palette.log" | sed 's/^/    /'
  fi
  finalize 1
}

# --- Build -------------------------------------------------------------------
bundle_is_stale() {
  [ ! -x "$APP" ] && return 0
  find Sources Resources Package.swift Package.resolved \
    -newer "$APP" -type f 2>/dev/null | grep -q .
}
if bundle_is_stale; then
  echo "building Palette.app…"
  bg make app >/dev/null
fi

if ! bg swiftc -O -o "$WORK/checker" "$CHECKER_SRC" >"$WORK/checker-build.log" 2>&1; then
  cat "$WORK/checker-build.log" >&2
  echo "e2e-live failed: could not compile checker.swift" >&2
  exit 2
fi

# --- Session helpers ---------------------------------------------------------
list_sessions_names() {
  env -u ZELLIJ -u ZELLIJ_SESSION_ID -u ZELLIJ_SESSION_NAME -u ZELLIJ_PANE_ID \
    TMPDIR="$REAL_TMPDIR" "$ZELLIJ" list-sessions --no-formatting 2>/dev/null \
    | sed $'s/\x1b\\[[0-9;]*m//g' \
    | sed -E 's/ \[Created.*$//; s/[[:space:]]+$//' \
    | grep -v '^$' | sort || true
}
session_alive() { list_sessions_names | grep -qx "$SESSION"; }

zellij_ctl() {
  env -u ZELLIJ -u ZELLIJ_SESSION_ID -u ZELLIJ_SESSION_NAME -u ZELLIJ_PANE_ID \
    TMPDIR="$REAL_TMPDIR" "$ZELLIJ" "$@"
}
zellij_sandbox() {
  env -u ZELLIJ -u ZELLIJ_SESSION_ID -u ZELLIJ_SESSION_NAME -u ZELLIJ_PANE_ID \
    HOME="$REAL_HOME" XDG_CONFIG_HOME="$HOME_DIR/.config" \
    XDG_DATA_HOME="$HOME_DIR/.local/share" XDG_CACHE_HOME="$HOME_DIR/.cache" \
    TMPDIR="$REAL_TMPDIR" PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "$ZELLIJ" "$@"
}
PANE_ENV=(/usr/bin/env "HOME=$HOME_DIR" "XDG_CONFIG_HOME=$HOME_DIR/.config" "XDG_DATA_HOME=$HOME_DIR/.local/share" "XDG_CACHE_HOME=$HOME_DIR/.cache" "TERM=xterm-256color" "PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin")

user_sessions_before="$(list_sessions_names | grep -vx "$SESSION" || true)"
had_session=0
if session_alive; then had_session=1; fi

# --- Sandbox prep ------------------------------------------------------------
mkdir -p \
  "$HOME_DIR/.config/kitty" "$HOME_DIR/.config/ghostty" "$ZELLIJ_CFG" \
  "$HOME_DIR/.config/nvim" "$HOME_DIR/.config/fish" "$HOME_DIR/.local/share" \
  "$HOME_DIR/.cache" "$HOME_DIR/cheatsheets" "$HOME_DIR/wallpapers" \
  "$CONFIG_DIR" "$THEME_DIR" "$TMP_DIR" "$RUN_DIR" "$STATE_DIR" "$CACHE_DIR" \
  "$SUPPORT_DIR" "$CAP_DIR" "$LIVE_DIR/bin" "$WORK/captures" "$WORK/providers"

# Stale harness windows from a crashed previous run (unique markers only).
pkill -f "palette-e2e-kitty" 2>/dev/null || true
pkill -f "g:palette_e2e_neovide=1" 2>/dev/null || true
rm -f "$TMP_DIR"/palette-kitty-* 2>/dev/null || true
rm -f "$CAP_DIR"/* 2>/dev/null || true
find "$THEME_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
if [ "$had_session" = "0" ]; then rm -f "$RUN_DIR/nvim-zj.sock"; fi

cp "$FIXTURE" "$HOME_DIR/test_buffer.c"
cp "$WALLPAPER_FIXTURE" "$HOME_DIR/wallpapers/e2e-muted.png"
printf '# Palette e2e cheatsheet\n\nA local fixture for the provider smoke matrix.\n' \
  > "$HOME_DIR/cheatsheets/e2e-cheatsheet.md"

# Sandbox atlas inbox plus a fake atlas binary: the review flow is exercised
# under the sandbox home and never reads or writes the real ~/.config/atlas.
ATLAS_FIXTURE_DIR="$HOME_DIR/dev/proj"
mkdir -p "$HOME_DIR/.config/atlas" "$ATLAS_FIXTURE_DIR" "$HOME_DIR/.cache/atlas/preview"
printf -- '---\nreview: true\n---\n# Atlas alpha\n' > "$ATLAS_FIXTURE_DIR/atlas-alpha.md"
printf -- '---\nreview: true\n---\n# Atlas beta\n' > "$ATLAS_FIXTURE_DIR/atlas beta.md"
cat > "$HOME_DIR/.config/atlas/state.json" <<EOF
{"version":2,"files":{
"$ATLAS_FIXTURE_DIR/atlas-alpha.md":{"title":"Atlas Alpha","kind":"artifact","last_seen":"2026-01-02"},
"$ATLAS_FIXTURE_DIR/atlas beta.md":{"title":"Atlas Beta","kind":"artifact","last_seen":"2026-01-01"}
}}
EOF
ATLAS_REVIEW_LOG="$WORK/atlas-review.log"
cat > "$LIVE_DIR/bin/atlas" <<EOF
#!/bin/sh
printf 'CALL\n' >> "$ATLAS_REVIEW_LOG"
printf '%s\n' "\$@" >> "$ATLAS_REVIEW_LOG"
exit 0
EOF
chmod +x "$LIVE_DIR/bin/atlas"
rm -f "$ATLAS_REVIEW_LOG"

cat > "$CONFIG_DIR/bookmarks.toml" <<'EOF'
[[bookmark]]
name = "Palette E2E"
url = "https://example.com"
keywords = ["palette", "e2e"]
EOF

cat > "$CONFIG_DIR/config.toml" <<EOF
provider_prefix = "/"
terminal = "kitty"
terminal_app = "kitty"
editor_open_with = "neovide"

[window]
favicons = false

[capture]
directory = "$CAP_DIR"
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
gallery = "palette"

[cheatsheets]
folders = ["$HOME_DIR/cheatsheets"]
extensions = ["md", "txt"]

[indexing]
home_consent = true

[scopes.home]
roots = ["$HOME_DIR"]
max_depth = 4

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

cat > "$HOME_DIR/.config/kitty/kitty.conf" <<'EOF'
font_family Menlo
font_size 12
EOF
cat > "$HOME_DIR/.config/ghostty/config" <<'EOF'
font-family = Menlo
EOF
cat > "$ZELLIJ_CFG/config.kdl" <<'EOF'
show_startup_tips false
show_release_notes false
session_serialization false
mouse_mode false
EOF
cat > "$HOME_DIR/.config/nvim/init.lua" <<'EOF'
vim.opt.number = true
vim.opt.termguicolors = true
vim.opt.background = "dark"
vim.cmd("syntax enable")
vim.cmd("filetype plugin indent on")
EOF
cat > "$HOME_DIR/.config/nvim/e2e.lua" <<'EOF'
local ns = vim.api.nvim_create_namespace("palette_e2e")
vim.diagnostic.set(ns, 0, {
  { lnum = 4, col = 2, severity = vim.diagnostic.severity.ERROR, message = "palette e2e error" },
  { lnum = 11, col = 4, severity = vim.diagnostic.severity.WARN, message = "palette e2e warning" },
})
vim.cmd("normal! 10G7jV")
EOF
cat > "$HOME_DIR/.config/fish/config.fish" <<'EOF'
set -g fish_greeting ""
if status is-interactive
    starship init fish | source
end
EOF
printf '# palette e2e zsh fixture\n' > "$HOME_DIR/.zshrc"

# Palette's zellij/kitty children need the user's real TMPDIR/HOME so zellij
# resolves its shared socket directory and keeps the session's real name; the
# wrapper only adds the session allowlist for zellij and the sandbox TMPDIR for
# kitty. Palette itself gets the sandbox TMPDIR so its kitty socket scan never
# sees the user's own kitty socket.
cat > "$LIVE_DIR/bin/zellij" <<EOF
#!/bin/sh
exec env -u ZELLIJ -u ZELLIJ_SESSION_ID -u ZELLIJ_SESSION_NAME -u ZELLIJ_PANE_ID -u ZELLIJ_SOCKET_DIR \\
  HOME="$REAL_HOME" TMPDIR="$REAL_TMPDIR" "$ZELLIJ" "\$@"
EOF
chmod +x "$LIVE_DIR/bin/zellij"

# Snapshot the user's real configs so the run can prove it left them alone.
USER_FILES=(
  "$REAL_HOME/.config/kitty/kitty.conf"
  "$REAL_HOME/.config/zellij/config.kdl"
  "$REAL_HOME/.config/nvim/init.lua"
  "$REAL_HOME/.config/fish/config.fish"
  "$REAL_HOME/.config/starship.toml"
  "$REAL_HOME/.zshrc"
  "$REAL_HOME/.config/palette/theme/palette.json"
  "$REAL_HOME/.config/palette/config.toml"
)
: > "$WORK/user-configs.before"
for f in "${USER_FILES[@]}"; do
  if [ -e "$f" ]; then shasum -a 256 "$f" >> "$WORK/user-configs.before"; fi
done

# --- Build the one Palette script -------------------------------------------
PROVIDER_STEPS="$(bash "$PROVIDERS" steps "$WORK/providers")"
SCRIPT="theming_apply=$THEME_A; wait=1.8; dump=$WORK/phaseA.json; wait_file=$WORK/sync-a;timeout=120;"
SCRIPT+="live_capture_screen=$WORK/captures/A-kitty.png;"
SCRIPT+="wait_file=$WORK/sync-a2;timeout=120;"
SCRIPT+="live_capture_screen=$WORK/captures/A-neovide.png;"
SCRIPT+="theming_apply=$THEME_B; wait=1.8; live_capture_screen=$WORK/captures/B-neovide.png;"
SCRIPT+="dump=$WORK/phaseB.json; wait_file=$WORK/sync-b;timeout=120;"
SCRIPT+="theming_wallpaper=faithful@$HOME_DIR/wallpapers/e2e-muted.png; wait=1.8; dump=$WORK/phaseC.json; wait_file=$WORK/sync-c;timeout=120;"
SCRIPT+="theming_wallpaper=vivid@$HOME_DIR/wallpapers/e2e-muted.png; wait=1.8;"
SCRIPT+="live_capture_screen=$WORK/captures/D-neovide.png;"
SCRIPT+="dump=$WORK/phaseD.json; wait_file=$WORK/sync-d;timeout=120;"
SCRIPT+="$PROVIDER_STEPS"
SCRIPT+="exit"

LOG="$STATE_DIR/logs/palette.log"
rm -f "$LOG"

app_before="$(pgrep -f "$APP" 2>/dev/null || true)"
open -n \
  --env HOME="$HOME_DIR" \
  --env PALETTE_HOME="$HOME_DIR" \
  --env PALETTE_CONFIG_DIR="$CONFIG_DIR" \
  --env PALETTE_STATE_DIR="$STATE_DIR" \
  --env PALETTE_CACHE_DIR="$CACHE_DIR" \
  --env PALETTE_SUPPORT_DIR="$SUPPORT_DIR" \
  --env TMPDIR="$TMP_DIR/" \
  --env XDG_CONFIG_HOME="$HOME_DIR/.config" \
  --env XDG_DATA_HOME="$HOME_DIR/.local/share" \
  --env XDG_CACHE_HOME="$HOME_DIR/.cache" \
  --env XDG_RUNTIME_DIR= \
  --env PATH="$LIVE_DIR/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  --env PALETTE_KITTY="$KITTY" \
  --env PALETTE_ZELLIJ_SESSIONS="$SESSION" \
  --env PALETTE_SCRIPT="$SCRIPT" \
  --stdout "$WORK/palette.stdout" \
  --stderr "$WORK/palette.stderr" \
  "$BUNDLE" >/dev/null 2>&1 || true

for _ in $(seq 1 40); do
  for p in $(pgrep -f "$APP" 2>/dev/null || true); do
    case " $app_before " in
      *" $p "*) ;;
      *) app_pid="$p" ;;
    esac
  done
  [ -n "$app_pid" ] && break
  sleep 0.25
done
[ -n "$app_pid" ] || abort "harness.launch" "Palette did not start from $BUNDLE"

wait_phase() {
  local name="$1" limit="${2:-45}" ticks=0
  while [ ! -s "$WORK/$name.json" ] && [ "$ticks" -lt $((limit * 4)) ]; do
    if [ -n "$app_pid" ] && ! kill -0 "$app_pid" 2>/dev/null; then break; fi
    sleep 0.25
    ticks=$((ticks + 1))
  done
  [ -s "$WORK/$name.json" ]
}

wait_socket() {
  local path="$1" limit="${2:-25}" ticks=0
  while [ ! -S "$path" ] && [ "$ticks" -lt $((limit * 4)) ]; do
    sleep 0.25
    ticks=$((ticks + 1))
  done
  [ -S "$path" ]
}

wait_capture() {
  local path="$1" limit="${2:-25}" ticks=0
  while [ ! -s "$path" ] && [ ! -e "$path.tcc-blocked" ] && [ "$ticks" -lt $((limit * 4)) ]; do
    if [ -n "$app_pid" ] && ! kill -0 "$app_pid" 2>/dev/null; then break; fi
    sleep 0.25
    ticks=$((ticks + 1))
  done
  [ -s "$path" ] || [ -e "$path.tcc-blocked" ]
}

remote_pid() {
  "$NVIM" --server "$1" --remote-expr 'getpid()' 2>/dev/null | tr -d '[:space:]' || true
}

snapshot_theme() {
  local name="$1"
  rm -rf "${WORK:?}/$name"
  cp -R "$THEME_DIR" "$WORK/$name"
}

# Ensure the dedicated zellij session exists and has the prompt + editor panes.
ensure_live_session() {
  local need=1
  if session_alive && [ -S "$RUN_DIR/nvim-zj.sock" ] \
    && "$NVIM" --server "$RUN_DIR/nvim-zj.sock" --remote-expr '1' >/dev/null 2>&1; then
    need=0
    pass "session.zellij.reused" "$SESSION has a live Neovim pane"
  fi
  if [ "$need" = "1" ]; then
    if session_alive; then
      zellij_ctl delete-session --force "$SESSION" >/dev/null 2>&1 || true
      sleep 0.6
    fi
    rm -f "$RUN_DIR/nvim-zj.sock"
    zellij_sandbox --config-dir "$ZELLIJ_CFG" attach --create-background "$SESSION" \
      -- "${PANE_ENV[@]}" "$FISH" -i >/dev/null 2>&1 || true
    for _ in $(seq 1 40); do session_alive && break; sleep 0.2; done
    if ! session_alive; then return 1; fi
    sleep 0.5
    local tabid
    tabid="$(zellij_ctl --session "$SESSION" action list-tabs 2>/dev/null | awk 'NR==2 {print $1}')"
    zellij_ctl --session "$SESSION" action rename-tab-by-id "${tabid:-0}" live >/dev/null 2>&1 || true
    zellij_ctl --session "$SESSION" action new-pane --direction right --name editor -- \
      "${PANE_ENV[@]}" "$NVIM" --listen "$RUN_DIR/nvim-zj.sock" \
      -u "$HOME_DIR/.config/nvim/init.lua" -c 'syntax enable' \
      -c "luafile $HOME_DIR/.config/nvim/e2e.lua" "$FIXTURE" >/dev/null 2>&1 || true
    if ! wait_socket "$RUN_DIR/nvim-zj.sock" 25; then return 1; fi
    pass "session.zellij.created" "$SESSION live tab with editor and prompt panes"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Phase A: first theme
# ---------------------------------------------------------------------------
wait_phase phaseA || abort "harness.phaseA" "phaseA dump missing"
snapshot_theme themeA
run_checker palette "$THEME_DIR" --home "$HOME_DIR" --source theme --theme-id "$THEME_A"

if ! ensure_live_session; then
  abort "session.zellij" "could not create or reuse $SESSION"
fi

# The persistent session's live kitty window attaches here every run. kitty keeps
# the real HOME so its zellij client resolves the session name; its copied
# config resolves the sandbox theme include to an absolute path so the user's
# real theme file is never read or shown.
sed "s|~/.config/palette/theme/kitty.conf|$THEME_DIR/kitty.conf|g" \
  "$HOME_DIR/.config/kitty/kitty.conf" > "$WORK/kitty-live.conf"
env -u ZELLIJ -u ZELLIJ_SESSION_ID -u ZELLIJ_SESSION_NAME -u ZELLIJ_PANE_ID \
  HOME="$REAL_HOME" XDG_CONFIG_HOME="$HOME_DIR/.config" \
  XDG_DATA_HOME="$HOME_DIR/.local/share" XDG_CACHE_HOME="$HOME_DIR/.cache" \
  TMPDIR="$REAL_TMPDIR" TERM=xterm-256color \
  PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  "$KITTY" --config "$WORK/kitty-live.conf" \
    -o "listen_on=unix:$TMP_DIR/palette-kitty-{kitty_pid}" \
    -T "palette-e2e-kitty" \
    "$ZELLIJ" --config-dir "$ZELLIJ_CFG" attach "$SESSION" >"$WORK/kitty.log" 2>&1 &
KITTY_PID=$!
echo "$KITTY_PID" > "$WORK/kitty.pid"

KITTY_SOCKET="$TMP_DIR/palette-kitty-$KITTY_PID"
if ! wait_socket "$KITTY_SOCKET" 30; then
  abort "live.kitty" "kitty did not open its managed socket at $KITTY_SOCKET"
fi
sleep 1.0

remote_pid "$RUN_DIR/nvim-zj.sock" > "$WORK/pidA-zj.txt"
run_checker nvim "$RUN_DIR/nvim-zj.sock" "$THEME_DIR" zj-nvim
run_checker kitty "$KITTY" "$KITTY_SOCKET" "$THEME_DIR" kitty
run_checker fish "$HOME_DIR" "$THEME_DIR" fish

PANE_LIST="$(zellij_ctl --session "$SESSION" action list-panes -t 2>/dev/null || true)"
LIVE_TERMINALS="$(printf '%s\n' "$PANE_LIST" | awk 'NR > 1 && $5 == "terminal" { n++ } END { print n + 0 }')"
if printf '%s\n' "$PANE_LIST" | grep -q 'live' && [ "${LIVE_TERMINALS:-0}" -ge 2 ]; then
  pass "session.zellij.layout" "live tab with $LIVE_TERMINALS terminal panes"
else
  fail "session.zellij.layout" "expected a live tab with prompt + editor panes"
fi
zellij_ctl --session "$SESSION" action dump-screen -p terminal_0 --path "$WORK/promptA.txt" >/dev/null 2>&1 || true
for _ in $(seq 1 20); do
  if [ -f "$WORK/promptA.txt" ] && grep -q '❯' "$WORK/promptA.txt"; then break; fi
  sleep 0.25
  zellij_ctl --session "$SESSION" action dump-screen -p terminal_0 --path "$WORK/promptA.txt" >/dev/null 2>&1 || true
done
if [ -f "$WORK/promptA.txt" ] && grep -q '❯' "$WORK/promptA.txt"; then
  pass "session.zellij.starshipPrompt" "prompt pane rendered Starship's glyph"
else
  fail "session.zellij.starshipPrompt" "Starship prompt not visible in the fish pane"
fi

touch "$WORK/sync-a"
wait_capture "$WORK/captures/A-kitty.png" 25 || abort "capture.A.kitty" "Palette did not capture the kitty screen"

env -u ZELLIJ -u ZELLIJ_SESSION_ID -u ZELLIJ_SESSION_NAME -u ZELLIJ_PANE_ID \
  HOME="$HOME_DIR" XDG_CONFIG_HOME="$HOME_DIR/.config" \
  XDG_DATA_HOME="$HOME_DIR/.local/share" XDG_CACHE_HOME="$HOME_DIR/.cache" \
  TMPDIR="$TMP_DIR/" TERM=xterm-256color \
  PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  "$NEOVIDE" --neovim-bin "$NVIM" --no-fork --size 1000x700 -- \
    --listen "$WORK/nvim-neovide.sock" \
    -u "$HOME_DIR/.config/nvim/init.lua" -c 'syntax enable' \
    -c "luafile $HOME_DIR/.config/nvim/e2e.lua" \
    -c 'let g:palette_e2e_neovide=1' "$FIXTURE" >"$WORK/neovide.log" 2>&1 &
NEOVIDE_PID=$!
echo "$NEOVIDE_PID" > "$WORK/neovide.pid"
if ! wait_socket "$WORK/nvim-neovide.sock" 30; then
  abort "live.neovide" "Neovide did not start its Neovim listener"
fi
sleep 1.0
remote_pid "$WORK/nvim-neovide.sock" > "$WORK/pidA-neovide.txt"
run_checker nvim "$WORK/nvim-neovide.sock" "$THEME_DIR" neovide-nvim
touch "$WORK/sync-a2"

# ---------------------------------------------------------------------------
# Phase B: second theme applied while Neovim/Neovide/kitty/fish are live
# ---------------------------------------------------------------------------
wait_phase phaseB || abort "harness.phaseB" "phaseB dump missing"
snapshot_theme themeB
run_checker palette "$THEME_DIR" --home "$HOME_DIR" --source theme --theme-id "$THEME_B"
run_checker changed "$WORK/themeA" "$WORK/themeB" liveRetheme
run_checker nvim "$RUN_DIR/nvim-zj.sock" "$THEME_DIR" zj-nvim
run_checker nvim "$WORK/nvim-neovide.sock" "$THEME_DIR" neovide-nvim
run_checker kitty "$KITTY" "$KITTY_SOCKET" "$THEME_DIR" kitty
run_checker fish "$HOME_DIR" "$THEME_DIR" fish
if grep -q '"note" : "Reloaded 1 kitty window"' "$WORK/phaseB.json"; then
  pass "kitty.reloadIsolated" "only the harness kitty socket was recoloured"
else
  fail "kitty.reloadIsolated" "expected kitty's reload note to name exactly 1 window"
fi

pidB_zj="$(remote_pid "$RUN_DIR/nvim-zj.sock")"
pidB_neovide="$(remote_pid "$WORK/nvim-neovide.sock")"
pidA_zj="$(cat "$WORK/pidA-zj.txt" 2>/dev/null || true)"
pidA_neovide="$(cat "$WORK/pidA-neovide.txt" 2>/dev/null || true)"
if [ -n "$pidA_zj" ] && [ "$pidA_zj" = "$pidB_zj" ] \
  && [ -n "$pidA_neovide" ] && [ "$pidA_neovide" = "$pidB_neovide" ] \
  && kill -0 "$KITTY_PID" 2>/dev/null && kill -0 "$NEOVIDE_PID" 2>/dev/null; then
  pass "live.sameProcesses" "Neovim/Neovide/kitty kept their PIDs across the apply"
else
  fail "live.sameProcesses" "a live process or listener restarted"
fi

touch "$WORK/sync-b"

# ---------------------------------------------------------------------------
# Phase C: wallpaper Faithful
# ---------------------------------------------------------------------------
wait_phase phaseC || abort "harness.phaseC" "phaseC dump missing"
snapshot_theme themeC
run_checker palette "$THEME_DIR" --home "$HOME_DIR" --source wallpaper --variant faithful
run_checker nvim "$RUN_DIR/nvim-zj.sock" "$THEME_DIR" zj-nvim
run_checker nvim "$WORK/nvim-neovide.sock" "$THEME_DIR" neovide-nvim
run_checker kitty "$KITTY" "$KITTY_SOCKET" "$THEME_DIR" kitty
run_checker fish "$HOME_DIR" "$THEME_DIR" fish
touch "$WORK/sync-c"

# ---------------------------------------------------------------------------
# Phase D: wallpaper Vivid
# ---------------------------------------------------------------------------
wait_phase phaseD || abort "harness.phaseD" "phaseD dump missing"
snapshot_theme themeD
run_checker palette "$THEME_DIR" --home "$HOME_DIR" --source wallpaper --variant vivid --faithful-dir "$WORK/themeC"
run_checker changed "$WORK/themeC" "$WORK/themeD" liveVivid
run_checker nvim "$RUN_DIR/nvim-zj.sock" "$THEME_DIR" zj-nvim
run_checker nvim "$WORK/nvim-neovide.sock" "$THEME_DIR" neovide-nvim
run_checker kitty "$KITTY" "$KITTY_SOCKET" "$THEME_DIR" kitty
run_checker fish "$HOME_DIR" "$THEME_DIR" fish

# Real window captures, when Screen Recording is granted to Palette (launched
# via open so TCC attributes `screencapture` to Palette).
blank_captures=0
total_captures=0
for capture in A-kitty A-neovide B-neovide D-neovide; do
  png="$WORK/captures/$capture.png"
  if [ -s "$png" ]; then
    total_captures=$((total_captures + 1))
    if "$WORK/checker" blank "$png" >/dev/null 2>&1; then
      blank_captures=$((blank_captures + 1))
    fi
  fi
done
if compgen -G "$WORK/captures/*.tcc-blocked" >/dev/null 2>&1; then
  skip "pixels.capture" "TCC-BLOCKED: Screen Recording is not granted to $BUNDLE; palette contract + live app state verified instead"
elif [ "$total_captures" -gt 0 ] && [ "$blank_captures" = "$total_captures" ]; then
  skip "pixels.capture" "TCC-BLOCKED: $BUNDLE's screencapture returned $blank_captures/$total_captures all-black frames (Screen Recording is not effective for this build); palette contract + live app state verified instead"
else
  for spec in \
    "A-kitty|themeA||$WORK/kitty.pid" \
    "A-neovide|themeA||$WORK/neovide.pid" \
    "B-neovide|themeB||$WORK/neovide.pid" \
    "D-neovide|themeD|vivid|$WORK/neovide.pid"; do
    IFS='|' read -r capture theme variant pidfile <<<"$spec"
    png="$WORK/captures/$capture.png"
    if [ ! -s "$png" ]; then
      fail "pixels.$capture" "capture missing"
      continue
    fi
    if [ -n "$variant" ]; then
      run_checker pixels "$png" "$WORK/$theme" --variant "$variant" --pidfile "$pidfile" --label "pixels.$capture"
    else
      run_checker pixels "$png" "$WORK/$theme" --pidfile "$pidfile" --label "pixels.$capture"
    fi
  done
fi
touch "$WORK/sync-d"

# ---------------------------------------------------------------------------
# Let Palette finish the provider smoke matrix and exit on its own.
# ---------------------------------------------------------------------------
for _ in $(seq 1 160); do
  if ! kill -0 "$app_pid" 2>/dev/null; then break; fi
  sleep 0.25
done
if kill -0 "$app_pid" 2>/dev/null; then
  kill -TERM "$app_pid" 2>/dev/null || true
  kill -KILL "$app_pid" 2>/dev/null || true
  app_pid=""
  abort "script.finished" "Palette did not finish after the provider matrix"
fi
app_pid=""

if [ ! -f "$LOG" ]; then
  abort "script.log" "Palette log missing at $LOG"
fi
if grep -qx 'SCRIPT OK' "$WORK/palette.stdout" 2>/dev/null || grep -q 'Script finished: failures=0' "$LOG"; then
  pass "script.finished" "one Palette launch finished all phases with failures=0"
else
  fail "script.finished" "$(grep -E 'SCRIPT |Script finished' "$WORK/palette.stdout" "$LOG" 2>/dev/null | tail -2 | tr '\n' ' ')"
  if [ -s "$WORK/palette.stderr" ]; then tail -10 "$WORK/palette.stderr" | sed 's/^/    stderr: /'; fi
fi
if grep -q 'Unknown script step' "$LOG"; then
  fail "script.steps" "$(grep 'Unknown script step' "$LOG" | tail -1)"
fi
if grep -q 'Zellij: switched the theme in 1 running session(s)' "$LOG" && ! grep -Eq 'switched the theme in ([2-9]|[0-9]{2,}) running session' "$LOG"; then
  pass "zellij.reload" "theme switch reached only $SESSION"
else
  fail "zellij.reload" "expected a single-session zellij theme switch in the log"
fi

PROVIDERS_OUT="$(ATLAS_REVIEW_LOG="$ATLAS_REVIEW_LOG" ATLAS_FIXTURE_DIR="$ATLAS_FIXTURE_DIR" \
  bash "$PROVIDERS" check "$WORK/providers" "$WORK/checker" 2>&1)" || true
while IFS= read -r line; do
  [ -n "$line" ] && emit_line "$line"
done <<< "$PROVIDERS_OUT"

# ---------------------------------------------------------------------------
# Isolation checks: the user's sessions and configs are untouched.
# ---------------------------------------------------------------------------
user_sessions_after="$(list_sessions_names | grep -vx "$SESSION" || true)"
if [ "$user_sessions_before" = "$user_sessions_after" ]; then
  pass "isolation.userZellijSessions" "user sessions unchanged: $(printf '%s' "$user_sessions_after" | tr '\n' ' ')"
else
  fail "isolation.userZellijSessions" "user session list changed"
fi

: > "$WORK/user-configs.after"
for f in "${USER_FILES[@]}"; do
  if [ -e "$f" ]; then shasum -a 256 "$f" >> "$WORK/user-configs.after"; fi
done
if diff -q "$WORK/user-configs.before" "$WORK/user-configs.after" >/dev/null 2>&1; then
  pass "isolation.userConfigs" "real kitty/zellij/nvim/fish/starship/palette configs unchanged"
else
  fail "isolation.userConfigs" "a real user config changed"
fi

finalize 0
