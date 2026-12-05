#!/usr/bin/env bash
# Install Skyline on this Mac ONLY if the app is signed by one of Brian's "Skyline Local Signing"
# certificates (the retired M1 Max, or the MacBook Neo). Anyone who can change the iCloud Drive folder
# can swap Skyline.zip, but they can't produce those signatures: the private keys stay on those build
# Macs. Nothing is replaced, and quarantine is not cleared, unless the check passes.
#
# One install at a time. A second run exits without touching the first run's files. Staging is a private
# directory under /Applications (same volume, so the swap stays a rename). The exit trap removes only
# the temp files and the staging directory this run created.
#
# Keep this file OUTSIDE iCloud Drive. Copy it to each Mac once (AirDrop / USB / scp), e.g.:
#   mkdir -p ~/bin && cp install-verified.sh ~/bin/skyline-install && chmod +x ~/bin/skyline-install
# Then, whenever a new build has synced:
#   ~/bin/skyline-install                 # installs from iCloud Drive/Skyline/Skyline.zip
#   ~/bin/skyline-install path/to/Skyline.zip | path/to/Skyline.app
#   ~/bin/skyline-install --verify-only path/to/Skyline.app   # check only, install nothing
#   ~/bin/skyline-install --newer-than 123 [zip]   # used by Skyline's "Update Skyline…": refuse to downgrade
# Skyline.app also carries a copy (Contents/Resources/install-verified.sh), covered by its signature.
#
# macOS /bin/bash is 3.2 (the iCloud .command runs under it): no namerefs, no ${var,,}.
# Test hooks, unset in normal use: SKYLINE_INSTALL_DEST, SKYLINE_LOCK_DIR, SKYLINE_DITTO,
# SKYLINE_CODESIGN, SKYLINE_ZIPINFO, SKYLINE_BRCTL, SKYLINE_STAT, SKYLINE_SHASUM, SKYLINE_OSASCRIPT,
# SKYLINE_PGREP, SKYLINE_PKILL, SKYLINE_OPEN, SKYLINE_DOWNLOAD_TIMEOUT, SKYLINE_POLL_INTERVAL,
# SKYLINE_QUIT_TIMEOUT, SKYLINE_QUIT_POLLS, SKYLINE_QUIT_POLL_INTERVAL, SKYLINE_PS,
# SKYLINE_START_PROBE, SKYLINE_PROBE_TIMEOUT, SKYLINE_HEALTH_TIMEOUT, SKYLINE_PLISTBUDDY.
set -euo pipefail

APP_NAME="Skyline"
BUNDLE_ID="com.briangage.Skyline"
# Leaf SHA-1s of "Skyline Local Signing". The M1 Max is gone; the MacBook Neo is the release Mac.
# Both are trusted so an update signed by either still installs. Each hash is its own designated
# requirement (identifier and that one leaf), tried until one passes. Not a single `or` expression:
# `and` binds tighter than `or`, so an unparenthesized or would skip the identifier for the second leaf.
# build-app.sh prints the hash it signed with ("identity: Skyline Local Signing (<hash>)"). A new
# certificate has to be added here and in build-app.sh, and this script copied to each Mac again.
CERT_SHA1_M1="7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6"
CERT_SHA1_NEO="54F905943CCCFD406F9E8CE0089B192DCA6B7F30"
ALLOWED_CERT_SHA1S="$CERT_SHA1_M1 $CERT_SHA1_NEO"
DEST="${SKYLINE_INSTALL_DEST:-/Applications/$APP_NAME.app}"
DEFAULT_ZIP="$HOME/Library/Mobile Documents/com~apple~CloudDocs/$APP_NAME/$APP_NAME.zip"
# Share builds are a baked copy of this file (scripts/bake-share-installer.sh). The default
# id keeps today's quit, lock, sidecar, and backup behavior. The share id never matches
# a process by name.
SHARE_BUNDLE_ID="com.briangage.Skyline.share"
IS_SHARE=0
if [[ "$BUNDLE_ID" == "$SHARE_BUNDLE_ID" ]]; then
  IS_SHARE=1
fi
if [[ "$IS_SHARE" == 1 ]]; then
  LOCK_BASENAME="skyline-share-install.lock"
