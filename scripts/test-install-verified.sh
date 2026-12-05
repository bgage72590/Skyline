#!/bin/bash
# Shell harness for scripts/install-verified.sh. Runs on macOS (/bin/bash 3.2) and Linux.
# Real brctl / iCloud are not required: dataless files and the download are faked.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
INSTALLER="$ROOT/scripts/install-verified.sh"
# shellcheck disable=SC1091
source "$ROOT/scripts/publish-icloud.sh"

BASE="$(mktemp -d "${TMPDIR:-/tmp}/skyline-install-tests.XXXXXX")"
PIDS=""
# bash 4+ sets BASHPID. Background jobs on this environment inherit the EXIT trap; $$ stays the
# parent pid in those children, so only the real shell (matching BASHPID) may delete the workspace.
# bash 3.2 has no BASHPID and does not run the trap in children.
MAIN_BASHPID="${BASHPID:-$$}"
cleanup_tests() {
  if [[ -n "${BASHPID:-}" && "$BASHPID" != "$MAIN_BASHPID" ]]; then
    return 0
  fi
  set +e
  for p in $PIDS; do
    # SIGKILL: the Swift test runner blocks SIGTERM in a mask children inherit, so a
    # plain kill leaves those processes (and their copy of this script's stdout) alive.
    kill -KILL "$p" 2>/dev/null
  done
  rm -rf "$BASE"
}
trap cleanup_tests EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

hash_file() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

command -v python3 >/dev/null 2>&1 || fail "python3 is required"
command -v zipinfo >/dev/null 2>&1 || fail "zipinfo is required"
[[ -f "$INSTALLER" ]] || fail "missing $INSTALLER"

if grep -nE 'savedLocations|sync\.json|Application Support' "$INSTALLER"; then
  fail "installer mentions saved cities, the sync file, or Application Support"
fi
pass "installer does not name user-data paths"

FAKE="$BASE/fake"
mkdir -p "$FAKE"

cat > "$FAKE/ditto" <<'EOF'
#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == "-x" && "${2:-}" == "-k" ]]; then
  if [[ "${SKYLINE_TEST_DITTO_FAIL_EXTRACT:-}" == 1 ]]; then
    echo "ditto: extract failed" >&2
    exit 1
  fi
  python3 - "$3" "$4" <<'PY'
import sys, zipfile
zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])
PY
  exit 0
fi
src="${1:?}"
dest="${2:?}"
if [[ "${SKYLINE_TEST_DITTO_FAIL_STAGE:-}" == 1 && "$dest" == *".app.new."* ]]; then
  echo "ditto: No such file or directory" >&2
  exit 1
fi
if [[ "$dest" == *".app.new."* && -n "${SKYLINE_TEST_STAGE_GATE:-}" ]]; then
  mkdir -p "$(dirname "$dest")"
  echo canary > "$(dirname "$dest")/CANARY"
  i=0
  while [[ ! -f "$SKYLINE_TEST_STAGE_GATE" ]]; do
    i=$((i + 1))
    if (( i > 600 )); then
      echo "stage gate timed out" >&2
      exit 1
    fi
    sleep 0.05
  done
fi
mkdir -p "$dest"
cp -R "$src"/. "$dest"/
EOF

cat > "$FAKE/codesign" <<'EOF'
#!/bin/bash
# Stand-in for codesign. A --verify invocation must be --strict --deep and the requirement must be
# exactly: identifier "com.briangage.Skyline" and certificate leaf = H"<40 hex>".
# It passes only when that leaf matches SKYLINE_TEST_SIGNING_SHA1 (any hex case).
# Unset SKYLINE_TEST_SIGNING_SHA1 means the bundle was signed by the retired M1 leaf, so existing
# cases keep passing only if the installer still offers that hash.
# SKYLINE_TEST_CODESIGN_REJECT_STAGE=1 rejects a staged copy (.app.new.) after the requirement is logged.
verify=0
strict=0
deep=0
req=""
prev=""
for arg in "$@"; do
  case "$arg" in
    --verify) verify=1 ;;
    --strict) strict=1 ;;
    --deep) deep=1 ;;
    -R=*) req="${arg#-R=}" ;;
  esac
  if [[ "$prev" == "-R" ]]; then
    req="$arg"
  fi
  prev="$arg"
done

if [[ "$verify" != 1 ]]; then
  exit 0
fi

if [[ -n "${SKYLINE_TEST_CODESIGN_LOG:-}" ]]; then
  printf 'verify strict=%s deep=%s req=%s\n' "$strict" "$deep" "$req" >> "$SKYLINE_TEST_CODESIGN_LOG"
fi

if [[ "${SKYLINE_TEST_CODESIGN_REJECT_STAGE:-}" == 1 ]]; then
  for arg in "$@"; do
    case "$arg" in
      *".app.new."*) echo "code object is not signed at all" >&2; exit 1 ;;
    esac
  done
fi

# Share post-swap check is `codesign --verify --strict` with no -R and no --deep.
if [[ "$verify" == 1 && "$strict" == 1 && "$deep" != 1 && -z "$req" ]]; then
  if [[ "${SKYLINE_TEST_POSTSWAP_FAIL:-}" == 1 ]]; then
    echo "post-swap verify failed" >&2
    exit 1
  fi
  exit 0
