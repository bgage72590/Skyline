#!/usr/bin/env bash
# Install Skyline on this Mac ONLY if the app is signed by Brian's Neo "Skyline Local Signing"
# certificate. The retired M1 Max leaf is recorded below and is not trusted. Anyone who can change
# the iCloud Drive folder can swap Skyline.zip, but they can't produce the Neo signature: the private
# key stays on the build Mac. Nothing is replaced, and quarantine is not cleared, unless the check passes.
#
# One install at a time. A second run exits without touching the first run's files. Staging is a private
# directory next to the destination (same volume, so the swap stays a rename). The exit trap removes only
# the temp files and the staging directory this run created.
#
# Keep this file OUTSIDE iCloud Drive. Copy it to each Mac once (AirDrop / USB / scp), e.g.:
#   mkdir -p ~/bin && cp install-verified.sh ~/bin/skyline-install && chmod +x ~/bin/skyline-install
# Then, whenever a new build has synced:
#   ~/bin/skyline-install                 # installs from iCloud Drive/Skyline/Skyline.zip
#   ~/bin/skyline-install path/to/Skyline.zip | path/to/Skyline.app
#   ~/bin/skyline-install --verify-only path/to/Skyline.app   # check only, install nothing
#   ~/bin/skyline-install --allow-downgrade [zip]   # put an older build back without being asked
#   ~/bin/skyline-install --newer-than 123 [zip]   # used by Skyline's "Update Skyline…": refuse to downgrade
#   ~/bin/skyline-install --no-relaunch ...        # unsupported: exits 2, destination untouched
# Skyline adds these to its own updates (InstallCommand in AutoUpdate.swift):
#   --app-pid 123        that process stays open until the new copy is ready to go in, then quits
#   --result-log FILE    why it failed, put there before Skyline opens again
#   --quiet-relaunch     an automatic update: open Skyline again without its window
# Exit codes: 0 installed, 1 refused or put back, 2 usage, 3 not newer, 4 another install is running,
# 5 Skyline didn't close for this update.
# Skyline.app also carries a baked copy (Contents/Resources/install-verified.sh), covered by its signature.
# scripts/bake-installer.sh writes the bundle id and the Neo leaf for the main or share variant.
#
# Frozen -SkylineStartProbe contract. Build 189's share installer depends on it, and every variant
# uses the same check before the swap:
#   argument: -SkylineStartProbe
#   exit 0 iff the bundle id equals the baked id
#   runs before any UI, defaults write, data directory, or network
#   no other side effects
# The probe is started with a scrubbed environment: PATH=/usr/bin:/bin:/usr/sbin:/sbin, HOME as-is,
# TMPDIR preserved, and no DYLD_* variables. The timeout is at most 20 seconds. Only that child pid
# is killed. A non-zero exit or a timeout records a bad build and leaves the destination unchanged.
#
# macOS /bin/bash is 3.2 (the iCloud .command runs under it): no namerefs, no ${var,,}.
# Sourcing this file defines helpers and returns. It does not take the lock, quit, or replace DEST.
# Test hooks, unset in normal use: SKYLINE_INSTALL_DEST, SKYLINE_LOCK_DIR, SKYLINE_DITTO,
# SKYLINE_CODESIGN, SKYLINE_ZIPINFO, SKYLINE_BRCTL, SKYLINE_STAT, SKYLINE_SHASUM, SKYLINE_OSASCRIPT,
# SKYLINE_PGREP, SKYLINE_PKILL, SKYLINE_OPEN, SKYLINE_DOWNLOAD_TIMEOUT, SKYLINE_POLL_INTERVAL,
# SKYLINE_QUIT_TIMEOUT, SKYLINE_QUIT_POLLS, SKYLINE_QUIT_POLL_INTERVAL, SKYLINE_PS,
# SKYLINE_START_PROBE, SKYLINE_PROBE_TIMEOUT, SKYLINE_HEALTH_TIMEOUT, SKYLINE_PLISTBUDDY,
# SKYLINE_HANDOFF_TIMEOUT, SKYLINE_CONFIRM_TIMEOUT.
# SKYLINE_PGREP and SKYLINE_PKILL are accepted and ignored. The installer never matches by process name.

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