else
  LOCK_BASENAME="skyline-install.lock"
fi

DITTO="${SKYLINE_DITTO:-/usr/bin/ditto}"
CODESIGN="${SKYLINE_CODESIGN:-/usr/bin/codesign}"
ZIPINFO="${SKYLINE_ZIPINFO:-/usr/bin/zipinfo}"
BRCTL="${SKYLINE_BRCTL:-/usr/bin/brctl}"
STAT_CMD="${SKYLINE_STAT:-/usr/bin/stat}"
OSASCRIPT="${SKYLINE_OSASCRIPT:-/usr/bin/osascript}"
PGREP="${SKYLINE_PGREP:-/usr/bin/pgrep}"
PKILL="${SKYLINE_PKILL:-/usr/bin/pkill}"
OPEN_CMD="${SKYLINE_OPEN:-/usr/bin/open}"
if [[ -n "${SKYLINE_SHASUM:-}" ]]; then
  SHASUM="$SKYLINE_SHASUM"
elif [[ -x /usr/bin/shasum ]]; then
  SHASUM="/usr/bin/shasum"
elif command -v sha256sum >/dev/null 2>&1; then
  SHASUM="$(command -v sha256sum)"
else
  SHASUM="/usr/bin/shasum"
fi

VERIFY_ONLY=0
PREFLIGHT=0
NO_RELAUNCH=0
NEWER_THAN=""
EXPECT_BUILD=""
TMP=""
MATCHED_REQUIREMENT=""
STAGE_PARENT=""
BACKUP=""
MOVED_ASIDE=0
# 1 after the new app is in place. Pre-swap failures reopen the old app; post-swap paths open themselves.
SWAPPED=0
LOCK=""
LOCK_HELD=0
SWAP_AT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --verify-only) VERIFY_ONLY=1; shift ;;
    --preflight) PREFLIGHT=1; shift ;;
    --no-relaunch) NO_RELAUNCH=1; shift ;;
    --newer-than) NEWER_THAN="${2:-}"; shift 2 ;;
    --expect-build) EXPECT_BUILD="${2:-}"; shift 2 ;;
    *) break ;;
  esac
done
SRC="${1:-$DEFAULT_ZIP}"

plist_get() {
  local key="$1" file="$2" value=""
  if [[ ! -f "$file" ]]; then
    return 0
  fi
  if [[ -n "${SKYLINE_PLISTBUDDY:-}" ]]; then
    value="$("$SKYLINE_PLISTBUDDY" -c "Print :$key" "$file" 2>/dev/null || true)"
  elif [[ -x /usr/libexec/PlistBuddy ]]; then
    value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$file" 2>/dev/null || true)"
  else
    value="$(python3 - "$key" "$file" <<'PY' 2>/dev/null || true
import plistlib, sys
key, path = sys.argv[1], sys.argv[2]
with open(path, "rb") as handle:
    data = plistlib.load(handle)
val = data.get(key, "")
if isinstance(val, bytes):
    val = val.decode()
print(val)
PY
)"
  fi
  printf '%s' "$value" | tr -d '[:space:]'
}

# Share only, and before any lock, quit, stage, or rename. A Brian-id app at DEST is left untouched.
if [[ "$IS_SHARE" == 1 && "$VERIFY_ONLY" -eq 0 && -d "$DEST" ]]; then
  existing_id="$(plist_get CFBundleIdentifier "$DEST/Contents/Info.plist")"
  if [[ "$existing_id" != "$BUNDLE_ID" ]]; then
    echo "REFUSING: $DEST is not $BUNDLE_ID; nothing changed." >&2
    exit 1
  fi
fi