fi

if [[ "$strict" != 1 || "$deep" != 1 ]]; then
  echo "fake codesign: verification is not strict and deep" >&2
  exit 1
fi
if ! printf '%s\n' "$req" | grep -Eq '^identifier "com\.briangage\.Skyline(\.share)?" and certificate leaf = H"[0-9A-Fa-f]{40}"$'; then
  echo "fake codesign: requirement is not the strict single-leaf form: $req" >&2
  exit 1
fi

leaf="$(printf '%s\n' "$req" | sed -n 's/.*certificate leaf = H"\([0-9A-Fa-f]\{40\}\)".*/\1/p')"
want="${SKYLINE_TEST_SIGNING_SHA1:-7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6}"
leaf_l="$(printf '%s' "$leaf" | tr 'A-F' 'a-f')"
want_l="$(printf '%s' "$want" | tr 'A-F' 'a-f')"
if [[ "$leaf_l" != "$want_l" ]]; then
  echo "code does not satisfy specified requirement" >&2
  exit 1
fi
# When the bundle has a real CFBundleIdentifier, it must match the requirement.
# Text stand-ins used by the original cases do not parse and are left alone.
target=""
for arg in "$@"; do
  case "$arg" in
    -*) ;;
    *) target="$arg" ;;
  esac
done
if [[ -n "$target" && -f "$target/Contents/Info.plist" ]]; then
  bundle_id="$(python3 - "$target/Contents/Info.plist" <<'PY' 2>/dev/null || true
import plistlib, sys
try:
    with open(sys.argv[1], "rb") as handle:
        data = plistlib.load(handle)
except Exception:
    sys.exit(0)
print(data.get("CFBundleIdentifier", ""))
PY
)"
  req_id="$(printf '%s\n' "$req" | sed -n 's/.*identifier "\([^"]*\)".*/\1/p')"
  if [[ -n "$bundle_id" && -n "$req_id" && "$bundle_id" != "$req_id" ]]; then
    echo "identifier $bundle_id does not match requirement" >&2
    exit 1
  fi
fi
exit 0
EOF

cat > "$FAKE/brctl" <<'EOF'
#!/bin/bash
[[ "${1:-}" == "download" && -n "${2:-}" ]] || exit 0
target="$2"
if [[ "${SKYLINE_TEST_BRCTL_NOOP:-}" == 1 ]]; then
  exit 0
fi
if [[ -f "$target.pending" ]]; then
  (
    sleep "${SKYLINE_TEST_DOWNLOAD_DELAY:-0}"
    cp "$target.pending" "$target"
    rm -f "$target.dataless"
  ) &
  exit 0
fi
rm -f "$target.dataless"
exit 0
EOF

cat > "$FAKE/stat" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "-f" && "${2:-}" == "%Sf" && -n "${3:-}" ]]; then
  if [[ -e "$3.dataless" ]]; then
    echo "compressed,dataless"
  else
    echo ""
  fi
  exit 0
fi
if [[ "${1:-}" == "-f" && "${2:-}" == "%z" && -n "${3:-}" && -f "$3" ]]; then
  wc -c < "$3" | tr -d '[:space:]'
  exit 0
fi
echo "unexpected stat: $*" >&2
exit 1
EOF

cat > "$FAKE/osascript" <<'EOF'
#!/bin/bash
# One process that ignores TERM, so the installer has to SIGKILL it. The ignored
# disposition is kept across exec, and there is no child left behind.
if [[ -n "${SKYLINE_TEST_OSASCRIPT_PID:-}" ]]; then
  echo $$ > "$SKYLINE_TEST_OSASCRIPT_PID"
fi
trap '' TERM
exec sleep 60
EOF

cat > "$FAKE/pgrep" <<'EOF'
#!/bin/bash
if [[ "${SKYLINE_TEST_APP_RUNNING:-0}" == 1 ]]; then
  if [[ -n "${SKYLINE_TEST_APP_DEAD:-}" && -f "$SKYLINE_TEST_APP_DEAD" ]]; then
    exit 1
  fi
  exit 0
fi
exit 1
EOF

cat > "$FAKE/pkill" <<'EOF'
#!/bin/bash
echo "pkill $*" >> "${SKYLINE_TEST_PKILL_LOG:-/tmp/skyline-test-pkill.log}"
if [[ -n "${SKYLINE_TEST_APP_DEAD:-}" ]]; then
  : > "$SKYLINE_TEST_APP_DEAD"
fi
exit 0
EOF

cat > "$FAKE/open" <<'EOF'
#!/bin/bash
echo "$*" >> "${SKYLINE_TEST_OPEN_LOG:-/tmp/skyline-test-open.log}"
if [[ "${SKYLINE_TEST_OPEN_FAIL:-}" == 1 ]]; then
  exit 1
fi
if [[ -n "${SKYLINE_TEST_HEALTH_PATH:-}" && -n "${SKYLINE_TEST_HEALTH_BODY:-}" ]]; then
  mkdir -p "$(dirname "$SKYLINE_TEST_HEALTH_PATH")"
  printf '%s\n' "$SKYLINE_TEST_HEALTH_BODY" > "$SKYLINE_TEST_HEALTH_PATH"
fi
exit 0
EOF

