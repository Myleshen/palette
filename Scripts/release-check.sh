#!/bin/bash
# Refuses a release while an OpenSpec change still has unchecked tasks or a spec
# does not validate. 2.21.0 shipped with 1 of 8 tasks open because nothing
# checked the trackers, only that the specs parsed.
#
#   scripts/release-check.sh
set -euo pipefail

cd "$(dirname "$0")/.."

# The CLI is not installed on the runner; the pinned npx copy is the version
# local installs carry.
OPENSPEC="openspec"
command -v openspec >/dev/null || OPENSPEC="npx --yes @fission-ai/openspec@2.2.0"

# The "Rules for 'specs'" warnings come from the OpenSpec config itself, not
# from any change, so they are dropped instead of drowning the real result.
pending="$($OPENSPEC list --json 2>/dev/null | jq -r '
  .changes[]
  | select(.completedTasks != .totalTasks)
  | "\(.name): \(.completedTasks)/\(.totalTasks) tasks"')"

if [ -n "$pending" ]; then
  printf '%s\n' "$pending"
  echo "incomplete changes: finish the tasks or archive the change before releasing"
  exit 1
fi

if ! output="$($OPENSPEC validate --all --strict 2>&1)"; then
  printf '%s\n' "$output" | grep -v "Rules for 'specs'" >&2 || true
  exit 1
fi

echo "release check ok (no incomplete changes, specs valid)"