# Atomic mkdir lock. macOS has no flock. The directory itself is the lock; the pid file is for
# stale recovery after a crash. A second live run exits before it creates a temp dir or a stage.
acquire_lock() {
  LOCK="${SKYLINE_LOCK_DIR:-${TMPDIR:-/tmp}/$LOCK_BASENAME}"
  case "$LOCK" in
    */skyline-install.lock|*/skyline-share-install.lock) ;;
    *) echo "Refusing to lock $LOCK; nothing changed." >&2; exit 4 ;;
  esac
  local attempt=0
  while (( attempt < 5 )); do
    attempt=$((attempt + 1))
    if mkdir "$LOCK" 2>/dev/null; then
      echo $$ > "$LOCK/pid" || { rm -rf "$LOCK"; echo "Could not record the install lock; nothing changed." >&2; exit 4; }
      LOCK_HELD=1
      return 0
    fi
    local pid=""
    pid="$(cat "$LOCK/pid" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      echo "Another Skyline update is already running; nothing changed." >&2
      exit 4
    fi
    # The owner may be between mkdir and writing the pid. Don't treat that window as a stale lock.
    sleep 0.2
    pid="$(cat "$LOCK/pid" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      echo "Another Skyline update is already running; nothing changed." >&2
      exit 4
    fi
    rm -rf "$LOCK"
  done
  echo "Another Skyline update is already running; nothing changed." >&2
  exit 4
}

release_lock() {
  [[ "$LOCK_HELD" == 1 && -n "$LOCK" && -d "$LOCK" ]] || return 0
  local pid=""
  pid="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [[ "$pid" == "$$" ]]; then
    rm -rf "$LOCK"
  fi
  LOCK_HELD=0
}

# Stale-lock recovery can theoretically hand the directory to a newer run. Re-read the pid before
# quitting the app or swapping it out, and leave this run's files for the trap if we no longer own it.
assert_lock_held() {
  [[ "$VERIFY_ONLY" -eq 1 || "$PREFLIGHT" -eq 1 ]] && return 0
  local pid=""
  pid="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [[ "$pid" != "$$" ]]; then
    echo "Another Skyline update is already running; nothing changed." >&2
    exit 4
  fi
}

remove_owned_dir() {
  local path="$1" kind="$2"
  [[ -n "$path" && -d "$path" ]] || return 0
  case "$path" in
    "/"|"/Applications"|"/Applications/"|"/tmp"|"/tmp/"|"/var"|"/private"|"$HOME") return 0 ;;
  esac
  case "$kind" in
    stage)
      case "$path" in
        */."$APP_NAME".app.new.*) rm -rf "$path" ;;
      esac
      ;;
    tmp)
      rm -rf "$path"
      ;;
  esac
}

# Restores the previous app only if this run moved it aside and the new one is not in place.
# Removes this run's temp dir and staging dir. Does not remove another run's files, and does not
# delete a backup that is the only remaining copy.
# Share only. One `open` of the destination path. Never `open -a`. At-quit, preflight, verify-only,
# a swap that already reopens, a lock clash, and a destination that is not this bundle do nothing.
reopen_share_preswap() {
  [[ "$IS_SHARE" == 1 ]] || return 0
  [[ "$NO_RELAUNCH" == 1 || "$PREFLIGHT" == 1 || "$VERIFY_ONLY" == 1 ]] && return 0
  [[ "$SWAPPED" == 1 ]] && return 0
  [[ -d "$DEST" ]] || return 0
  local existing_id
  existing_id="$(plist_get CFBundleIdentifier "$DEST/Contents/Info.plist")"
  [[ "$existing_id" == "$BUNDLE_ID" ]] || return 0
  "$OPEN_CMD" "$DEST" || true
}

cleanup() {
  local rc=$?
  set +e
  if [[ "$MOVED_ASIDE" == 1 && ! -e "$DEST" && -n "$BACKUP" && -e "$BACKUP" ]]; then
    mv "$BACKUP" "$DEST"
  fi
  # Automatic and manual installs have already quit. A failure before the swap has to bring that
  # app back; rollback and the success path open on their own, so this must not run after a swap.
  if [[ "$rc" -ne 0 && "$rc" -ne 4 ]]; then
    reopen_share_preswap
  fi
  remove_owned_dir "$TMP" tmp
  remove_owned_dir "$STAGE_PARENT" stage
  release_lock
  exit "$rc"
}

is_dataless() {
  local flags
  flags="$("$STAT_CMD" -f %Sf "$1" 2>/dev/null || true)"
  [[ "$flags" == *dataless* ]]
}

# Second line of a share sidecar, when publish-shared-release.sh recorded the zip's byte count.
sidecar_expected_bytes() {
  local side="$1"
  [[ -n "$side" && -f "$side" ]] || return 0
  awk 'NR==2 && $1 ~ /^[0-9]+$/ { print $1; exit }' "$side" | tr -d '[:space:]'
}