cat > "$FAKE/mv" <<'EOF'
#!/bin/bash
# Pauses after the aside rename so a test can signal the installer in that window.
# Fails the stage-to-dest rename when asked, so the exit trap's restore can be checked.
if [[ "${SKYLINE_TEST_MV_FAIL_SWAP:-}" == 1 && "${1:-}" == *".app.new."* ]]; then
  echo "mv: swap failed" >&2
  exit 1
fi
if [[ "${SKYLINE_TEST_MV_PAUSE:-}" == aside && "${2:-}" == *".app.previous."* ]]; then
  /bin/mv "$@"
  : > "${SKYLINE_TEST_MV_READY:?}"
  sleep "${SKYLINE_TEST_MV_PAUSE_SECS:-2}"
  exit 0
fi
exec /bin/mv "$@"
EOF
chmod +x "$FAKE/ditto" "$FAKE/codesign" "$FAKE/brctl" "$FAKE/stat" "$FAKE/osascript" "$FAKE/pgrep" "$FAKE/pkill" "$FAKE/open" "$FAKE/mv"

export SKYLINE_DITTO="$FAKE/ditto"
export SKYLINE_CODESIGN="$FAKE/codesign"
export SKYLINE_BRCTL="$FAKE/brctl"
export SKYLINE_STAT="$FAKE/stat"
export SKYLINE_OSASCRIPT="$FAKE/osascript"
export SKYLINE_PGREP="$FAKE/pgrep"
export SKYLINE_PKILL="$FAKE/pkill"
export SKYLINE_OPEN="$FAKE/open"

reset_hooks() {
  unset SKYLINE_TEST_STAGE_GATE SKYLINE_TEST_DITTO_FAIL_STAGE SKYLINE_TEST_DITTO_FAIL_EXTRACT
  unset SKYLINE_TEST_CODESIGN_REJECT_STAGE SKYLINE_TEST_DOWNLOAD_DELAY SKYLINE_TEST_BRCTL_NOOP
  unset SKYLINE_TEST_APP_RUNNING SKYLINE_TEST_MV_PAUSE SKYLINE_TEST_MV_READY SKYLINE_TEST_MV_PAUSE_SECS
  unset SKYLINE_TEST_MV_FAIL_SWAP SKYLINE_TEST_SIGNING_SHA1
  export SKYLINE_DOWNLOAD_TIMEOUT=5
  export SKYLINE_POLL_INTERVAL=0.1
  export SKYLINE_QUIT_TIMEOUT=2
  export SKYLINE_QUIT_POLLS=4
  export SKYLINE_QUIT_POLL_INTERVAL=0.1
}

new_case() {
  CASE="$BASE/case-$1"
  rm -rf "$CASE"
  mkdir -p "$CASE/tmp" "$CASE/Applications" \
    "$CASE/home/Library/Preferences" \
    "$CASE/home/Library/Application Support/com.briangage.Skyline" \
    "$CASE/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline" \
    "$CASE/zip"
  export TMPDIR="$CASE/tmp"
  export HOME="$CASE/home"
  DEST="$CASE/Applications/Skyline.app"
  APPDIR="$CASE/Applications"
  ZIPDIR="$CASE/zip"
  export SKYLINE_INSTALL_DEST="$DEST"
  export SKYLINE_TEST_OPEN_LOG="$CASE/open.log"
  export SKYLINE_TEST_PKILL_LOG="$CASE/pkill.log"
  export SKYLINE_TEST_APP_DEAD="$CASE/app.dead"
  export SKYLINE_TEST_CODESIGN_LOG="$CASE/codesign.log"
  : > "$CASE/open.log"
  : > "$CASE/codesign.log"
  printf 'cities-canary\n' > "$HOME/Library/Preferences/com.briangage.Skyline.plist"
  printf 'support-canary\n' > "$HOME/Library/Application Support/com.briangage.Skyline/sync-state.json"
  printf 'sync-canary\n' > "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json"
  {
    hash_file "$HOME/Library/Preferences/com.briangage.Skyline.plist"
    hash_file "$HOME/Library/Application Support/com.briangage.Skyline/sync-state.json"
    hash_file "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json"
  } > "$CASE/user.snap"
  reset_hooks
}

assert_user_data() {
  local now="$CASE/user.now"
  {
    hash_file "$HOME/Library/Preferences/com.briangage.Skyline.plist"
    hash_file "$HOME/Library/Application Support/com.briangage.Skyline/sync-state.json"
    hash_file "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json"
  } > "$now"
  cmp -s "$CASE/user.snap" "$now" || fail "user data changed ($1)"
}

seed_old() {
  mkdir -p "$DEST/Contents"
  printf 'OLD\n' > "$DEST/OLD-MARKER"
}

make_bundle() {
  local app="$1" with_widget="${2:-1}"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS"
  printf 'app-plist\n' > "$app/Contents/Info.plist"
  printf 'fake-binary\n' > "$app/Contents/MacOS/Skyline"
  if [[ "$with_widget" == 1 ]]; then
    printf 'widget-plist\n' > "$app/Contents/PlugIns/SkylineWidget.appex/Contents/Info.plist"
    printf 'widget-binary\n' > "$app/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget"
  fi
}

