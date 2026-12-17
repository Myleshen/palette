#!/bin/bash
# Provider smoke matrix for the local live harness.
#
#   providers.sh steps <dump-dir>             emits PALETTE_SCRIPT steps
#   providers.sh check <dump-dir> <checker>   verifies the dumps
#
# Each entry is: label|query|expected-provider|title-regex|kind
# kind=row expects a row from that provider; kind=route expects the provider's
# section label (used for providers with no deterministic local rows).
# Add rows here as providers grow; network/credential providers stay skipped.
set -euo pipefail

MATRIX=(
  "apps|Finder|apps|Finder|row"
  "files|/edit test_buffer|neo|test_buffer|slowrow"
  "clip|/clip|clip||route"
  "emoji|/emoji heart|emoji|Heart|row"
  "calc|/calc 2+2*3|calc|^8$|row"
  "atlas|/atlas|atlas|.+|row"
  "theme|/theme catppuccin|theme|Catppuccin|row"
  "bookmark|/bookmark palette|bookmark|Palette E2E|row"
  "cheat|/cheat e2e|cheat|e2e-cheatsheet|row"
  "web|/web example.com|web|Example|row"
  "port|/port|port||route"
  "zj|/zj palette-testing-local|zj|^palette-testing-local$|row"
)

SKIPPED=(
  "prts|the prts trigger is not registered in this tree; the local /port provider is checked instead"
  "gh|GitHub needs auth/network; /atlas covers the optional local provider without them"
)

case "${1:-}" in
  steps)
    DIR="${2:?usage: providers.sh steps <dump-dir>}"
    printf 'show; '
    for entry in "${MATRIX[@]}"; do
      IFS='|' read -r label query provider pattern kind <<<"$entry"
      if [ "$kind" = "slowrow" ]; then
        printf 'query=%s; wait=4.5; query=%s; wait=0.8; dump=%s/%s.json; ' "$query" "$query" "$DIR" "$label"
      else
        printf 'query=%s; wait=0.8; dump=%s/%s.json; ' "$query" "$DIR" "$label"
      fi
    done
    printf 'hide; '
    ;;
  check)
    DIR="${2:?usage: providers.sh check <dump-dir> <checker>}"
    CHECKER="${3:?usage: providers.sh check <dump-dir> <checker>}"
    rc=0
    for entry in "${MATRIX[@]}"; do
      IFS='|' read -r label query provider pattern kind <<<"$entry"
      dump="$DIR/$label.json"
      if [ "$kind" = "route" ]; then
        if ! "$CHECKER" scope "$dump" '^[A-Za-z].*' "provider.$label"; then
          rc=1
        fi
      else
        if ! "$CHECKER" provider "$dump" "$provider" --title-regex "$pattern"; then
          rc=1
        fi
      fi
    done
    for entry in "${SKIPPED[@]}"; do
      IFS='|' read -r label reason <<<"$entry"
      echo "SKIP provider.$label — $reason"
    done
    exit "$rc"
    ;;
  *)
    echo "usage: providers.sh steps <dump-dir> | check <dump-dir> <checker>" >&2
    exit 2
    ;;
esac
