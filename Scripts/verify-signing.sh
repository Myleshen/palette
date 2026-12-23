#!/bin/bash
# Local signature check for a built bundle:
#   Scripts/verify-signing.sh [path/to/Palette.app]
# Verifies the app and every nested executable strictly, then checks
# notarization only when the bundle actually carries a Developer ID signature.
set -euo pipefail

app="${1:-build/Palette.app}"
if [ ! -d "$app" ]; then
  echo "verify-signing: $app not found; run make app first" >&2
  exit 1
fi

codesign --verify --strict --verbose=2 "$app"

nested=("$app/Contents/Helpers/palette")
shopt -s nullglob
for plugin in "$app"/Contents/Resources/Plugins/*/*; do
  if [ -f "$plugin" ] && [ -x "$plugin" ]; then
    nested+=("$plugin")
  fi
done
shopt -u nullglob
for binary in "${nested[@]}"; do
  codesign --verify --strict --verbose=2 "$binary"
done

info="$(codesign -dv --verbose=4 "$app" 2>&1 || true)"
if printf '%s\n' "$info" | grep -q "Authority=Developer ID Application"; then
  printf '%s\n' "$info" | grep -E '^(Identifier|TeamIdentifier|Authority|Timestamp|Runtime Version|flags)=' || true
  spctl --assess --type execute --verbose=2 "$app"
  xcrun stapler validate "$app"
  echo "verify-signing: Developer ID signature and notarization ticket ok"
else
  printf '%s\n' "$info" | grep -E '^(Identifier|Signature|CDHash|flags)=' || true
  echo "verify-signing: ad-hoc signature ok (not notarized)"
fi
