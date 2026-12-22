#!/bin/bash
# Refuses a release while an OpenSpec change still has unchecked tasks or a spec
# does not validate. 2.21.0 shipped with 1 of 8 tasks open because nothing
# checked the trackers, only that the specs parsed.
#
#   scripts/release-check.sh
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

# The CLI is not installed on the runner; fetch the pinned copy and verify its
# tarball integrity before running it. Local installs are used as-is.
OPENSPEC_VERSION="2.2.0"
OPENSPEC_INTEGRITY="sha512-tSLMp9NhjF8zqNI53lZcaeVOFxE25pmMA7WZDsHZbK1Rds4R6nXeCm3mSxvBN1DdiDbKPBHuEkoJrBzF3PVacA=="
OPENSPEC_TARBALL_URL="https://registry.npmjs.org/@fission-ai/openspec/-/openspec-${OPENSPEC_VERSION}.tgz"

if command -v openspec >/dev/null 2>&1; then
  OPENSPEC=(openspec)
else
  if ! command -v node >/dev/null 2>&1; then
    echo "release-check: node is required to run the pinned OpenSpec CLI" >&2
    exit 1
  fi
  if ! command -v curl >/dev/null 2>&1; then
    echo "release-check: curl is required to fetch the pinned OpenSpec CLI" >&2
    exit 1
  fi
  if ! command -v npm >/dev/null 2>&1; then
    echo "release-check: npm is required to install the pinned OpenSpec CLI dependencies" >&2
    exit 1
  fi
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/palette-openspec.XXXXXX")"
  cleanup() { rm -rf "$tmp"; }
  trap cleanup EXIT INT TERM
  tarball="$tmp/openspec-${OPENSPEC_VERSION}.tgz"
  curl -fsSL --proto '=https' --tlsv1.2 "$OPENSPEC_TARBALL_URL" -o "$tarball"
  actual="sha512-$(node -e '
    const crypto = require("crypto");
    const fs = require("fs");
    const hash = crypto.createHash("sha512").update(fs.readFileSync(process.argv[1])).digest("base64");
    process.stdout.write(hash);
  ' "$tarball")"
  if [ "$actual" != "$OPENSPEC_INTEGRITY" ]; then
    echo "release-check: OpenSpec tarball integrity mismatch (expected $OPENSPEC_INTEGRITY, got $actual)" >&2
    exit 1
  fi
  if ! npm install --ignore-scripts --no-save --no-package-lock --no-audit --no-fund \
    --prefix "$tmp" "$tarball" >/dev/null 2>"$tmp/npm.err"; then
    cat "$tmp/npm.err" >&2
    echo "release-check: could not install the verified OpenSpec tarball" >&2
    exit 1
  fi
  OPENSPEC=(node "$tmp/node_modules/@fission-ai/openspec/bin/openspec.js")
fi

if ! listing="$("${OPENSPEC[@]}" list --json 2>&1)"; then
  printf '%s\n' "$listing" >&2
  echo "release-check: openspec list failed" >&2
  exit 1
fi
pending="$(printf '%s\n' "$listing" | jq -r '
  .changes[]
  | select(.completedTasks != .totalTasks)
  | "\(.name): \(.completedTasks)/\(.totalTasks) tasks"')"

if [ -n "$pending" ]; then
  printf '%s\n' "$pending"
  echo "incomplete changes: finish the tasks or archive the change before releasing"
  exit 1
fi

if ! output="$("${OPENSPEC[@]}" validate --all --strict 2>&1)"; then
  printf '%s\n' "$output" >&2
  exit 1
fi

echo "release check ok (no incomplete changes, specs valid)"