file_bytes() {
  local n
  n="$("$STAT_CMD" -f %z "$1" 2>/dev/null || echo 0)"
  n="${n//[[:space:]]/}"
  printf '%s' "$n"
}

# brctl download, then poll until the file is a real local file. For a zip, zipinfo must succeed
# too, so a placeholder that is no longer flagged dataless but is still unreadable keeps waiting.
# A share zip that is already local and short of its sidecar size, or local and not a zip, is refused
# on the next poll instead of sitting out the download timeout.
wait_until_ready() {
  local src="$1" need_zip="$2"
  local timeout="${SKYLINE_DOWNLOAD_TIMEOUT:-300}"
  local interval="${SKYLINE_POLL_INTERVAL:-1}"
  local start now ready=1 expected_bytes="" prev_size="" size=""
  if [[ "$IS_SHARE" == 1 && "$need_zip" == 1 ]]; then
    expected_bytes="$(sidecar_expected_bytes "$(sidecar_path "$src")")"
  fi
  if [[ ! -f "$src" ]] || is_dataless "$src"; then
    ready=0
  elif [[ "$need_zip" == 1 ]] && ! "$ZIPINFO" -1 "$src" >/dev/null 2>&1; then
    ready=0
  elif [[ "$need_zip" == 0 && ! -s "$src" ]]; then
    ready=0
  fi
  if [[ "$ready" == 0 ]]; then
    echo "Waiting for iCloud to download $(basename "$src")…"
  fi
  if [[ -x "$BRCTL" ]]; then
    "$BRCTL" download "$src" >/dev/null 2>&1 || true
  fi
  start="$(date +%s)"
  while true; do
    if [[ -f "$src" ]] && ! is_dataless "$src"; then
      if [[ "$need_zip" == 1 ]]; then
        size="$(file_bytes "$src")"
        if [[ "$IS_SHARE" == 1 && -n "$expected_bytes" && "$size" != 0 && "$size" != "$expected_bytes" ]]; then
          echo "REFUSING: $(basename "$src") is $size bytes, expected $expected_bytes; nothing changed." >&2
          exit 1
        fi
        if "$ZIPINFO" -1 "$src" >/dev/null 2>&1; then
          return 0
        fi
        if [[ "$IS_SHARE" == 1 && "$size" != 0 && "$size" == "$prev_size" ]]; then
          echo "REFUSING: $(basename "$src") is truncated or not a zip ($size bytes); nothing changed." >&2
          exit 1
        fi
        prev_size="$size"
      elif [[ -s "$src" ]]; then
        return 0
      fi
    fi
    now="$(date +%s)"
    if (( now - start >= timeout )); then
      echo "$(basename "$src") didn't download from iCloud within ${timeout} seconds. Check iCloud Drive, then run this again; nothing changed." >&2
      exit 1
    fi
    sleep "$interval"
  done
}

file_sha256() {
  if [[ "$(basename "$SHASUM")" == "sha256sum" ]]; then
    "$SHASUM" "$1" | awk '{print $1}' | tr 'A-F' 'a-f'
  else
    "$SHASUM" -a 256 "$1" | awk '{print $1}' | tr 'A-F' 'a-f'
  fi
}

sidecar_path() {
  local src="$1" candidate named
  candidate="${src%.zip}.sha256"
  if [[ -e "$candidate" ]]; then
    printf '%s\n' "$candidate"
    return 0
  fi
  named="$(dirname "$src")/Skyline.sha256"
  if [[ -e "$named" ]]; then
    printf '%s\n' "$named"
    return 0
  fi
  return 0
}

require_bundle_contents() {
  local new="$1"
  local info="$new/Contents/Info.plist"
  local winfo="$new/Contents/PlugIns/SkylineWidget.appex/Contents/Info.plist"
  local wbin="$new/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget"
  if [[ ! -f "$info" || ! -s "$info" || ! -f "$winfo" || ! -s "$winfo" || ! -f "$wbin" || ! -s "$wbin" ]]; then
    echo "REFUSING: the archive is missing the app Info.plist, the SkylineWidget Info.plist, or the widget binary; nothing changed." >&2
    exit 1
  fi
}