make_zip() {
  local src="$1" dest="$2"
  python3 - "$src" "$dest" <<'PY'
import os, sys, zipfile
src, dest = sys.argv[1], sys.argv[2]
parent = os.path.dirname(src)
with zipfile.ZipFile(dest, "w") as z:
    for dirpath, _, files in os.walk(src):
        for name in files:
            full = os.path.join(dirpath, name)
            arc = os.path.relpath(full, parent)
            z.write(full, arc)
PY
}

prepare_zip() {
  local with_widget="${1:-1}"
  rm -rf "$CASE/src"
  make_bundle "$CASE/src/Skyline.app" "$with_widget"
  make_zip "$CASE/src/Skyline.app" "$ZIPDIR/Skyline.zip"
}

write_good_sha() {
  write_sha256_file "$ZIPDIR/Skyline.zip" "$ZIPDIR/Skyline.sha256"
}

assert_no_leftovers() {
  local f
  for f in "$APPDIR"/.Skyline.app.new.* "$APPDIR"/.Skyline.app.previous.*; do
    if [[ -e "$f" ]]; then
      fail "leftover $f"
    fi
  done
  [[ ! -d "$TMPDIR/skyline-install.lock" ]] || fail "lock left behind"
}

assert_installed() {
  [[ -f "$DEST/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget" ]] || fail "widget binary missing after install"
  grep -q 'widget-binary' "$DEST/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget" || fail "widget contents wrong"
  [[ ! -e "$DEST/OLD-MARKER" ]] || fail "old app still in place"
  grep -q "Installed $DEST" "$1" || fail "missing Installed line in $1"
  grep -q "$DEST" "$CASE/open.log" || fail "open was not called"
  assert_no_leftovers
  assert_user_data "after install"
}

run_sync() {
  local outfile="$1"; shift
  set +e
  /bin/bash "$INSTALLER" "$@" >"$outfile" 2>&1
  RC=$?
  set -e
}

launch() {
  local outfile="$1"; shift
  /bin/bash "$INSTALLER" "$@" >"$outfile" 2>&1 &
  LAUNCH_PID=$!
  PIDS="$PIDS $LAUNCH_PID"
}

# --- publish hash matches the zip, and the installer accepts that file ---
new_case publish
prepare_zip 1
write_good_sha
got="$(awk 'NF { print $1; exit }' "$ZIPDIR/Skyline.sha256")"
[[ "$got" == "$(hash_file "$ZIPDIR/Skyline.zip")" ]] || fail "publish hash mismatch"
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "publish-hash install rc=$RC"; }
grep -q "SHA-256 OK" "$CASE/out.txt" || fail "missing SHA-256 OK"
assert_installed "$CASE/out.txt"
pass "publish Skyline.sha256 matches and installs"

# --- shasum's "hash  filename" form, and uppercase hex ---
new_case hashforms
prepare_zip 1
digest="$(hash_file "$ZIPDIR/Skyline.zip")"
printf '%s  Skyline.zip\n' "$digest" > "$ZIPDIR/Skyline.sha256"
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "two-field hash rc=$RC"; }
assert_installed "$CASE/out.txt"
printf '%s\n' "$digest" | tr 'a-f' 'A-F' > "$ZIPDIR/Skyline.sha256"
# Re-seed; the previous install removed OLD-MARKER. A second install of the same bytes is fine.
printf 'OLD\n' > "$DEST/OLD-MARKER"
: > "$CASE/open.log"
run_sync "$CASE/out2.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out2.txt" >&2; fail "uppercase hash rc=$RC"; }
assert_installed "$CASE/out2.txt"
pass "sha256 accepts two-field and uppercase hashes"

# --- mismatch refuses and leaves the old app ---
new_case mismatch
prepare_zip 1
printf '0000000000000000000000000000000000000000000000000000000000000000\n' > "$ZIPDIR/Skyline.sha256"
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "mismatch rc=$RC"; }
grep -q "does not match" "$CASE/out.txt" || fail "mismatch message missing"
grep -q "nothing changed" "$CASE/out.txt" || fail "mismatch should say nothing changed"
[[ -f "$DEST/OLD-MARKER" ]] || fail "mismatch replaced the old app"
[[ ! -s "$CASE/open.log" ]] || fail "mismatch opened the app"
assert_no_leftovers
assert_user_data "mismatch"
pass "sha256 mismatch refuses"

# --- no sidecar still installs (signature check remains) ---
new_case nosha
prepare_zip 1
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "missing sidecar rc=$RC"; }
grep -q "SHA-256 OK" "$CASE/out.txt" && fail "unexpected SHA-256 OK without a sidecar"
grep -qF "No Skyline.sha256 next to the zip; skipping the SHA-256 check (signature still verified)." "$CASE/out.txt" \
  || fail "missing sidecar notice"
assert_installed "$CASE/out.txt"
pass "missing sidecar still installs"

# --- dataless / not-yet-downloaded zip is waited on, then installed ---
new_case evicted
prepare_zip 1
cp "$ZIPDIR/Skyline.zip" "$ZIPDIR/Skyline.zip.pending"
printf 'placeholder\n' > "$ZIPDIR/Skyline.zip"
: > "$ZIPDIR/Skyline.zip.dataless"
write_sha256_file "$ZIPDIR/Skyline.zip.pending" "$ZIPDIR/Skyline.sha256"
export SKYLINE_TEST_DOWNLOAD_DELAY=0.4
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "evicted rc=$RC"; }
grep -q "Waiting for iCloud to download Skyline.zip" "$CASE/out.txt" || fail "did not wait for the evicted zip"
assert_installed "$CASE/out.txt"
pass "evicted zip waits for download"