acquire_lock() {
  if [[ -z "${LOCK_BASENAME:-}" ]]; then
    # The same names as InstallCommand.lockName in the app, which looks in this folder.
    case "${BUNDLE_ID:-}" in
      com.briangage.Skyline.share) LOCK_BASENAME="skyline-share-install.lock" ;;
      com.briangage.Skyline.qa) LOCK_BASENAME="skyline-qa-install.lock" ;;
      *) LOCK_BASENAME="skyline-install.lock" ;;
    esac
  fi
  LOCK="${SKYLINE_LOCK_DIR:-${TMPDIR:-/tmp}/$LOCK_BASENAME}"
  case "$LOCK" in
    */skyline-install.lock|*/skyline-share-install.lock|*/skyline-qa-install.lock) ;;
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
  [[ "${LOCK_HELD:-0}" == 1 && -n "${LOCK:-}" && -d "$LOCK" ]] || return 0
  local pid=""
  pid="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [[ "$pid" == "$$" ]]; then
    rm -rf "$LOCK"
  fi
  LOCK_HELD=0
}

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

is_dataless() {
  local flags
  flags="$("$STAT_CMD" -f %Sf "$1" 2>/dev/null || true)"
  [[ "$flags" == *dataless* ]]
}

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

# True when build $1 is older than build $2. A build that can't be read counts as older.
is_older_build() {
  [[ "$1" =~ ^[0-9]+$ ]] || return 0
  [[ "$2" =~ ^[0-9]+$ ]] || return 1
  (( 10#$1 < 10#$2 ))
}

# Skyline's own updates never go back a build. By hand it's allowed, but only when you say so.
check_direction() {
  local have answer=""
  [[ -d "$DEST" ]] || return 0
  have="$(plist_get CFBundleVersion "$DEST/Contents/Info.plist")"
  have="${have:-unknown}"
  if ! is_older_build "$NEW_BUILD" "$have"; then
    [[ "$AUTO" == 1 ]] || echo "This Mac has build $have. Installing build $NEW_BUILD."
    return 0
  fi
  if [[ "$AUTO" == 1 ]]; then
    echo "Not newer: build ${NEW_BUILD:-missing} vs installed $have; nothing changed." >&2
    exit 3
  fi
  echo "WARNING: this is an older Skyline. This Mac has build $have, and this is build ${NEW_BUILD:-unknown}." >&2
  if [[ "$ALLOW_DOWNGRADE" == 1 ]]; then
    echo "Going back to it, because of --allow-downgrade." >&2
    return 0
  fi
  if [[ -t 0 ]]; then
    # No answer means no. The question holds the install lock, so it can't wait for ever.
    read -r -t "${SKYLINE_CONFIRM_TIMEOUT:-300}" -p "Install the older build anyway? Type y or n, then press Return: " answer \
      || { answer=""; echo >&2; }
    [[ "$answer" == [yY]* ]] && return 0
  else
    echo "To install it anyway, run this again with --allow-downgrade." >&2
  fi
  echo "Kept build $have; nothing changed." >&2
  exit 3
}

# For a download that isn't what Brian's Mac published. Everything else in that folder came the same way, so
# none of it is a way out. "syncing" is for a mismatch that iCloud can cause by itself.
warn_untrusted() {
  if [[ "${1:-}" == syncing ]]; then
    echo "iCloud may still be bringing in the new version, so wait a few minutes and try again. If this keeps happening:" >&2
  fi
  echo "Don't open anything in the folder it came from, including Install Skyline.command. Someone may have changed it." >&2
  if [[ "$IS_SHARE" == 1 ]]; then
    echo "Ask Brian to publish Skyline again." >&2
  else
    echo "Use Update Skyline.command on the build Mac. It builds Skyline from GitHub and can publish it again." >&2
  fi
}

# Opens the app at DEST by its path, never with `open -a`. macOS can refuse for a moment after the old copy
# quits, so this tries again. After an automatic update the window stays shut: an open one stops the next update.
open_dest() {
  local open_bin="${OPEN_CMD:-${SKYLINE_OPEN:-/usr/bin/open}}" attempt
  for attempt in 1 2 3; do
    if (( attempt > 1 )); then
      sleep "${SKYLINE_POLL_INTERVAL:-1}"
      # It opened after all. Asking again would bring up its window.
      [[ -z "$(app_pids)" ]] || return 0
    fi
    if [[ "${QUIET_RELAUNCH:-0}" == 1 ]]; then
      "$open_bin" -g "$DEST" --args -SkylineLaunchKind update && return 0
    else
      "$open_bin" "$DEST" && return 0
    fi
  done
  return 1
}

# This run closed Skyline and didn't open the new copy, so open the one that's there. Skyline reads the reason
# as it opens, so the reason goes first. A destination whose bundle id is not this one is left alone.
reopen_after_failure() {
  [[ "${APP_CLOSED:-0}" == 1 && -d "${DEST:-}" ]] || return 0
  [[ "$(plist_get CFBundleIdentifier "$DEST/Contents/Info.plist")" == "$BUNDLE_ID" ]] || return 0
  if [[ -n "$RESULT_LOG" && -f "$RESULT_LOG.partial" ]]; then
    mv -f "$RESULT_LOG.partial" "$RESULT_LOG"
  fi
  open_dest || echo "Skyline couldn't be opened again. Open it from $(dirname "$DEST")." >&2
}

# Skyline stays open until the new copy has passed every check. Then this puts `ready` in the lock folder, and
# Skyline renames it: `go` means it is quitting, `wait` means it's in use. Only one rename can win, so Skyline
# never quits for an update that has given up on it.
hand_over() {
  local limit=$(( ${SKYLINE_HANDOFF_TIMEOUT:-20} * 10 )) ticks=0
  printf '%s\n' "$APP_PID" > "$LOCK/ready"
  while [[ -e "$LOCK/ready" ]]; do
    if (( ticks >= limit )) || ! kill -0 "$APP_PID" 2>/dev/null; then
      mv "$LOCK/ready" "$LOCK/withdrawn" 2>/dev/null || true
      break
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  if [[ ! -e "$LOCK/go" ]]; then
    if [[ -e "$LOCK/wait" ]]; then
      echo "Skyline is in use, so the update will wait; nothing changed." >&2
    elif kill -0 "$APP_PID" 2>/dev/null; then
      echo "Skyline didn't answer in time, so the update stopped; nothing changed." >&2
    else
      echo "Skyline was closed before the update was ready; nothing changed." >&2
    fi
    exit 5
  fi
  APP_CLOSED=1
  ticks=0
  while kill -0 "$APP_PID" 2>/dev/null && (( ticks < limit )); do
    sleep 0.1
    ticks=$((ticks + 1))
  done
}

cleanup() {
  local rc=$?
  set +e
  if [[ "${MOVED_ASIDE:-0}" == 1 && ! -e "$DEST" && -n "${BACKUP:-}" && -e "$BACKUP" ]]; then
    mv "$BACKUP" "$DEST"
  fi
  reopen_after_failure
  remove_owned_dir "${TMP:-}" tmp
  remove_owned_dir "${STAGE_PARENT:-}" stage
  release_lock
  exit "$rc"
}

# Exact executable path. Never matches by process name. Whole-string compare, so a path that
# merely contains another variant's path does not match.
app_pids() {
  local ps_cmd="${SKYLINE_PS:-ps}" want line pid comm app
  app="${APP_NAME:-Skyline}"
  want="${DEST:?}/Contents/MacOS/${app}"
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

quit_by_path() {
  local pids timeout polls interval osascript_bin opid ticks limit i pid
  pids="$(app_pids || true)"
  [[ -n "$pids" ]] || return 0
  timeout="${SKYLINE_QUIT_TIMEOUT:-10}"
  polls="${SKYLINE_QUIT_POLLS:-20}"
  interval="${SKYLINE_QUIT_POLL_INTERVAL:-0.25}"
  osascript_bin="${SKYLINE_OSASCRIPT:-${OSASCRIPT:-/usr/bin/osascript}}"
  "$osascript_bin" -e "with timeout of ${timeout} seconds" \
      -e "tell application id \"${BUNDLE_ID}\" to quit" \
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
    pids="$(app_pids || true)"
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
  [[ -n "$build" ]] || return 0
  dir="${HOME:-}/Library/Caches/${BUNDLE_ID:-com.briangage.Skyline}"
  mkdir -p "$dir"
  printf '%s\n' "$build" > "$dir/update-bad-build"
}

probe_stage() {
  local stage="$1" bin pid ticks limit timeout rc
  bin="$stage/Contents/MacOS/${APP_NAME:-Skyline}"
  timeout="${SKYLINE_PROBE_TIMEOUT:-20}"
  if (( timeout > 20 )); then
    timeout=20
  fi
  if [[ -n "${SKYLINE_START_PROBE:-}" ]]; then
    "$SKYLINE_START_PROBE" "$bin" >/dev/null 2>&1 &
  else
    # Frozen invocation. env -i drops DYLD_* and every other variable.
    env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" HOME="${HOME:-}" TMPDIR="${TMPDIR:-/tmp}" \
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
      wait "$pid" 2>/dev/null || true
      return 1
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  set +e
  wait "$pid"
  rc=$?
  set -e
  return "$rc"
}

rollback() {
  local why="$1"
  echo "Install failed ($why); previous version restored." >&2
  quit_by_path || true
  if [[ -n "${BACKUP:-}" && -e "$BACKUP" ]]; then
    rm -rf "$DEST"
    mv "$BACKUP" "$DEST"
    BACKUP=""
  fi
  MOVED_ASIDE=0
  record_bad_build "${EXPECT_BUILD:-}"
  APP_CLOSED=1
}

# Sourcing stops here. Executing continues into the install.
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
  return 0
fi

set -euo pipefail

APP_NAME="Skyline"
BUNDLE_ID="com.briangage.Skyline"
# Leaf SHA-1s of "Skyline Local Signing". Only the MacBook Neo leaf is trusted. The M1 Max hash
# stays in this file so a rotation can see what was retired; it is not part of ALLOWED_CERT_SHA1S.
# build-app.sh refuses to sign with it. A new certificate has to be added here in a build that is
# still signed by the current leaf, published, and only then used for signing. See the README.
CERT_SHA1_M1="7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6"
CERT_SHA1_NEO="54F905943CCCFD406F9E8CE0089B192DCA6B7F30"
ALLOWED_CERT_SHA1S="$CERT_SHA1_NEO"
DEST="${SKYLINE_INSTALL_DEST:-/Applications/$APP_NAME.app}"
DEFAULT_ZIP="$HOME/Library/Mobile Documents/com~apple~CloudDocs/$APP_NAME/$APP_NAME.zip"
# Share builds are a baked copy of this file (scripts/bake-installer.sh). Lock, log, and cache
# names follow the baked bundle id. The share id never matches a process by name.
SHARE_BUNDLE_ID="com.briangage.Skyline.share"
IS_SHARE=0
if [[ "$BUNDLE_ID" == "$SHARE_BUNDLE_ID" ]]; then
  IS_SHARE=1
fi

DITTO="${SKYLINE_DITTO:-/usr/bin/ditto}"
CODESIGN="${SKYLINE_CODESIGN:-/usr/bin/codesign}"
ZIPINFO="${SKYLINE_ZIPINFO:-/usr/bin/zipinfo}"
BRCTL="${SKYLINE_BRCTL:-/usr/bin/brctl}"
STAT_CMD="${SKYLINE_STAT:-/usr/bin/stat}"
OSASCRIPT="${SKYLINE_OSASCRIPT:-/usr/bin/osascript}"
# Accepted and ignored. Never invoked.
PGREP="${SKYLINE_PGREP:-/usr/bin/pgrep}"
PKILL="${SKYLINE_PKILL:-/usr/bin/pkill}"
: "${PGREP}" "${PKILL}"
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
LOCK=""
LOCK_BASENAME=""
LOCK_HELD=0
SWAP_AT=""
AUTO=0
ALLOW_DOWNGRADE=0
APP_PID=""
RESULT_LOG=""
QUIET_RELAUNCH=0
# 1 from the moment this run closes Skyline until a copy is open again.
APP_CLOSED=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --verify-only) VERIFY_ONLY=1; shift ;;
    --preflight) PREFLIGHT=1; shift ;;
    --no-relaunch) NO_RELAUNCH=1; shift ;;
    --newer-than) NEWER_THAN="${2:-}"; shift 2 ;;
    --expect-build) EXPECT_BUILD="${2:-}"; shift 2 ;;
    --allow-downgrade) ALLOW_DOWNGRADE=1; shift ;;
    --app-pid) APP_PID="${2:-}"; shift 2 ;;
    --result-log) RESULT_LOG="${2:-}"; shift 2 ;;
    --quiet-relaunch) QUIET_RELAUNCH=1; shift ;;
    *) break ;;
  esac
