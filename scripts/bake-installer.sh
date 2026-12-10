#!/usr/bin/env bash
# Bake install-verified.sh for one variant. The repo copy is not modified.
# Usage: scripts/bake-installer.sh <main|share|qa> <source> <dest>
# Every variant trusts only the Neo leaf. The bundle id and the default zip follow the variant.
set -euo pipefail
VARIANT="${1:?variant main, share, or qa}"
SRC="${2:?source installer}"
DEST="${3:?baked installer}"
case "$VARIANT" in
  main)
    bundle='com.briangage.Skyline'
    zip_line='DEFAULT_ZIP="$HOME/Library/Mobile Documents/com~apple~CloudDocs/$APP_NAME/$APP_NAME.zip"'
    ;;
  share)
    bundle='com.briangage.Skyline.share'
    zip_line='DEFAULT_ZIP="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline-Releases/$APP_NAME.zip"'
    ;;
  qa)
    bundle='com.briangage.Skyline.qa'
    zip_line='DEFAULT_ZIP="$HOME/SkylineQA-Releases/$APP_NAME.zip"'
    ;;
  *)
    echo "usage: $0 <main|share|qa> <source> <dest>" >&2
    exit 2
    ;;
esac
sed \
  -e "s/^BUNDLE_ID=\"com.briangage.Skyline\"\$/BUNDLE_ID=\"${bundle}\"/" \
  -e 's/^ALLOWED_CERT_SHA1S="\$CERT_SHA1_NEO"$/ALLOWED_CERT_SHA1S="$CERT_SHA1_NEO"/' \
  -e "s|^DEFAULT_ZIP=\"\\\$HOME/Library/Mobile Documents/com~apple~CloudDocs/\\\$APP_NAME/\\\$APP_NAME.zip\"\$|${zip_line}|" \
  "$SRC" > "$DEST"
chmod +x "$DEST"
grep -q "BUNDLE_ID=\"${bundle}\"" "$DEST"
grep -q 'ALLOWED_CERT_SHA1S="$CERT_SHA1_NEO"' "$DEST"
if [[ "$VARIANT" == "share" ]]; then
  grep -q 'Skyline-Releases' "$DEST"
fi
if [[ "$VARIANT" == "qa" ]]; then
  grep -q 'SkylineQA-Releases' "$DEST"
fi
# The retired leaf stays in the file as a named constant, but it is not in the allow-list.
grep -q 'CERT_SHA1_M1=' "$DEST"
if grep -q 'ALLOWED_CERT_SHA1S="$CERT_SHA1_M1' "$DEST"; then
  echo "baked installer still trusts the M1 leaf" >&2
  exit 1
fi