# --- bytes present but not a zip yet (download still finishing) ---
new_case partial
prepare_zip 1
cp "$ZIPDIR/Skyline.zip" "$ZIPDIR/Skyline.zip.pending"
printf 'not-a-zip-yet\n' > "$ZIPDIR/Skyline.zip"
write_sha256_file "$ZIPDIR/Skyline.zip.pending" "$ZIPDIR/Skyline.sha256"
export SKYLINE_TEST_DOWNLOAD_DELAY=0.4
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "partial rc=$RC"; }
grep -q "Waiting for iCloud to download Skyline.zip" "$CASE/out.txt" || fail "did not wait for the partial zip"
assert_installed "$CASE/out.txt"
pass "partial zip waits until zipinfo succeeds"

# --- download never finishes ---
new_case timeout
prepare_zip 1
cp "$ZIPDIR/Skyline.zip" "$ZIPDIR/Skyline.zip.pending"
printf 'placeholder\n' > "$ZIPDIR/Skyline.zip"
: > "$ZIPDIR/Skyline.zip.dataless"
write_good_sha
export SKYLINE_TEST_BRCTL_NOOP=1
export SKYLINE_DOWNLOAD_TIMEOUT=2
seed_old
start=$(date +%s)
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
end=$(date +%s)
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "timeout rc=$RC"; }
grep -q "didn't download from iCloud" "$CASE/out.txt" || fail "timeout message missing"
grep -q "nothing changed" "$CASE/out.txt" || fail "timeout should say nothing changed"
[[ -f "$DEST/OLD-MARKER" ]] || fail "timeout replaced the old app"
(( end - start >= 1 && end - start < 15 )) || fail "timeout took $((end - start))s"
assert_no_leftovers
assert_user_data "timeout"
pass "download timeout refuses"

# --- unsafe path ---
new_case unsafe
python3 - "$ZIPDIR/Skyline.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("../evil.txt", "x")
PY
write_good_sha
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "unsafe rc=$RC"; }
grep -q "unsafe path" "$CASE/out.txt" || fail "unsafe message missing"
[[ -f "$DEST/OLD-MARKER" ]] || fail "unsafe path replaced the old app"
assert_user_data "unsafe"
pass "unsafe zip path refuses"

# --- archive missing the widget ---
new_case nowidget
prepare_zip 0
write_good_sha
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "nowidget rc=$RC"; }
grep -q "widget binary" "$CASE/out.txt" || fail "widget message missing"
grep -q "nothing changed" "$CASE/out.txt" || fail "widget check should say nothing changed"
[[ -f "$DEST/OLD-MARKER" ]] || fail "incomplete archive replaced the old app"
assert_no_leftovers
assert_user_data "nowidget"
pass "missing widget refuses before staging"

# --- ditto extract failure ---
new_case extractfail
prepare_zip 1
write_good_sha
export SKYLINE_TEST_DITTO_FAIL_EXTRACT=1
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "extract rc=$RC"; }
grep -q "ditto failed" "$CASE/out.txt" || fail "extract ditto message missing"
grep -q "nothing changed" "$CASE/out.txt" || fail "extract failure should say nothing changed"
[[ -f "$DEST/OLD-MARKER" ]] || fail "extract failure replaced the old app"
assert_no_leftovers
pass "extract ditto failure is reported"

# --- ditto stage failure leaves the old app ---
new_case stagefail
prepare_zip 1
write_good_sha
export SKYLINE_TEST_DITTO_FAIL_STAGE=1
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "stage ditto rc=$RC"; }
grep -q "could not stage" "$CASE/out.txt" || fail "stage ditto message missing"
grep -q "nothing changed" "$CASE/out.txt" || fail "stage ditto should say nothing changed"
[[ -f "$DEST/OLD-MARKER" ]] || fail "stage ditto failure replaced the old app"
assert_no_leftovers
assert_user_data "stage ditto"
pass "stage ditto failure leaves the old app"

# --- staged codesign failure ---
new_case stageverify
prepare_zip 1
write_good_sha
export SKYLINE_TEST_CODESIGN_REJECT_STAGE=1
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "stage verify rc=$RC"; }
grep -q "staged copy failed verification" "$CASE/out.txt" || fail "stage verify message missing"
[[ -f "$DEST/OLD-MARKER" ]] || fail "stage verify replaced the old app"
assert_no_leftovers
assert_user_data "stage verify"
pass "staged copy verification failure leaves the old app"

