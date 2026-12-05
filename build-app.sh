#!/usr/bin/env bash
# Build Skyline.app, sign with the local signing identity, install to /Applications, relaunch, and
# publish to iCloud Drive/Skyline (scripts/publish-icloud.sh: Skyline.zip, Skyline.sha256,
# Install Skyline.command, VERSION.txt, Skyline.version). Other Macs double-click Install Skyline.command (first time: right-click ›
# Open), which refuses anything not signed by an allowed Skyline Local Signing certificate (M1 Max or MacBook Neo).
#
#   ./build-app.sh              # build + install + launch + zip to iCloud
#   ./build-app.sh --no-launch  # install but don't launch
#   ./build-app.sh --no-install # just build build/Skyline.app (and zip)
#   ./build-app.sh --no-zip     # skip the iCloud zip
#   ./build-app.sh --native     # skip the universal (arm64 + x86_64) attempt
set -euo pipefail

APP_NAME="Skyline"
BUNDLE_ID="com.briangage.Skyline"
ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"
ICLOUD_DIR="$HOME/Library/Mobile Documents/com~apple~CloudDocs/$APP_NAME"
INSTALL_DIR="/Applications"

# Leaf hashes trusted by scripts/install-verified.sh. Keep these identical to CERT_SHA1_M1 / CERT_SHA1_NEO.
# The release Mac is the Neo; the M1 Max cert is retired but still accepted for already-signed builds.
CERT_SHA1_M1="7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6"
CERT_SHA1_NEO="54F905943CCCFD406F9E8CE0089B192DCA6B7F30"
SIGN_NAME="Skyline Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

sha1_lower() { printf '%s' "$1" | tr 'A-F' 'a-f'; }

# Print one allowed candidate (Neo first when both are present, otherwise whichever allowed hash
# was given), preserving that candidate's spelling. Returns 1 when none of the arguments is allowed.
select_allowed_identity() {
  local candidate lower neo_hit="" m1_hit=""
  local neo_l m1_l
  neo_l="$(sha1_lower "$CERT_SHA1_NEO")"
  m1_l="$(sha1_lower "$CERT_SHA1_M1")"
  for candidate in "$@"; do
    [[ -n "$candidate" ]] || continue
    lower="$(sha1_lower "$candidate")"
    if [[ "$lower" == "$neo_l" ]]; then
      neo_hit="$candidate"
    elif [[ "$lower" == "$m1_l" ]]; then
      m1_hit="$candidate"
    fi
  done
  if [[ -n "$neo_hit" ]]; then
    printf '%s\n' "$neo_hit"
    return 0
  fi
  if [[ -n "$m1_hit" ]]; then
    printf '%s\n' "$m1_hit"
    return 0
  fi
  return 1
}