done
SRC="${1:-$DEFAULT_ZIP}"

# At-quit installs are unsupported. Exit before any lock, quit, stage, rename, or hook.
if [[ "$NO_RELAUNCH" == 1 ]]; then
  echo "unsupported" >&2
  exit 2
fi

# Skyline shows people what lands in its result log, so keep that to the reason for a failure.
if [[ -n "$RESULT_LOG" ]]; then
  exec >/dev/null
fi

# The auto path is how the app invokes this script: preflight, an expected build, or a
# newer-than check. A missing sidecar is a refusal there. A manual zip without those flags
# still warns and continues when it is the main variant; the share variant always requires one.
if [[ "$PREFLIGHT" == 1 || -n "$EXPECT_BUILD" || -n "$NEWER_THAN" ]]; then
  AUTO=1
fi

# Every variant, both directions, before any lock, quit, stage, or rename. A different bundle
# id at DEST is left untouched.
if [[ "$VERIFY_ONLY" -eq 0 && -d "$DEST" ]]; then
  existing_id="$(plist_get CFBundleIdentifier "$DEST/Contents/Info.plist")"
  if [[ "$existing_id" != "$BUNDLE_ID" ]]; then
    echo "REFUSING: $DEST is not $BUNDLE_ID; nothing changed." >&2
    exit 1
  fi