# --- live lock: second run exits 4 and does not touch the holder's files ---
new_case livelock
prepare_zip 1
write_good_sha
seed_old
# Stdio is redirected so a survivor cannot hold the test runner's stdout pipe open.
sleep 60 >/dev/null 2>&1 &
holder=$!
PIDS="$PIDS $holder"
mkdir -p "$TMPDIR/skyline-install.lock"
printf '%s\n' "$holder" > "$TMPDIR/skyline-install.lock/pid"
start=$(date +%s)
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
end=$(date +%s)
[[ "$RC" == 4 ]] || { cat "$CASE/out.txt" >&2; fail "live lock rc=$RC"; }
grep -q "already running" "$CASE/out.txt" || fail "live lock message missing"
grep -q "nothing changed" "$CASE/out.txt" || fail "live lock should say nothing changed"
[[ "$(cat "$TMPDIR/skyline-install.lock/pid")" == "$holder" ]] || fail "live lock pid was replaced"
kill -0 "$holder" 2>/dev/null || fail "live lock holder was killed"
[[ -f "$DEST/OLD-MARKER" ]] || fail "live lock touched the installed app"
(( end - start < 5 )) || fail "live lock took too long ($((end - start))s)"
assert_user_data "live lock"
# SIGKILL, and do not wait: waiting on a killed child re-enters the exit trap in this bash.
# disown so bash does not report "Killed" for this job.
disown "$holder" 2>/dev/null || true
kill -KILL "$holder" 2>/dev/null || true
pass "live lock refuses without touching the holder"

# --- stale lock from a dead pid is recovered ---
new_case stale
prepare_zip 1
write_good_sha
seed_old
# A pid that is not running. No child process: waiting on one trips a buggy EXIT trap in some bashes.
dead=2147483646
if kill -0 "$dead" 2>/dev/null; then dead=2147483645; fi
kill -0 "$dead" 2>/dev/null && fail "could not find a dead pid for the stale-lock test"
mkdir -p "$TMPDIR/skyline-install.lock"
printf '%s\n' "$dead" > "$TMPDIR/skyline-install.lock/pid"
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "stale lock rc=$RC"; }
assert_installed "$CASE/out.txt"
pass "stale lock is recovered"

# --- two installs at once: one installs, the other refuses, and the first stage survives ---
new_case concurrent
prepare_zip 1
write_good_sha
seed_old
export SKYLINE_TEST_STAGE_GATE="$CASE/gate"
launch "$CASE/first.txt" "$ZIPDIR/Skyline.zip"
first=$LAUNCH_PID
canary=""
i=0
while [[ ! -f "$canary" ]]; do
  canary=""
  for f in "$APPDIR"/.Skyline.app.new.*/CANARY; do
    if [[ -f "$f" ]]; then canary="$f"; break; fi
  done
  i=$((i + 1))
  if (( i > 100 )); then
    echo "---- first installer (no canary yet) ----" >&2
    cat "$CASE/first.txt" >&2 || true
    fail "first install never started staging"
  fi
  if ! kill -0 "$first" 2>/dev/null; then
    echo "---- first installer exited early ----" >&2
    cat "$CASE/first.txt" >&2 || true
    fail "first install exited before staging"
  fi
  sleep 0.05
done
[[ "$(cat "$TMPDIR/skyline-install.lock/pid")" == "$first" ]] || fail "lock pid is not the first installer"
launch "$CASE/second.txt" "$ZIPDIR/Skyline.zip"
second=$LAUNCH_PID
i=0
while kill -0 "$second" 2>/dev/null; do
  i=$((i + 1))
  if (( i > 30 )); then
    echo "---- second installer hung ----" >&2
    cat "$CASE/second.txt" >&2 || true
    fail "second install did not exit"
  fi
  sleep 0.1
done
set +e
wait "$second"
second_rc=$?
set -e
[[ "$second_rc" == 4 ]] || { cat "$CASE/second.txt" >&2; fail "second rc=$second_rc"; }
grep -q "already running" "$CASE/second.txt" || fail "second message missing"
grep -q "nothing changed" "$CASE/second.txt" || fail "second should say nothing changed"
grep -q "Installed " "$CASE/second.txt" && fail "second install reported success"
[[ -f "$canary" ]] || fail "second run deleted the first run's stage"
[[ -f "$DEST/OLD-MARKER" ]] || fail "second run replaced the app before the first finished"
[[ "$(cat "$TMPDIR/skyline-install.lock/pid")" == "$first" ]] || fail "second run stole the lock"
stages=0
for f in "$APPDIR"/.Skyline.app.new.*; do
  if [[ -d "$f" ]]; then stages=$((stages + 1)); fi
done
[[ "$stages" == 1 ]] || fail "expected one staging dir while the first install runs, found $stages"
: > "$CASE/gate"
i=0
while kill -0 "$first" 2>/dev/null; do
  i=$((i + 1))
  if (( i > 200 )); then
    echo "---- first installer hung after gate ----" >&2
    cat "$CASE/first.txt" >&2 || true
    fail "first install did not finish"
  fi
  sleep 0.1
done
set +e
wait "$first"
first_rc=$?
set -e
[[ "$first_rc" == 0 ]] || { cat "$CASE/first.txt" >&2; fail "first rc=$first_rc"; }
assert_installed "$CASE/first.txt"
assert_user_data "concurrent"
pass "concurrent install: one succeeds, the other refuses"