# 0 when `codesign --verify --strict --deep` accepts identifier "$BUNDLE_ID" and at least one
# allowed leaf. The passing requirement is left in MATCHED_REQUIREMENT. Failures append to
# $TMP/verify.log (the last attempt's codesign stderr is in there too).
verify_signed_bundle() {
  local target="$1" hash req
  MATCHED_REQUIREMENT=""
  : > "$TMP/verify.log"
  for hash in $ALLOWED_CERT_SHA1S; do
    req="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$hash\""
    if "$CODESIGN" --verify --strict --deep -R="$req" "$target" 2>>"$TMP/verify.log"; then
      MATCHED_REQUIREMENT="$req"
      return 0
    fi
    echo "requirement failed: $req" >> "$TMP/verify.log"
  done
  return 1
}

share_exe() {
  printf '%s\n' "$DEST/Contents/MacOS/$APP_NAME"
}

# Exact executable path. Never matches by process name.
share_pids() {
  local ps_cmd="${SKYLINE_PS:-ps}" want line pid comm
  want="$(share_exe)"
  # -ww: macOS truncates comm without it, so a long executable path would not compare equal.
  "$ps_cmd" -ww -axo pid=,comm= 2>/dev/null | while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -n "$line" ]] || continue
    pid="${line%% *}"
    comm="${line#"$pid"}"
    comm="${comm#"${comm%%[![:space:]]*}"}"
    if [[ "$comm" == "$want" ]]; then
      printf '%s\n' "$pid"
    fi
  done
}

quit_share_by_path() {
  local pids timeout polls interval opid ticks limit i pid
  pids="$(share_pids || true)"
  [[ -n "$pids" ]] || return 0
  timeout="${SKYLINE_QUIT_TIMEOUT:-10}"
  polls="${SKYLINE_QUIT_POLLS:-20}"
  interval="${SKYLINE_QUIT_POLL_INTERVAL:-0.25}"
  "$OSASCRIPT" -e "with timeout of ${timeout} seconds" \
      -e "tell application id \"$BUNDLE_ID\" to quit" \
      -e "end timeout" >/dev/null 2>&1 &
  opid=$!
  ticks=0
  limit=$((timeout * 10))
  while kill -0 "$opid" 2>/dev/null; do
    if (( ticks >= limit )); then
      break
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  if kill -0 "$opid" 2>/dev/null; then
    kill -TERM "$opid" 2>/dev/null || true
    sleep 0.2
  fi
  if kill -0 "$opid" 2>/dev/null; then
    kill -KILL "$opid" 2>/dev/null || true
  fi
  i=0
  while (( i < polls )); do
    pids="$(share_pids || true)"
    [[ -z "$pids" ]] && return 0
    sleep "$interval"
    i=$((i + 1))
  done
  for pid in $pids; do
    kill -TERM "$pid" 2>/dev/null || true
  done
}

record_bad_build() {
  local build="${1:-}" dir
  [[ "$IS_SHARE" == 1 && -n "$build" ]] || return 0
  dir="$HOME/Library/Caches/$BUNDLE_ID"
  mkdir -p "$dir"
  printf '%s\n' "$build" > "$dir/update-bad-build"
}

probe_share_stage() {
  local stage="$1" bin pid ticks limit timeout
  bin="$stage/Contents/MacOS/$APP_NAME"
  timeout="${SKYLINE_PROBE_TIMEOUT:-20}"
  if [[ -n "${SKYLINE_START_PROBE:-}" ]]; then
    "$SKYLINE_START_PROBE" "$bin" >/dev/null 2>&1 &
  else
    env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
      "$bin" -SkylineStartProbe >/dev/null 2>&1 &
  fi
  pid=$!
  ticks=0
  limit=$((timeout * 10))
  while kill -0 "$pid" 2>/dev/null; do
    if (( ticks >= limit )); then
      kill -TERM "$pid" 2>/dev/null || true
      sleep 0.2
      kill -KILL "$pid" 2>/dev/null || true
      return 1
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  wait "$pid"
}