fi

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
    elif [[ "$IS_SHARE" == 1 || "$AUTO" == 1 ]]; then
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
        warn_untrusted syncing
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
    if grep -qE '(^/|(^|/)\.\.(/|$))' <<< "$ZIP_NAMES"; then echo "REFUSING: unsafe path in $SRC" >&2; warn_untrusted; exit 1; fi
    if grep -qE '^l' <<<"$LISTING"; then echo "REFUSING: symlink entry in $SRC" >&2; warn_untrusted; exit 1; fi
    "$DITTO" -x -k "$LOCAL" "$TMP" || { echo "REFUSING: could not extract the update archive (ditto failed); nothing changed." >&2; exit 1; }
    NEW="$TMP/$APP_NAME.app" ;;
  *.app)
    NEW="$TMP/$APP_NAME.app"
    "$DITTO" "$SRC" "$NEW" || { echo "REFUSING: could not copy $APP_NAME.app (ditto failed); nothing changed." >&2; exit 1; } ;;
  *) echo "Expected a .zip or .app: $SRC" >&2; exit 2 ;;
esac
[[ -L "$NEW" ]] && { echo "REFUSING: $APP_NAME.app is a symlink" >&2; warn_untrusted; exit 1; }
[[ -d "$NEW" ]] || { echo "No $APP_NAME.app in $SRC" >&2; exit 1; }
require_bundle_contents "$NEW"