# --- osascript quit times out and pkill runs ---
new_case quit
prepare_zip 1
write_good_sha
export SKYLINE_TEST_APP_RUNNING=1
export SKYLINE_QUIT_TIMEOUT=1
export SKYLINE_QUIT_POLLS=2
export SKYLINE_QUIT_POLL_INTERVAL=0.1
export SKYLINE_TEST_OSASCRIPT_PID="$CASE/osascript.pid"
seed_old
start=$(date +%s)
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
end=$(date +%s)
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "quit timeout rc=$RC"; }
grep -q "pkill" "$CASE/pkill.log" || fail "pkill was not used"
(( end - start < 15 )) || fail "quit path took $((end - start))s"
[[ -s "$CASE/osascript.pid" ]] || fail "osascript never started"
osa=$(cat "$CASE/osascript.pid")
if kill -0 "$osa" 2>/dev/null; then
  kill -KILL "$osa" 2>/dev/null || true
  fail "osascript was still running after the quit timeout"
fi
assert_installed "$CASE/out.txt"
pass "osascript timeout falls back to pkill"

# --- HUP/TERM after the aside rename, before the new app is moved into place ---
signal_during_swap() {
  local sig="$1" p i
  new_case "swap$sig"
  prepare_zip 1
  write_good_sha
  seed_old
  export SKYLINE_TEST_MV_PAUSE=aside
  export SKYLINE_TEST_MV_READY="$CASE/mv.ready"
  export SKYLINE_TEST_MV_PAUSE_SECS=1
  PATH="$FAKE:$PATH" /bin/bash "$INSTALLER" "$ZIPDIR/Skyline.zip" >"$CASE/out.txt" 2>&1 &
  p=$!
  PIDS="$PIDS $p"
  i=0
  while [[ ! -f "$CASE/mv.ready" ]]; do
    i=$((i + 1))
    if (( i > 100 )); then
      cat "$CASE/out.txt" >&2 || true
      fail "swap never reached the aside rename ($sig)"
    fi
    if ! kill -0 "$p" 2>/dev/null; then
      cat "$CASE/out.txt" >&2 || true
      fail "installer exited before the aside rename ($sig)"
    fi
    sleep 0.05
  done
  [[ ! -e "$DEST" ]] || fail "destination still present when $sig was sent"
  kill -"$sig" "$p" 2>/dev/null || true
  set +e
  wait "$p"
  RC=$?
  set -e
  [[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "signal $sig during swap rc=$RC"; }
  [[ -d "$DEST" ]] || fail "Skyline.app missing after $sig during swap"
  assert_installed "$CASE/out.txt"
  pass "signal $sig during swap leaves Skyline.app in place"
}
signal_during_swap TERM
signal_during_swap HUP

# --- a failed stage-to-dest rename restores the old app ---
new_case swapfail
prepare_zip 1
write_good_sha
seed_old
export SKYLINE_TEST_MV_FAIL_SWAP=1
set +e
PATH="$FAKE:$PATH" /bin/bash "$INSTALLER" "$ZIPDIR/Skyline.zip" >"$CASE/out.txt" 2>&1
RC=$?
set -e
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "failed swap rc=$RC"; }
grep -q "previous version restored" "$CASE/out.txt" || fail "failed swap message missing"
[[ -f "$DEST/OLD-MARKER" ]] || fail "failed swap did not restore the old app"
assert_no_leftovers
assert_user_data "failed swap"
pass "failed swap restores the old app"

# --- the two pinned leaves are the same in the installer, the build script, and the README ---
for h in 7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6 54F905943CCCFD406F9E8CE0089B192DCA6B7F30; do
  grep -q "$h" "$INSTALLER" || fail "install-verified.sh missing $h"
  grep -q "$h" "$ROOT/build-app.sh" || fail "build-app.sh missing $h"
  grep -q "$h" "$ROOT/README.md" || fail "README.md missing $h"
  # publish-icloud.sh splices the installer in with `sed 1d`, so the pins must survive that.
  grep -q "$h" <<< "$(sed '1d' "$INSTALLER")" || fail "Install Skyline.command would drop $h"
done
grep -q 'CERT_SHA1_M1=' "$INSTALLER" || fail "missing CERT_SHA1_M1"
grep -q 'CERT_SHA1_NEO=' "$INSTALLER" || fail "missing CERT_SHA1_NEO"
if grep -q '^CERT_SHA1=' "$INSTALLER"; then
  fail "single CERT_SHA1 pin is still assigned"
fi
grep -F 'identifier \"$BUNDLE_ID\" and certificate leaf = H\"$hash\"' "$INSTALLER" >/dev/null \
  || fail "installer no longer builds a per-leaf requirement"
pass "signing pins match in the installer, build-app.sh, README, and the iCloud command"