wait_for_health() {
  local want="$1" swapped="$2" timeout start now marker build written
  marker="$HOME/Library/Caches/$BUNDLE_ID/update-health"
  timeout="${SKYLINE_HEALTH_TIMEOUT:-90}"
  start="$(date +%s)"
  while true; do
    if [[ -f "$marker" ]]; then
      build="$(awk -F= '/^build=/{print $2; exit}' "$marker" | tr -d '[:space:]')"
      written="$(awk -F= '/^writtenAt=/{print $2; exit}' "$marker" | tr -d '[:space:]')"
      if [[ "$build" == "$want" ]] && awk -v w="$written" -v s="$swapped" 'BEGIN{exit !(w+0 >= s+0)}'; then
        return 0
      fi
    fi
    now="$(date +%s)"
    if (( now - start >= timeout )); then
      return 1
    fi
    sleep "${SKYLINE_POLL_INTERVAL:-1}"
  done
}

share_rollback() {
  local why="$1"
  echo "Install failed ($why); previous version restored." >&2
  quit_share_by_path || true
  if [[ -n "$BACKUP" && -e "$BACKUP" ]]; then
    rm -rf "$DEST"
    mv "$BACKUP" "$DEST"
    BACKUP=""
  fi
  MOVED_ASIDE=0
  record_bad_build "${EXPECT_BUILD:-}"
  if [[ "$NO_RELAUNCH" != 1 && -d "$DEST" ]]; then
    "$OPEN_CMD" "$DEST" || true
  fi
}

quit_running_skyline() {
  if [[ "$IS_SHARE" == 1 ]]; then
    quit_share_by_path
    return 0
  fi
  "$PGREP" -x "$APP_NAME" >/dev/null 2>&1 || return 0
  local timeout="${SKYLINE_QUIT_TIMEOUT:-10}"
  local polls="${SKYLINE_QUIT_POLLS:-20}"
  local interval="${SKYLINE_QUIT_POLL_INTERVAL:-0.25}"
  local opid ticks=0 limit i=0
  # AppleScript's own timeout, plus a shell-side kill if osascript itself doesn't return
  # (a modal dialog can keep "quit" from finishing). No `wait`: a child that ignores the
  # signal must not block the install, and killing it must not re-enter the exit trap.
  "$OSASCRIPT" -e "with timeout of ${timeout} seconds" \
      -e "tell application id \"$BUNDLE_ID\" to quit" \
      -e "end timeout" >/dev/null 2>&1 &
  opid=$!
  limit=$((timeout * 10))
  while kill -0 "$opid" 2>/dev/null; do
    if (( ticks >= limit )); then
      break
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  if kill -0 "$opid" 2>/dev/null; then
    kill -TERM "$opid" 2>/dev/null || true
    sleep 0.2
  fi
  if kill -0 "$opid" 2>/dev/null; then
    kill -KILL "$opid" 2>/dev/null || true
  fi
  while (( i < polls )); do
    "$PGREP" -x "$APP_NAME" >/dev/null 2>&1 || return 0
    sleep "$interval"
    i=$((i + 1))
  done
  "$PKILL" -x "$APP_NAME" 2>/dev/null || true
}

if [[ "$VERIFY_ONLY" -eq 0 && "$PREFLIGHT" -eq 0 ]]; then
  acquire_lock
fi

TMP="$(mktemp -d)"
trap cleanup EXIT
[[ -e "$SRC" ]] || { echo "Not found: $SRC (is iCloud Drive synced?)" >&2; exit 1; }

