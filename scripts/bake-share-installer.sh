#!/usr/bin/env bash
# Bake a share copy of install-verified.sh. Brian's script in the repo is not modified.
# Usage: scripts/bake-share-installer.sh <source> <dest>
set -euo pipefail
SRC="${1:?source installer}"
DEST="${2:?baked installer}"
sed \
  -e 's/^BUNDLE_ID="com.briangage.Skyline"$/BUNDLE_ID="com.briangage.Skyline.share"/' \
  -e 's/^ALLOWED_CERT_SHA1S="$CERT_SHA1_M1 $CERT_SHA1_NEO"$/ALLOWED_CERT_SHA1S="$CERT_SHA1_NEO"/' \
  -e 's|^DEFAULT_ZIP="$HOME/Library/Mobile Documents/com~apple~CloudDocs/$APP_NAME/$APP_NAME.zip"$|DEFAULT_ZIP="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline-Releases/$APP_NAME.zip"|' \
  "$SRC" > "$DEST"
chmod +x "$DEST"
grep -q 'BUNDLE_ID="com.briangage.Skyline.share"' "$DEST"
grep -q 'ALLOWED_CERT_SHA1S="$CERT_SHA1_NEO"' "$DEST"
grep -q 'Skyline-Releases' "$DEST"
# The retired leaf stays in the file as a named constant, but it is not in the allow-list.
grep -q 'CERT_SHA1_M1=' "$DEST"