# --- build-app.sh selects whichever allowed leaf is present ---
print_id() {
  /bin/bash "$ROOT/build-app.sh" --print-signing-identity "$@"
}
lower() { printf '%s' "$1" | tr 'A-F' 'a-f'; }
got="$(print_id "7E4D9F1DC62E5FC81F7D9C2B3F882A9EB15A28D6")"
[[ "$(lower "$got")" == "7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6" ]] || fail "M1-only identity: $got"
got="$(print_id "54f905943cccfd406f9e8ce0089b192dca6b7f30")"
[[ "$(lower "$got")" == "54f905943cccfd406f9e8ce0089b192dca6b7f30" ]] || fail "Neo-only identity: $got"
got="$(print_id "7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6" "54F905943CCCFD406F9E8CE0089B192DCA6B7F30")"
[[ "$(lower "$got")" == "54f905943cccfd406f9e8ce0089b192dca6b7f30" ]] || fail "both identities should prefer Neo: $got"
got="$(print_id "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "54F905943CCCFD406F9E8CE0089B192DCA6B7F30" "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")"
[[ "$(lower "$got")" == "54f905943cccfd406f9e8ce0089b192dca6b7f30" ]] || fail "Neo among other hashes: $got"
set +e
print_id "0123456789abcdef0123456789abcdef01234567" >"$BASE/id-none.txt" 2>&1
id_rc=$?
set -e
[[ "$id_rc" != 0 ]] || fail "foreign identity was accepted"
grep -q "54F905943CCCFD406F9E8CE0089B192DCA6B7F30" "$BASE/id-none.txt" || fail "refusal omitted the Neo hash"
grep -q "7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6" "$BASE/id-none.txt" || fail "refusal omitted the M1 hash"
grep -qi "refusing" "$BASE/id-none.txt" || fail "refusal was not explicit"
set +e
print_id >"$BASE/id-empty.txt" 2>&1
id_rc=$?
set -e
[[ "$id_rc" != 0 ]] || fail "missing identity was accepted"
grep -qi "refusing" "$BASE/id-empty.txt" || fail "empty identity refusal was not explicit"
pass "build-app.sh selects whichever allowed signing hash is present"

# --- a bundle signed by the retired M1 leaf is accepted ---
new_case oldcert
prepare_zip 1
write_good_sha
export SKYLINE_TEST_SIGNING_SHA1="7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6"
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "old cert rc=$RC"; }
grep -q 'Signature OK:' "$CASE/out.txt" || fail "old cert missing Signature OK"
grep -q '7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6' "$CASE/out.txt" || fail "old cert Signature OK omitted the M1 hash"
grep -q 'identifier "com.briangage.Skyline"' "$CASE/out.txt" || fail "old cert Signature OK omitted the bundle id"
grep -q 'strict=1 deep=1' "$CASE/codesign.log" || fail "old cert verify was not strict and deep"
grep -q '7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6' "$CASE/codesign.log" || fail "old cert was not offered to codesign"
assert_installed "$CASE/out.txt"
pass "old M1 signing certificate is accepted"

# --- a bundle signed by the Neo leaf is accepted ---
new_case neocert
prepare_zip 1
write_good_sha
export SKYLINE_TEST_SIGNING_SHA1="54f905943cccfd406f9e8ce0089b192dca6b7f30"
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt"; echo "---- codesign ----"; cat "$CASE/codesign.log"; } >&2
[[ "$RC" == 0 ]] || fail "neo cert rc=$RC"
grep -qi '54F905943CCCFD406F9E8CE0089B192DCA6B7F30' "$CASE/out.txt" || fail "neo cert Signature OK omitted the Neo hash"
grep -q 'identifier "com.briangage.Skyline"' "$CASE/out.txt" || fail "neo cert Signature OK omitted the bundle id"
grep -q 'strict=1 deep=1' "$CASE/codesign.log" || fail "neo cert verify was not strict and deep"
grep -qi '54F905943CCCFD406F9E8CE0089B192DCA6B7F30' "$CASE/codesign.log" || fail "neo cert was not offered to codesign"
assert_installed "$CASE/out.txt"
pass "new Neo signing certificate is accepted"

# --- any other leaf is refused, and both allowed leaves were actually checked ---
new_case othercert
prepare_zip 1
write_good_sha
export SKYLINE_TEST_SIGNING_SHA1="0123456789abcdef0123456789abcdef01234567"
seed_old
run_sync "$CASE/out.txt" "$ZIPDIR/Skyline.zip"
[[ "$RC" == 1 ]] || { cat "$CASE/out.txt" >&2; fail "other cert rc=$RC"; }
grep -q "REFUSING TO INSTALL" "$CASE/out.txt" || fail "other cert missing refusal"
grep -q "not signed by the expected certificate" "$CASE/out.txt" || fail "other cert message changed"
grep -q "allowed leaf SHA-1" "$CASE/out.txt" || fail "other cert did not name the allow-list"
grep -q '7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6' "$CASE/codesign.log" || fail "other cert did not try the M1 leaf"
grep -qi '54F905943CCCFD406F9E8CE0089B192DCA6B7F30' "$CASE/codesign.log" || fail "other cert did not try the Neo leaf"
if grep -qi '0123456789abcdef0123456789abcdef01234567' "$CASE/codesign.log"; then
  fail "other cert was treated as allowed"
fi
grep -q 'identifier "com.briangage.Skyline"' "$CASE/codesign.log" || fail "other cert requirements dropped the bundle id"
grep -q 'strict=1 deep=1' "$CASE/codesign.log" || fail "other cert verify was not strict and deep"
[[ -f "$DEST/OLD-MARKER" ]] || fail "other cert replaced the old app"
[[ ! -s "$CASE/open.log" ]] || fail "other cert opened the app"
assert_no_leftovers
assert_user_data "other cert"
pass "other signing certificate is refused"

if [[ -x "$ROOT/scripts/test-share-variant.sh" ]]; then
  /bin/bash "$ROOT/scripts/test-share-variant.sh"
fi

echo "ALL PASS"