case "$SRC" in
  *.zip)
    wait_until_ready "$SRC" 1
    SIDECAR="$(sidecar_path "$SRC")"
    if [[ -n "$SIDECAR" ]]; then
      wait_until_ready "$SIDECAR" 0
    elif [[ "$IS_SHARE" == 1 ]]; then
      echo "REFUSING: Skyline.sha256 is missing; nothing changed." >&2
      exit 1
    else
      echo "No Skyline.sha256 next to the zip; skipping the SHA-256 check (signature still verified)."
    fi
    /bin/cp "$SRC" "$TMP/Skyline.zip" || { echo "REFUSING: could not copy the update archive aside; nothing changed." >&2; exit 1; }
    LOCAL="$TMP/Skyline.zip"
    if [[ -n "$SIDECAR" ]]; then
      expected="$(awk 'NF { print $1; exit }' "$SIDECAR" | tr 'A-F' 'a-f')"
      actual="$(file_sha256 "$LOCAL")"
      if [[ -z "$expected" || "$expected" != "$actual" ]]; then
        echo "REFUSING: $(basename "$SRC") does not match $(basename "$SIDECAR"); nothing changed." >&2
        exit 1
      fi
      echo "SHA-256 OK"
    fi
    # Before extracting: no absolute paths, no ".." components, no symlinks (a symlinked directory
    # entry followed by files "inside" it would write outside $TMP before the signature is checked).
    # Note (QA N2): if a future build ever ships a .framework (those contain symlinks), allowlist
    # paths under Skyline.app/Contents/Frameworks/*.framework/ only — refuse every other symlink.
    LISTING="$("$ZIPINFO" -l "$LOCAL")" || { echo "Not a readable zip: $SRC" >&2; exit 1; }
    ZIP_NAMES="$("$ZIPINFO" -1 "$LOCAL" || true)"
    if grep -qE '(^/|(^|/)\.\.(/|$))' <<< "$ZIP_NAMES"; then echo "REFUSING: unsafe path in $SRC" >&2; exit 1; fi
    if grep -qE '^l' <<<"$LISTING"; then echo "REFUSING: symlink entry in $SRC" >&2; exit 1; fi
    "$DITTO" -x -k "$LOCAL" "$TMP" || { echo "REFUSING: could not extract the update archive (ditto failed); nothing changed." >&2; exit 1; }
    NEW="$TMP/$APP_NAME.app" ;;
  *.app)
    NEW="$TMP/$APP_NAME.app"
    "$DITTO" "$SRC" "$NEW" || { echo "REFUSING: could not copy $APP_NAME.app (ditto failed); nothing changed." >&2; exit 1; } ;;
  *) echo "Expected a .zip or .app: $SRC" >&2; exit 2 ;;
esac
[[ -L "$NEW" ]] && { echo "REFUSING: $APP_NAME.app is a symlink" >&2; exit 1; }
[[ -d "$NEW" ]] || { echo "No $APP_NAME.app in $SRC" >&2; exit 1; }
require_bundle_contents "$NEW"

# The check: a valid, complete signature (no modified or added files) whose designated identity is
# Skyline's bundle id and one allowed leaf. Ad-hoc or anyone else's signature fails.
if ! verify_signed_bundle "$NEW"; then
  echo "REFUSING TO INSTALL: $APP_NAME.app is not signed by the expected certificate." >&2
  echo "  allowed leaf SHA-1: $ALLOWED_CERT_SHA1S" >&2
  sed 's/^/  /' "$TMP/verify.log" >&2
  "$CODESIGN" -dv "$NEW" 2>&1 | grep -E "^(Authority|Signature|Identifier)=" | sed 's/^/  found: /' >&2 || true
  exit 1
fi
echo "Signature OK: $MATCHED_REQUIREMENT"
if [[ -n "$EXPECT_BUILD" ]]; then
  INNER_BUILD="$(plist_get CFBundleVersion "$NEW/Contents/Info.plist")"
  if [[ "$INNER_BUILD" != "$EXPECT_BUILD" ]]; then
    echo "REFUSING: inner build ${INNER_BUILD:-missing} does not match expected $EXPECT_BUILD; nothing changed." >&2
    exit 1
  fi
fi
assert_lock_held
[[ $VERIFY_ONLY -eq 1 ]] && exit 0
if [[ -n "$NEWER_THAN" ]]; then
  NEW_BUILD="$(${SKYLINE_PLISTBUDDY:-/usr/libexec/PlistBuddy} -c 'Print :CFBundleVersion' "$NEW/Contents/Info.plist" 2>/dev/null || echo 0)"
  if ! [[ "$NEW_BUILD" =~ ^[0-9]+$ ]] || (( NEW_BUILD <= NEWER_THAN )); then
    echo "Not newer: build $NEW_BUILD vs installed $NEWER_THAN; nothing changed." >&2
    exit 3
  fi
fi
if [[ "$PREFLIGHT" -eq 1 ]]; then
  echo "Preflight OK"
  exit 0
