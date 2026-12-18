#!/bin/bash
# End-to-end flows against the built app bundle. Each flow gets a fresh,
# isolated home and config/state/cache directory, drives the real app through
# PALETTE_SCRIPT, and fails on a non-zero exit or a missing artifact.
#
# Only things a shipped bundle can prove live here: real AppKit window
# placement, real Carbon hotkey registration, the terminate request, the cold
# launch round-trip, and that the process leaves nothing behind. Behaviour that
# can be asserted against the controller runs in `swift test` instead
# (Tests/PaletteTests/ControllerIntegrationTests.swift and friends).
#
#   Scripts/e2e.sh
set -euo pipefail

cd "$(dirname "$0")/.."

APP="build/Palette.app/Contents/MacOS/Palette"
# Builds and the test app yield to whatever the user is doing.
bg() { nice -n 10 taskpolicy -b "$@"; }
# A stale bundle exercises old code and passes: rebuild whenever sources moved.
bundle_is_stale() {
  [ ! -x "$APP" ] && return 0
  find Sources Resources Package.swift Package.resolved \
    -newer "$APP" -type f 2>/dev/null | grep -q .
}

if bundle_is_stale; then
  bg make app
fi

failed=0
flow_pids=()
flow_logs=()

# No Palette process may outlive the harness, even on Ctrl-C or a failure.
cleanup() {
  for pid in "${flow_pids[@]:-}"; do
    kill -TERM "$pid" 2>/dev/null || true
  done
}
trap cleanup EXIT INT TERM

# run_flow <name> <script> [required file] [check function] [prep function]
# %DIR% in the script and required path expands to the flow's temp directory.
# The optional check function runs with the temp directory before it is deleted,
# for assertions the script grammar cannot express (JSON frames, process lists).
# The optional prep function seeds the flow's config before launch.
run_flow() {
  local name="$1" script="$2" required="${3:-}" check="${4:-}" prep="${5:-}"
  local dir
  dir="$(mktemp -d "${TMPDIR:-/tmp}/palette-e2e-$name.XXXXXX")"
  script="${script//%DIR%/$dir}"
  required="${required//%DIR%/$dir}"
  local log="$dir/app.log"
  if [ -n "$prep" ]; then
    mkdir -p "$dir/config"
    "$prep" "$dir"
  fi

  PALETTE_SCRIPT="$script" \
  PALETTE_HOME="$dir/home" \
  PALETTE_CONFIG_DIR="$dir/config" \
  PALETTE_STATE_DIR="$dir/state" \
  PALETTE_CACHE_DIR="$dir/cache" \
  PALETTE_SUPPORT_DIR="$dir/support" \
  PALETTE_FORCE_HOTKEYS="${FORCE_HOTKEYS:-0}" \
    nice -n 10 taskpolicy -b "$APP" >"$log" 2>&1 &
  local child_pid=$!
  trap 'kill -TERM "$child_pid" 2>/dev/null || true' TERM INT

  # The script itself exits; the watchdog only catches a hung launch.
  local ticks=0
  while kill -0 "$child_pid" 2>/dev/null && [ "$ticks" -lt 160 ]; do
    sleep 0.25
    ticks=$((ticks + 1))
  done
  if kill -0 "$child_pid" 2>/dev/null; then
    kill -9 "$child_pid" 2>/dev/null || true
    echo "FAIL $name: timed out"
    tail -20 "$log" | sed 's/^/    /'
    return 1
  fi

  local status=0
  wait "$child_pid" || status=$?
  child_pid=""

  if [ "$status" -ne 0 ] || ! grep -q "SCRIPT OK" "$log"; then
    echo "FAIL $name (exit $status)"
    tail -20 "$log" | sed 's/^/    /'
    return 1
  fi

  # A scripted run must never take focus: the app logs every quiet show.
  if ! grep -q "without activation" "$log"; then
    echo "FAIL $name: no quiet-presentation log line"
    tail -20 "$log" | sed 's/^/    /'
    return 1
  fi

  if [ -n "$required" ] && [ ! -s "$required" ]; then
    echo "FAIL $name: missing $required"
    return 1
  fi

  if [ -n "$check" ] && ! "$check" "$dir" "$log"; then
    echo "FAIL $name: check failed"
    return 1
  fi

  rm -rf "$dir"
  echo "PASS $name"
  return 0
}

# Flows are independent isolated homes, so they run concurrently; output is
# printed in declaration order once each finishes.
start_flow() {
  local name="$1"
  shift
  local out
  out="$(mktemp "${TMPDIR:-/tmp}/palette-e2e-result-XXXXXX")"
  flow_logs+=("$out")
  ( run_flow "$name" "$@" ) >"$out" 2>&1 &
  flow_pids+=($!)
}

wait_flows() {
  local i st
  for i in "${!flow_pids[@]}"; do
    st=0
    wait "${flow_pids[$i]}" || st=$?
    cat "${flow_logs[$i]}"
    rm -f "${flow_logs[$i]}"
    if [ "$st" -ne 0 ]; then failed=1; fi
  done
  flow_pids=()
  flow_logs=()
}

# The controller's own behaviour (search reset, panel modes, menu picker,
# cheatsheets, theme/wallpaper apply) runs in swift test. What remains here is
# what only the assembled bundle can answer.