# The check: a valid, complete signature (no modified or added files) whose designated identity is
# this variant's bundle id and the Neo leaf. Ad-hoc, the retired M1 leaf, or anyone else's signature fails.
if ! verify_signed_bundle "$NEW"; then
  echo "REFUSING TO INSTALL: $APP_NAME.app is not signed by the expected certificate." >&2
  echo "  allowed leaf SHA-1: $ALLOWED_CERT_SHA1S" >&2
  sed 's/^/  /' "$TMP/verify.log" >&2
  "$CODESIGN" -dv "$NEW" 2>&1 | grep -E "^(Authority|Signature|Identifier)=" | sed 's/^/  found: /' >&2 || true
  warn_untrusted
  exit 1
fi
echo "Signature OK: $MATCHED_REQUIREMENT"
NEW_BUILD="$(plist_get CFBundleVersion "$NEW/Contents/Info.plist")"
if [[ -n "$EXPECT_BUILD" && "$NEW_BUILD" != "$EXPECT_BUILD" ]]; then
  echo "REFUSING: inner build ${NEW_BUILD:-missing} does not match expected $EXPECT_BUILD; nothing changed." >&2
  warn_untrusted syncing
  exit 1
fi
assert_lock_held
[[ $VERIFY_ONLY -eq 1 ]] && exit 0
if [[ -n "$NEWER_THAN" ]]; then
  if ! [[ "$NEW_BUILD" =~ ^[0-9]+$ ]] || (( NEW_BUILD <= NEWER_THAN )); then
    echo "Not newer: build ${NEW_BUILD:-missing} vs installed $NEWER_THAN; nothing changed." >&2
    exit 3
  fi
