#!/usr/bin/env bash
# Publish a share build into a Skyline-Releases folder. Refuses Brian's Skyline folder and any
# destination that already holds sync.json or accuracy.json. Skyline.version is written last.
# Usage: scripts/publish-shared-release.sh <Skyline.app> [dest-dir]
# Never point dest at the live iCloud folder unless Brian has asked to publish.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:?path to Skyline.app}"
DEST="${2:-$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline-Releases}"

plist_print() {
  local key="$1" file="$2"
  if [[ -n "${SKYLINE_PLISTBUDDY:-}" ]]; then
    "$SKYLINE_PLISTBUDDY" -c "Print :$key" "$file" 2>/dev/null || true
  elif [[ -x /usr/libexec/PlistBuddy ]]; then
    /usr/libexec/PlistBuddy -c "Print :$key" "$file" 2>/dev/null || true
  else
    python3 - "$key" "$file" <<'PY' 2>/dev/null || true
import plistlib, sys
key, path = sys.argv[1], sys.argv[2]
with open(path, "rb") as handle:
    data = plistlib.load(handle)
val = data.get(key, "")
print(val if not isinstance(val, bytes) else val.decode())
PY
  fi
}

note() {
  if [[ -n "${SKYLINE_PUBLISH_TRACE:-}" ]]; then
    printf '%s\n' "$1" >> "$SKYLINE_PUBLISH_TRACE"
  fi
}

atomic_write() {
  local target="$1"
  cat > "${target}.tmp"
  mv -f "${target}.tmp" "$target"
  note "$(basename "$target")"
}

[[ -d "$APP" ]] || { echo "No app at $APP" >&2; exit 1; }
APP_ID="$(plist_print CFBundleIdentifier "$APP/Contents/Info.plist" | tr -d '[:space:]')"
if [[ "$APP_ID" != "com.briangage.Skyline.share" ]]; then
  echo "REFUSING: $APP is '${APP_ID:-unknown}', not com.briangage.Skyline.share; nothing written." >&2
  exit 1
fi
base="$(basename "$DEST")"
if [[ "$base" != "Skyline-Releases" ]]; then
  echo "REFUSING: destination basename is $base, not Skyline-Releases; nothing written." >&2
  exit 1
fi
case "$DEST" in
  *"/CloudDocs/Skyline"|*"/CloudDocs/Skyline/"*)
    echo "REFUSING: destination is CloudDocs/Skyline; nothing written." >&2
    exit 1
    ;;
esac
if [[ -e "$DEST/sync.json" || -e "$DEST/accuracy.json" ]]; then
  echo "REFUSING: destination contains sync.json or accuracy.json; nothing written." >&2
  exit 1
fi

mkdir -p "$DEST"
BUILD="$(plist_print CFBundleVersion "$APP/Contents/Info.plist" | tr -d '[:space:]')"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"

if [[ -x /usr/bin/ditto ]]; then
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$DEST/.Skyline.zip.tmp"
else
  python3 - "$APP" "$DEST/.Skyline.zip.tmp" <<'PY'
import os, sys, zipfile
app, dest = sys.argv[1], sys.argv[2]
root = os.path.dirname(app.rstrip("/"))
with zipfile.ZipFile(dest, "w", zipfile.ZIP_DEFLATED) as archive:
    for dirpath, _, files in os.walk(app):
        for name in files:
            full = os.path.join(dirpath, name)
            archive.write(full, os.path.relpath(full, root))
PY
fi
mv -f "$DEST/.Skyline.zip.tmp" "$DEST/Skyline.zip"
note "Skyline.zip"

# Reuse the default publisher's hash writer so both feeds hash the same way.
# shellcheck source=publish-icloud.sh
source "$ROOT/scripts/publish-icloud.sh"
write_sha256_file "$DEST/Skyline.zip" "$DEST/Skyline.sha256"
# Second line is the zip's byte count. The installer refuses a short local zip instead of waiting out iCloud.
bytes="$(wc -c < "$DEST/Skyline.zip" | tr -d '[:space:]')"
printf '%s\n' "$bytes" >> "$DEST/Skyline.sha256"
note "Skyline.sha256"

BAKED="$(mktemp)"
if [[ -f "$APP/Contents/Resources/install-verified.sh" ]] && grep -q 'com.briangage.Skyline.share' "$APP/Contents/Resources/install-verified.sh"; then
  cp "$APP/Contents/Resources/install-verified.sh" "$BAKED"
else
  "$ROOT/scripts/bake-share-installer.sh" "$ROOT/scripts/install-verified.sh" "$BAKED"
fi
{
  echo '#!/bin/bash'
  cat "$ROOT/scripts/share-install-dest.sh"
  cat "$ROOT/scripts/install-command-header-share.sh"
  sed '1d' "$BAKED"
  cat "$ROOT/scripts/install-command-footer-share.sh"
} > "$DEST/.Install Skyline.command.tmp"
rm -f "$BAKED"
chmod 755 "$DEST/.Install Skyline.command.tmp"
mv -f "$DEST/.Install Skyline.command.tmp" "$DEST/Install Skyline.command"
note "Install Skyline.command"

if [[ -f "$APP/Contents/Resources/VERSION.txt" ]]; then
  cp "$APP/Contents/Resources/VERSION.txt" "$DEST/.VERSION.txt.tmp"
else
  printf 'Skyline build %s\ncommit %s\npublished %s\n' "$BUILD" "$COMMIT" "$(date '+%Y-%m-%d %H:%M %Z')" > "$DEST/.VERSION.txt.tmp"
fi
mv -f "$DEST/.VERSION.txt.tmp" "$DEST/VERSION.txt"
note "VERSION.txt"

cp "$ROOT/scripts/HOW-TO-INSTALL.txt" "$DEST/.HOW-TO-INSTALL.txt.tmp"
mv -f "$DEST/.HOW-TO-INSTALL.txt.tmp" "$DEST/HOW-TO-INSTALL.txt"
note "HOW-TO-INSTALL.txt"

printf '%s\n' "$BUILD" > "$DEST/.Skyline.version.tmp"
mv -f "$DEST/.Skyline.version.tmp" "$DEST/Skyline.version"
note "Skyline.version"
echo "    $DEST (build $BUILD)"
