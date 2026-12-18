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
    # Atlas bulk review: tick both sandbox inbox docs with Space, confirm the
    # batch row, and dump the selection and post-review state.
    printf 'query=/atlas review; wait=0.8; focus=list; key=down; key=space; wait=0.8;'
    printf 'key=down; key=space; wait=0.8; dump=%s/atlas-review-selected.json;' "$DIR"
    printf 'assert=selectedCount=2; assert=firstTitle~=^Review 2 selected$;'
    printf 'key=up; key=up; key=up; key=enter; wait=0.4;'
    printf 'assert=promptTitle~=Mark 2 documents; key=enter; wait=1.2;'
    printf 'dump=%s/atlas-review-done.json; assert=selectedCount=0;' "$DIR"
    printf 'assert=firstTitle=Mark all 2 reviewed; assert=statusMessage~=Reviewed 2 documents; '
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
    "$CHECKER" provider "$DIR/atlas-review-selected.json" atlas \
      --title-regex '^Review 2 selected$' --label provider.atlasReviewSelected || rc=1
    "$CHECKER" provider "$DIR/atlas-review-done.json" atlas \
      --title-regex '^Mark all 2 reviewed$' --label provider.atlasReviewDone || rc=1
    "$CHECKER" selection "$DIR/atlas-review-selected.json" 2 2 provider.atlasReviewSelection || rc=1
    "$CHECKER" selection "$DIR/atlas-review-done.json" 0 2 provider.atlasReviewReset || rc=1
    if [ -n "${ATLAS_REVIEW_LOG:-}" ] && [ -n "${ATLAS_FIXTURE_DIR:-}" ]; then
      "$CHECKER" argv "$ATLAS_REVIEW_LOG" provider.atlasReviewArgv \
        CALL review "$ATLAS_FIXTURE_DIR/atlas-alpha.md" "$ATLAS_FIXTURE_DIR/atlas beta.md" || rc=1
    else
      echo "SKIP provider.atlasReviewArgv — ATLAS_REVIEW_LOG/ATLAS_FIXTURE_DIR not set"
    fi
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