fi
check_direction
if [[ "$PREFLIGHT" -eq 1 ]]; then
  echo "Preflight OK"
  exit 0
fi

# Stage and probe before quitting. A bad stage or a bad probe leaves the running app alone.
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
if ! probe_stage "$STAGE"; then
  record_bad_build "${EXPECT_BUILD:-}"
  echo "REFUSING: the new copy didn't start on this Mac (start probe failed); nothing changed." >&2
  exit 1
fi
assert_lock_held
if [[ -n "$APP_PID" ]]; then
  hand_over
fi
APP_CLOSED=1
quit_by_path
# The old copy writes this as it quits. Only the new copy's counts.
rm -f "$HOME/Library/Caches/$BUNDLE_ID/update-health" 2>/dev/null || true

# The directory name is unique to this run. The old app is kept until the new one is in
# place; any failure puts it back.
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
  mv "$DEST" "$BACKUP" || { echo "Install failed (the old copy couldn't be moved aside); nothing changed." >&2; exit 1; }
fi
if ! mv "$STAGE" "$DEST"; then
  echo "Install failed (the new copy couldn't be moved into place); previous version restored." >&2
  exit 1
fi
MOVED_ASIDE=0
trap - HUP INT TERM
if ! "$CODESIGN" --verify --strict "$DEST"; then
  rollback "the new copy failed its signature check once it was in place"
  exit 1
fi
INSTALLED_BUILD="$(plist_get CFBundleVersion "$DEST/Contents/Info.plist")"
if ! open_dest; then
  rollback "macOS couldn't open the new copy"
  exit 1
fi
APP_CLOSED=0
if ! wait_for_health "$INSTALLED_BUILD" "$SWAP_AT"; then
  rollback "the new copy didn't report that it was running"
  exit 1
fi
if [[ -n "$BACKUP" && -e "$BACKUP" ]]; then
  rm -rf "$BACKUP"
  BACKUP=""
fi
echo "Installed $DEST (signature verified)"