# Share builds accept the Neo leaf only. The retired M1 leaf is not a share identity.
select_shared_identity() {
  local candidate lower neo_l
  neo_l="$(sha1_lower "$CERT_SHA1_NEO")"
  for candidate in "$@"; do
    [[ -n "$candidate" ]] || continue
    lower="$(sha1_lower "$candidate")"
    if [[ "$lower" == "$neo_l" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# Both architectures, on every binary passed. SKYLINE_LIPO stubs the check in tests.
check_universal() {
  local lipo="${SKYLINE_LIPO:-lipo}" bin archs
  [[ $# -gt 0 ]] || return 1
  for bin in "$@"; do
    [[ -f "$bin" ]] || return 1
    archs="$("$lipo" -archs "$bin" 2>/dev/null || true)"
    [[ "$archs" == *arm64* && "$archs" == *x86_64* ]] || return 1
  done
}

die_no_signing_identity() {
  local found="${1:-}"
  echo "ERROR: no allowed \"$SIGN_NAME\" certificate is available." >&2
  echo "    Allowed leaf SHA-1:" >&2
  echo "      $CERT_SHA1_M1  (M1 Max, retired)" >&2
  echo "      $CERT_SHA1_NEO  (MacBook Neo)" >&2
  if [[ -n "$found" ]]; then
    echo "    Candidates:" >&2
    printf '      %s\n' $found >&2
  else
    echo "    Candidates: none" >&2
  fi
  echo "    Refusing to create a certificate or sign ad-hoc; install-verified.sh would reject it." >&2
  exit 1
}

# Test hook. Does not build. Arguments are candidate SHA-1s, as `security find-certificate -Z` prints them.
if [[ "${1:-}" == "--print-signing-identity" ]]; then
  shift
  if select_allowed_identity "$@"; then
    exit 0
  fi
  die_no_signing_identity "$*"
fi

if [[ "${1:-}" == "--print-shared-signing-identity" ]]; then
  shift
  if select_shared_identity "$@"; then
    exit 0
  fi
  echo "ERROR: share builds accept only the Neo leaf $CERT_SHA1_NEO." >&2
  exit 1
fi

if [[ "${1:-}" == "--check-universal" ]]; then
  shift
  if check_universal "$@"; then
    exit 0
  fi
  echo "ERROR: --shared requires arm64 and x86_64." >&2
  exit 1
fi

INSTALL=1; LAUNCH=1; ZIP=1; UNIVERSAL=1; SHARED=0; PUBLISH=0; PRINT_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0; LAUNCH=0 ;;
    --no-launch)  LAUNCH=0 ;;
    --no-zip)     ZIP=0 ;;
    --native)     UNIVERSAL=0 ;;
    --shared)     SHARED=1 ;;
    --publish)    PUBLISH=1 ;;
    --print-build-number) PRINT_BUILD=1 ;;
    -h|--help)    sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [[ -n "${SKYLINE_BUILD_NUMBER:-}" ]]; then
  if ! [[ "$SKYLINE_BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
    echo "ERROR: SKYLINE_BUILD_NUMBER must be a decimal integer." >&2
    exit 2
  fi
  if [[ $SHARED -eq 0 ]]; then
    echo "ERROR: SKYLINE_BUILD_NUMBER is only valid with --shared." >&2
    exit 2
  fi
  if [[ $PUBLISH -eq 1 ]]; then
    echo "ERROR: SKYLINE_BUILD_NUMBER cannot be combined with --publish." >&2
    exit 2
  fi
fi
if [[ $PUBLISH -eq 1 && $SHARED -eq 0 ]]; then
  echo "ERROR: --publish is only valid with --shared." >&2
  exit 2
fi
if [[ $SHARED -eq 1 && $PUBLISH -eq 1 && $ZIP -eq 0 ]]; then
  echo "ERROR: --shared --publish cannot be combined with --no-zip." >&2
  exit 2
fi
if [[ $SHARED -eq 1 && $UNIVERSAL -eq 0 ]]; then
  echo "ERROR: --shared requires a universal binary." >&2
  exit 1
fi
if [[ $SHARED -eq 1 ]]; then
  INSTALL=0
  LAUNCH=0
  if [[ $PUBLISH -eq 1 ]]; then ZIP=1; else ZIP=0; fi
  BUILD_DIR="$ROOT/build-shared"
  APP="$BUILD_DIR/$APP_NAME.app"
  BUNDLE_ID="com.briangage.Skyline.share"
fi
if [[ $PRINT_BUILD -eq 1 ]]; then
  if [[ $SHARED -eq 1 && -n "${SKYLINE_BUILD_NUMBER:-}" ]]; then
    printf '%s\n' "$SKYLINE_BUILD_NUMBER"
  else
    git -C "$ROOT" rev-list --count HEAD
  fi
  exit 0
fi

if [[ $SHARED -eq 1 ]]; then
  BUILD_LOG=/tmp/skyline-share-build.log
  CODESIGN_LOG=/tmp/skyline-share-codesign.log
else
  BUILD_LOG=/tmp/skyline-build.log
  CODESIGN_LOG=/tmp/skyline-codesign.log
fi

cd "$ROOT"
echo "==> Building $APP_NAME (release)"
BIN_DIR=""
if [[ $SHARED -eq 1 ]]; then
  if ! swift build -c release --scratch-path "$ROOT/.build-shared" -Xswiftc -DSKYLINE_SHARE --arch arm64 --arch x86_64 >"$BUILD_LOG" 2>&1; then
    echo "ERROR: --shared requires a universal binary (arm64 + x86_64)." >&2
    exit 1
  fi
  BIN_DIR="$(swift build -c release --scratch-path "$ROOT/.build-shared" -Xswiftc -DSKYLINE_SHARE --arch arm64 --arch x86_64 --show-bin-path)"
  echo "    universal binary (arm64 + x86_64)"
elif [[ $UNIVERSAL -eq 1 ]] && swift build -c release --arch arm64 --arch x86_64 >"$BUILD_LOG" 2>&1; then
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
  echo "    universal binary (arm64 + x86_64)"
else
  [[ $UNIVERSAL -eq 1 ]] && echo "    universal build unavailable (needs full Xcode); building native $(uname -m)"
  swift build -c release
  BIN_DIR="$(swift build -c release --show-bin-path)"
fi

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [[ $SHARED -eq 1 && -n "${SKYLINE_BUILD_NUMBER:-}" ]]; then
  GIT_REV="$SKYLINE_BUILD_NUMBER"
else
  GIT_REV="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $GIT_REV" "$APP/Contents/Info.plist" >/dev/null
if [[ $SHARED -eq 1 ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist" >/dev/null
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"
# The verified installer ships inside the signed app, so "Update Skyline…" runs a copy whose integrity
# the app's own signature covers (polish 2).
# Note (QA N2): install-verified.sh refuses zip symlink entries. This app has none today; a future
# .framework bundle would need an allowlist under Contents/Frameworks/ in that script.
if [[ $SHARED -eq 1 ]]; then
  "$ROOT/scripts/bake-share-installer.sh" "$ROOT/scripts/install-verified.sh" "$APP/Contents/Resources/install-verified.sh"
else
  cp "$ROOT/scripts/install-verified.sh" "$APP/Contents/Resources/install-verified.sh"
  chmod +x "$APP/Contents/Resources/install-verified.sh"
fi
# VERSION.txt inside the app too (QA, build 94: /Applications/Skyline.app had none), so the installed
# copy says which build and commit it is. Same three lines as the iCloud copy ("published", not a
# second timestamp). Written before signing, so both normal and --no-zip builds include it, and the
# signature covers it. The in-app updater reads Skyline.version (the build number), not this file.
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
# No `git | grep -q`: grep -q exits early and SIGPIPE fails the pipeline under pipefail.
dirty_out="$(git -C "$ROOT" status --porcelain --untracked-files=no 2>/dev/null || true)"
if [[ -n "$dirty_out" ]]; then DIRTY=' (uncommitted changes)'; else DIRTY=""; fi
printf 'Skyline build %s\ncommit %s%s\npublished %s\n' "$GIT_REV" "$COMMIT" "$DIRTY" "$(date '+%Y-%m-%d %H:%M %Z')" \
  > "$APP/Contents/Resources/VERSION.txt"

# Widget extension (T22): Contents/PlugIns/SkylineWidget.appex, a sandboxed WidgetKit extension that
# only reads the forecast snapshot the app writes (no network).
APPEX="$APP/Contents/PlugIns/SkylineWidget.appex"
mkdir -p "$APPEX/Contents/MacOS"
cp "$BIN_DIR/SkylineWidget" "$APPEX/Contents/MacOS/SkylineWidget"
cp "$ROOT/Resources/Widget/Info.plist" "$APPEX/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $GIT_REV" "$APPEX/Contents/Info.plist" >/dev/null 2>&1 ||
  /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $GIT_REV" "$APPEX/Contents/Info.plist" >/dev/null
if [[ $SHARED -eq 1 ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID.Widget" "$APPEX/Contents/Info.plist" >/dev/null
  if ! check_universal "$APP/Contents/MacOS/$APP_NAME" "$APPEX/Contents/MacOS/SkylineWidget"; then
    echo "ERROR: --shared app and widget must both contain arm64 and x86_64." >&2
    exit 1
  fi
fi

# App Intents metadata (L22). SwiftPM doesn't run Xcode's extraction step, so do it here: gather the
# intents' const values with the compiler, then run Apple's appintentsmetadataprocessor, which writes
# Contents/Resources/Metadata.appintents. Without it Shortcuts/Spotlight don't list Skyline's actions.
echo "==> App Intents metadata"
AI_DIR="$BUILD_DIR/appintents"; rm -rf "$AI_DIR"; mkdir -p "$AI_DIR"
SDK="$(xcrun --show-sdk-path)"
if [[ $SHARED -eq 1 ]]; then
  MODULE_BIN="$BIN_DIR"
  SHARE_DEFINE="-DSKYLINE_SHARE"
else
  NATIVE_BIN="$(swift build -c release --show-bin-path)"
  [[ -d "$NATIVE_BIN/Modules" ]] || swift build -c release >/dev/null
  MODULE_BIN="$NATIVE_BIN"
  SHARE_DEFINE=""
fi
TRIPLE="$(uname -m)-apple-macosx15.0"
TOOLCHAIN="$(dirname "$(dirname "$(dirname "$(xcrun -f swiftc)")")")"
SOURCES=$(find "$ROOT/Sources/Skyline" -name '*.swift' | sort)
printf '%s\n' $SOURCES > "$AI_DIR/sources.txt"
CV_LIST="$AI_DIR/constvals.txt"; : > "$CV_LIST"
ai_ok=1
for f in $(grep -l 'AppIntent\|AppShortcutsProvider\|AppEntity' $SOURCES); do
  name="$(basename "$f" .swift)"
  if xcrun swiftc -frontend -c -primary-file "$f" $(echo "$SOURCES" | grep -vx "$f") \
      -module-name "$APP_NAME" -sdk "$SDK" -target "$TRIPLE" -I "$MODULE_BIN/Modules" -I "$MODULE_BIN" \
      ${SHARE_DEFINE:+$SHARE_DEFINE} \
      -swift-version 5 -parse-as-library -O -plugin-path "$TOOLCHAIN/usr/lib/swift/host/plugins" \
      -const-gather-protocols-file "$ROOT/scripts/appintents-protocols.json" \
      -emit-const-values-path "$AI_DIR/$name.swiftconstvalues" -o "$AI_DIR/$name.o" 2>"$AI_DIR/$name.log"; then
    echo "$AI_DIR/$name.swiftconstvalues" >> "$CV_LIST"
  else
    ai_ok=0; echo "    WARNING: const-value extraction failed for $name (see $AI_DIR/$name.log)" >&2
  fi
done
if [[ $ai_ok -eq 1 ]] && xcrun appintentsmetadataprocessor --output "$APP/Contents/Resources" \
    --toolchain-dir "$TOOLCHAIN" --module-name "$APP_NAME" \
    --sdk-root "$SDK" --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
    --platform-family macOS --deployment-target 15.0 --target-triple "$TRIPLE" \
    --source-file-list "$AI_DIR/sources.txt" --swift-const-vals-list "$CV_LIST" \
    --no-app-shortcuts-localization --deployment-aware-processing >"$AI_DIR/processor.log" 2>&1 &&
   [[ -d "$APP/Contents/Resources/Metadata.appintents" ]]; then
  echo "    $(ls "$APP/Contents/Resources/Metadata.appintents" | tr '\n' ' ')"
else
  echo "    WARNING: no App Intents metadata; Shortcuts won't list Skyline (see $AI_DIR/processor.log)" >&2
fi

# App icon: Resources/AppIcon.png -> AppIcon.icns
if [[ -f "$ROOT/Resources/AppIcon.png" ]]; then
  ICONSET="$BUILD_DIR/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z $size $size "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z $((size*2)) $((size*2)) "$ROOT/Resources/AppIcon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  rm -rf "$ICONSET"
fi

# Stable signing identity. Ad-hoc signatures (`codesign -s -`) change with every build, so macOS's
# privacy database (TCC) treats each rebuild as a new app and asks for Location access again.
# A self-signed "Skyline Local Signing" certificate already in the login keychain gives builds from
# that Mac the same designated requirement, so Location permission survives those updates. The Neo
# leaf is a different identity from the retired M1 Max, so the first Neo-signed build asks again.
# Do not mint a certificate here: a new leaf would not be in install-verified.sh's allow-list.
signing_identity_candidates() {
  # `security` exits non-zero when the name is absent. Keep going so the caller can
  # report that neither allowed leaf is in the keychain.
  security find-certificate -c "$SIGN_NAME" -a -Z "$KEYCHAIN" 2>/dev/null \
    | awk '/SHA-1 hash:/ {print $3}' || true
}

WIDGET_ENT="$ROOT/Resources/Widget/SkylineWidget.entitlements"
if [[ $SHARED -eq 1 ]]; then
  WIDGET_ENT="$BUILD_DIR/SkylineWidget.share.entitlements"
  sed 's|/Library/Application Support/com.briangage.Skyline/Widget/|/Library/Application Support/com.briangage.Skyline.share/Widget/|' \
    "$ROOT/Resources/Widget/SkylineWidget.entitlements" > "$WIDGET_ENT"
fi

echo "==> Signing"
candidates="$(signing_identity_candidates)"
SIGN_ID=""
if [[ -n "$candidates" ]]; then
  # shellcheck disable=SC2086
  if [[ $SHARED -eq 1 ]]; then
    SIGN_ID="$(select_shared_identity $candidates)" || SIGN_ID=""
  else
    SIGN_ID="$(select_allowed_identity $candidates)" || SIGN_ID=""
  fi
fi
if [[ -z "$SIGN_ID" ]]; then
  if [[ $SHARED -eq 1 ]]; then
    echo "ERROR: share builds accept only the Neo leaf $CERT_SHA1_NEO." >&2
    exit 1
  fi
  die_no_signing_identity "$candidates"
fi
echo "    identity: $SIGN_NAME ($SIGN_ID)"
# Inside-out, no --deep: the widget is signed first with its own sandbox entitlements, then the app.
sign_all() {
  codesign --force --sign "$1" --identifier "$BUNDLE_ID.Widget" --options runtime \
      --entitlements "$WIDGET_ENT" "$APPEX" &&
  # Hardened runtime (L27): blocks code injection / unsigned libraries. Location is declared in the
  # entitlements, as the hardened runtime requires.
  codesign --force --sign "$1" --identifier "$BUNDLE_ID" --options runtime \
      --entitlements "$ROOT/Resources/Skyline.entitlements" "$APP"
}
if ! sign_all "$SIGN_ID" 2>"$CODESIGN_LOG"; then
  if [[ $SHARED -eq 1 ]]; then
    echo "ERROR: share signing failed ($(tail -1 "$CODESIGN_LOG" 2>/dev/null || true))." >&2
    exit 1
  fi
  echo "    WARNING: signing with \"$SIGN_NAME\" failed ($(tail -1 "$CODESIGN_LOG")); using ad-hoc." >&2
  sign_all -
fi
codesign --verify --strict --deep "$APP"
# Capture first. `codesign | awk ... exit` under pipefail is SIGPIPE (exit 141) and skips the rest of the build.
codesign_identifier() {
  local out
  out="$(codesign -dv "$1" 2>&1 || true)"
  awk -F= '/^Identifier=/{print $2; exit}' <<< "$out"
}
app_id="$(codesign_identifier "$APP")"
widget_id="$(codesign_identifier "$APPEX")"
plist_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
wplist_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APPEX/Contents/Info.plist")"
if [[ "$app_id" != "$BUNDLE_ID" || "$plist_id" != "$BUNDLE_ID" ]]; then
  echo "ERROR: app identifier $app_id / $plist_id is not $BUNDLE_ID" >&2
  exit 1
fi
if [[ "$widget_id" != "$BUNDLE_ID.Widget" || "$wplist_id" != "$BUNDLE_ID.Widget" ]]; then
  echo "ERROR: widget identifier $widget_id / $wplist_id is not $BUNDLE_ID.Widget" >&2
  exit 1
fi
if [[ $SHARED -eq 1 ]]; then
  grep -q 'com.briangage.Skyline.share/Widget/' "$WIDGET_ENT" || { echo "ERROR: widget entitlement path" >&2; exit 1; }
  grep -a -q 'com.briangage.Skyline.share' "$APP/Contents/MacOS/$APP_NAME" || { echo "ERROR: binary missing share id" >&2; exit 1; }
fi
# The widget must start, find nothing it may not read, and stay sandboxed.
"$APPEX/Contents/MacOS/SkylineWidget" --selftest || { echo "    ERROR: widget self-test failed" >&2; exit 1; }
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /    designated requirement: /p'

if [[ $ZIP -eq 1 ]]; then
  if [[ $SHARED -eq 1 ]]; then
    echo "==> Publishing share release"
    "$ROOT/scripts/publish-shared-release.sh" "$APP"
  elif [[ -d "$HOME/Library/Mobile Documents/com~apple~CloudDocs" ]]; then
    echo "==> Publishing to iCloud Drive"
    # publish-icloud.sh writes Skyline.zip and Skyline.sha256 next to each other.
    "$ROOT/scripts/publish-icloud.sh" "$APP"
  else
    echo "    iCloud Drive not found; skipping zip"
  fi
fi

if [[ $INSTALL -eq 1 ]]; then
  echo "==> Installing to $INSTALL_DIR"
  if pgrep -x "$APP_NAME" >/dev/null; then
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    for _ in {1..20}; do pgrep -x "$APP_NAME" >/dev/null || break; sleep 0.25; done
    pkill -x "$APP_NAME" 2>/dev/null || true
  fi
  rm -rf "$INSTALL_DIR/$APP_NAME.app"
  ditto "$APP" "$INSTALL_DIR/$APP_NAME.app"
  # Register the widget with the system (it shows in the widget gallery after this).
  pluginkit -a "$INSTALL_DIR/$APP_NAME.app/Contents/PlugIns/SkylineWidget.appex" 2>/dev/null || true
  if [[ $LAUNCH -eq 1 ]]; then
    echo "==> Launching"
    open "$INSTALL_DIR/$APP_NAME.app"
  fi
fi

echo "Done."