fi

if [[ "$IS_SHARE" == 1 && "$NO_RELAUNCH" == 1 ]]; then
  if [[ -n "$(share_pids || true)" ]]; then
    echo "REFUSING: Skyline is running again; nothing changed." >&2
    exit 1
  fi
else
  quit_running_skyline
fi

# Stage next to the destination (same volume, so the swap is two renames), verify the staged copy,
# then swap. The directory name is unique to this run. The old app is kept until the new one is in
# place; any failure puts it back.
stage_root="$(dirname "$DEST")"
[[ -d "$stage_root" ]] || { echo "REFUSING: $stage_root is not a directory; nothing changed." >&2; exit 1; }
STAGE_PARENT="$(mktemp -d "$stage_root/.$APP_NAME.app.new.XXXXXX")" || {
  echo "REFUSING: could not create a staging directory in $stage_root; nothing changed." >&2
  exit 1
}
STAGE="$STAGE_PARENT/$APP_NAME.app"
"$DITTO" "$NEW" "$STAGE" || { echo "REFUSING: could not stage the new app (ditto failed); nothing changed." >&2; exit 1; }
if ! verify_signed_bundle "$STAGE"; then
  echo "REFUSING: staged copy failed verification; nothing changed." >&2; exit 1
fi
if [[ -x /usr/bin/xattr ]]; then
  /usr/bin/xattr -dr com.apple.quarantine "$STAGE" 2>/dev/null || true
fi
if [[ "$IS_SHARE" == 1 ]]; then
  if ! probe_share_stage "$STAGE"; then
    record_bad_build "${EXPECT_BUILD:-}"
    echo "REFUSING: start probe failed; nothing changed." >&2
    exit 1
  fi
  rm -f "$HOME/Library/Caches/$BUNDLE_ID/update-health" 2>/dev/null || true
fi
assert_lock_held
# Ignore HUP/INT/TERM across the two renames. A signal while bash is waiting on `mv`
# runs the exit trap before the next line; if MOVED_ASIDE is still 0 the old app is
# left only in the hidden backup. `mv` inherits the ignore, so the rename finishes.
SWAP_AT="$(date +%s)"
trap '' HUP INT TERM
if [[ -e "$DEST" ]]; then
  BACKUP="$stage_root/.$APP_NAME.app.previous.$$.$RANDOM"
  if [[ -e "$BACKUP" ]]; then
    echo "REFUSING: backup path $BACKUP already exists; nothing changed." >&2
    exit 1
  fi
  # Set before the rename. Cleanup still requires the destination to be gone and the
  # backup to exist, so a failed `mv` does not restore over an app that is still there.
  MOVED_ASIDE=1
  mv "$DEST" "$BACKUP"
fi
if ! mv "$STAGE" "$DEST"; then
  echo "Install failed; previous version restored." >&2
  exit 1
fi
SWAPPED=1
MOVED_ASIDE=0
trap - HUP INT TERM
if [[ "$IS_SHARE" == 1 ]]; then
  if ! "$CODESIGN" --verify --strict "$DEST"; then
    share_rollback "post-swap signature check failed"
    exit 1
  fi
  INSTALLED_BUILD="$(plist_get CFBundleVersion "$DEST/Contents/Info.plist")"
  if [[ "$NO_RELAUNCH" == 1 ]]; then
    echo "Installed $DEST (signature verified; backup kept until the next healthy launch)"
    exit 0
  fi
  if ! "$OPEN_CMD" "$DEST"; then
    share_rollback "open failed"
    exit 1
  fi
  if ! wait_for_health "$INSTALLED_BUILD" "$SWAP_AT"; then
    share_rollback "health marker missing"
    exit 1
  fi
  if [[ -n "$BACKUP" && -e "$BACKUP" ]]; then
    rm -rf "$BACKUP"
    BACKUP=""
  fi
  echo "Installed $DEST (signature verified)"
else
  if [[ -n "$BACKUP" && -e "$BACKUP" ]]; then
    rm -rf "$BACKUP"
    BACKUP=""
  fi
  "$OPEN_CMD" "$DEST" || true
  echo "Installed $DEST (signature verified)"
fi
