#!/bin/bash
# Install Skyline.command — double-click in iCloud Drive/Skyline-Releases.
# Verifies Brian's local signing certificate, then installs the share app.
# On macOS 15 and later the Control-click → Open bypass is gone. If macOS says it can't
# verify or blocks this file: open System Settings → Privacy & Security, scroll to the
# message about Install Skyline.command, click Open Anyway, then confirm.
# If no block appears, it simply runs. Generated into the releases folder; don't edit that copy.
HERE="$(cd "$(dirname "$0")" && pwd)"
ZIPFILE="$HERE/Skyline.zip"
echo "Skyline installer"
[[ -f "$HERE/VERSION.txt" ]] && sed 's/^/  iCloud: /' "$HERE/VERSION.txt"
echo "  Updates come from iCloud Drive/Skyline-Releases. Cities stay on this Mac."
brctl download "$HERE/VERSION.txt" >/dev/null 2>&1 || true
brctl download "$HERE/Skyline.sha256" >/dev/null 2>&1 || true
brctl download "$ZIPFILE" >/dev/null 2>&1 || true
echo "  Waiting for iCloud to download Skyline.zip…"
EXPECTED_BYTES=""
if [[ -f "$HERE/Skyline.sha256" ]]; then
  EXPECTED_BYTES="$(awk 'NR==2 && $1 ~ /^[0-9]+$/ { print $1; exit }' "$HERE/Skyline.sha256" | tr -d '[:space:]')"
fi
for _ in $(seq 1 300); do
  flags=""
  if [[ -f "$ZIPFILE" ]]; then
    flags="$(stat -f %Sf "$ZIPFILE" 2>/dev/null || true)"
  fi
  if [[ -f "$ZIPFILE" && "$flags" != *dataless* ]]; then
    size="$(stat -f %z "$ZIPFILE" 2>/dev/null || echo 0)"
    size="${size//[[:space:]]/}"
    if [[ -n "$EXPECTED_BYTES" && "$size" != 0 && "$size" != "$EXPECTED_BYTES" ]]; then
      echo "Skyline.zip is $size bytes, expected $EXPECTED_BYTES. Nothing changed." >&2
      exit 1
    fi
    zipinfo -1 "$ZIPFILE" >/dev/null 2>&1 && break
  fi
  sleep 1
done
zipinfo -1 "$ZIPFILE" >/dev/null 2>&1 || { echo "Skyline.zip didn't download from iCloud within 5 minutes. Check iCloud Drive/Skyline-Releases, then run this again." >&2; exit 1; }
SKYLINE_INSTALL_DEST="$(choose_share_install_dest /Applications "$HOME")"
export SKYLINE_INSTALL_DEST
echo "  Installing to $SKYLINE_INSTALL_DEST"
# "Install Skyline.command" --allow-downgrade puts an older build back without asking.
set -- "$@" "$ZIPFILE"
# ---- verified install (scripts/install-verified.sh) ----