# Default global hotkeys are Carbon registrations against the live keyboard
# layout: only a running app can prove they all take, and that none lost to
# another owner. The script mode opt-in exists for exactly this.
check_hotkeys() {
  local log="$2"
  local registered
  registered="$(grep -c "Hotkey registered:" "$log" || true)"
  if [ "$registered" -ne 11 ]; then
    echo "    registered $registered hotkeys, expected 11"
    { grep "Hotkey" "$log" || true; } | tail -20 | sed 's/^/    /'
    return 1
  fi
  if grep -q "is unavailable\|unavailable:" "$log"; then
    echo "    a hotkey was unavailable"
    grep "Hotkey" "$log" | grep -i "unavailable" | sed 's/^/    /'
    return 1
  fi
}
# A running Palette already owns the same keys, so the defaults cannot be
# registered twice. CI has none; a workstation usually does.
if pgrep -x Palette >/dev/null 2>&1; then
  echo "SKIP hotkeys: a Palette process is running and holds the default shortcuts"
else
  FORCE_HOTKEYS=1 start_flow hotkeys \
    'wait_until=registeredHotkeys=11;timeout=15; show; wait=0.2; dump=%DIR%/state.json; exit' \
    '%DIR%/state.json' check_hotkeys
  FORCE_HOTKEYS=0
fi

# A real NSPanel must land at the configured size inside the active screen's
# visible frame, and a capture request (which needs Screen Recording TCC, not
# granted on CI) must not take the panel down with it.
# One display keeps the screenshot direct on every CI/local screen layout; the
# two-display chooser path has its own flow below.
start_flow panel-geometry-capture \
  'show; wait=0.8; assert=panelGeometryOK=true; capture_displays=1; shot; wait=1.5; assert=panelVisible=true; exit'

# Editing the query resets the selected row to the top; a same-query refresh
# keeps a row the user moved to.
# A bound emoji query is deterministic on every runner (the empty-query app
# index can stay empty on a bare CI machine).
start_flow search-selection-reset \
  'show; query=/emoji face; wait_until=itemCount>1;timeout=15; key=down; assert=selectionIndex=1; refresh; wait=0.5; assert=selectionIndex=1; query=/emoji fac; assert=selectionIndex=0; wait=0.5; assert=selectionIndex=0; exit'

# Spotlight is off for these users, so a stray ⌘Q must dismiss, not quit.
# Reaching dump/exit proves the process survived the terminate request.
start_flow quit-intercepted \
  'show; wait=0.6; quit; wait=0.4; assert=panelVisible=false; dump=%DIR%/state.json; exit' \
  '%DIR%/state.json'

# A cold launch with nothing but an isolated home must accept the whole script
# grammar and write a parseable dump.
check_dump() {
  plutil -extract panelVisible raw -o - "$1/state.json" >/dev/null
}
start_flow cold-launch-script \
  'show; wait=0.7; query=session; wait=0.5; dump=%DIR%/state.json; exit' \
  '%DIR%/state.json' check_dump

# With a faked two-display list, shot opens the non-activating chooser, the
# highlight can move, its content view snapshots, and Escape closes it cleanly.
start_flow capture-display-chooser \
  'capture_displays=2; shot; wait_until=captureChooserOpen=true;timeout=5; wait=0.4; assert=captureChooserSelection>0; capture_chooser_select=2; assert=captureChooserSelection=2; capture_chooser_snapshot=%DIR%/chooser.png; capture_chooser_cancel; wait=0.3; assert=captureChooserOpen=false; exit' \
  '%DIR%/chooser.png'

# The recording options selection state, region selector preview and confirm
# flow render headlessly without painting over the screen.
check_recording_region_options() {
  local dir="$1"
  [ -s "$dir/options-empty.png" ] && [ -s "$dir/selector.png" ] && [ -s "$dir/options-region.png" ]
}
start_flow recording-region-options \
  'recording_options; wait=0.5; recording_area=selection; wait=0.4; recording_options_snapshot=%DIR%/options-empty.png; region_selector; region_selector_drag=180,200,960,680; wait=0.3; region_selector_snapshot=%DIR%/selector.png; region_selector_confirm; wait=0.4; recording_options_snapshot=%DIR%/options-region.png; exit' \
  '%DIR%/selector.png' check_recording_region_options

# The glass options bar in all three target states plus the recording control
# bar, rendered headlessly with a faked two-display list.
check_recording_glass_controls() {
  local dir="$1"
  [ -s "$dir/options-screen.png" ] && [ -s "$dir/options-display.png" ] \
    && [ -s "$dir/options-selection-empty.png" ] && [ -s "$dir/options-selection.png" ] \
    && [ -s "$dir/control.png" ]
}
start_flow recording-glass-controls \
  'capture_displays=2; recording_options; wait=0.5; recording_area=screen; wait=0.4; recording_options_snapshot=%DIR%/options-screen.png; recording_area=display; recording_display=2; wait=0.4; recording_options_snapshot=%DIR%/options-display.png; recording_area=selection; wait=0.4; recording_options_snapshot=%DIR%/options-selection-empty.png; recording_region=120,80,640,360; wait=0.4; recording_options_snapshot=%DIR%/options-selection.png; recording_control_show; wait=0.3; recording_control_elapsed=12; wait=0.3; recording_control_snapshot=%DIR%/control.png; exit' \
  '%DIR%/control.png' check_recording_glass_controls

wait_flows

if [ "$failed" -ne 0 ]; then
  echo "e2e failed"
  exit 1
fi

# Belt and braces: no Palette process may outlive the run.
leftover="$(pgrep -f "$(pwd)/$APP" || true)"
if [ -n "$leftover" ]; then
  echo "FAIL leftover Palette process: $leftover"
  exit 1
fi
echo "e2e ok"
