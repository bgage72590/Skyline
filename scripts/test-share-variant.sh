#!/usr/bin/env bash
# Share installer, publish, and build-script cases. Invoked by test-install-verified.sh
# after that harness has exported its ditto/codesign fakes. Does not touch a live iCloud folder.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASH_BIN="${SKYLINE_TEST_BASH:-/bin/bash}"
fail() { echo "FAIL share: $*" >&2; exit 1; }
pass() { echo "  ok $*"; }

[[ -n "${SKYLINE_DITTO:-}" && -x "$SKYLINE_DITTO" ]] || fail "SKYLINE_DITTO is not set (run via test-install-verified.sh)"
[[ -n "${SKYLINE_CODESIGN:-}" && -x "$SKYLINE_CODESIGN" ]] || fail "SKYLINE_CODESIGN is not set"

unset SKYLINE_INSTALL_DEST SKYLINE_TEST_OPEN_FAIL SKYLINE_TEST_HEALTH_PATH SKYLINE_TEST_HEALTH_BODY \
  SKYLINE_TEST_POSTSWAP_FAIL SKYLINE_TEST_DITTO_FAIL_STAGE SKYLINE_TEST_SIGNING_SHA1 \
  SKYLINE_START_PROBE SKYLINE_LOCK_DIR || true

BASE="$(mktemp -d)"
cleanup() { rm -rf "$BASE"; }
trap cleanup EXIT

mkdir -p "$BASE/bin"
cat > "$BASE/bin/plistbuddy" <<'EOF'
#!/bin/bash
key="${2#Print :}"
python3 - "$key" "$3" <<'PY'
import plistlib, sys
key, path = sys.argv[1], sys.argv[2]
with open(path, "rb") as handle:
    data = plistlib.load(handle)
val = data.get(key, "")
print(val if not isinstance(val, bytes) else val.decode())
PY
EOF
cat > "$BASE/bin/ps" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${SKYLINE_TEST_PS_LOG:-/tmp/skyline-share-ps.log}"
if [[ -n "${SKYLINE_TEST_PS_PID:-}" && -n "${SKYLINE_TEST_PS_COMM:-}" ]]; then
  printf '%s %s\n' "$SKYLINE_TEST_PS_PID" "$SKYLINE_TEST_PS_COMM"
fi
exit 0
EOF
cat > "$BASE/bin/pgrep" <<'EOF'
#!/bin/bash
printf 'pgrep %s\n' "$*" >> "${SKYLINE_TEST_PGREP_LOG:-/tmp/skyline-share-pgrep.log}"
exit 1
EOF
cat > "$BASE/bin/pkill" <<'EOF'
#!/bin/bash
printf 'pkill %s\n' "$*" >> "${SKYLINE_TEST_PKILL_LOG:-/tmp/skyline-share-pkill.log}"
exit 0
EOF
cat > "$BASE/bin/osascript" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${SKYLINE_TEST_OSA_LOG:-/tmp/skyline-share-osa.log}"
exit 0
EOF
cat > "$BASE/bin/probe-ok" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$BASE/bin/probe-fail" <<'EOF'
#!/bin/bash
exit 1
EOF
cat > "$BASE/bin/probe-sleep" <<'EOF'
#!/bin/bash
sleep 30
EOF
chmod +x "$BASE/bin/"*

export SKYLINE_PLISTBUDDY="$BASE/bin/plistbuddy"
export SKYLINE_PS="$BASE/bin/ps"
export SKYLINE_PGREP="$BASE/bin/pgrep"
export SKYLINE_PKILL="$BASE/bin/pkill"
export SKYLINE_OSASCRIPT="$BASE/bin/osascript"
export SKYLINE_START_PROBE="$BASE/bin/probe-ok"
export SKYLINE_DOWNLOAD_TIMEOUT=2
export SKYLINE_POLL_INTERVAL=0.05
export SKYLINE_HEALTH_TIMEOUT=2
export SKYLINE_PROBE_TIMEOUT=1
export SKYLINE_QUIT_TIMEOUT=1
export SKYLINE_QUIT_POLLS=2
export SKYLINE_QUIT_POLL_INTERVAL=0.05

NEO="54F905943CCCFD406F9E8CE0089B192DCA6B7F30"
M1="7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6"
SHARE_ID="com.briangage.Skyline.share"
BRIAN_ID="com.briangage.Skyline"

BAKED="$BASE/install-share.sh"
"$ROOT/scripts/bake-installer.sh" share "$ROOT/scripts/install-verified.sh" "$BAKED"
grep -q 'BUNDLE_ID="com.briangage.Skyline.share"' "$BAKED" || fail "bake did not set the share id"
grep -q 'ALLOWED_CERT_SHA1S="$CERT_SHA1_NEO"' "$BAKED" || fail "bake did not drop the M1 leaf from the allow-list"
grep -q 'Skyline-Releases' "$BAKED" || fail "bake did not retarget the zip"
grep -q 'app_pids' "$BAKED" || fail "baked script has no path match"
if grep -q 'share_pids' "$BAKED"; then
  fail "baked script still has share_pids"
fi

write_plist() {
  local id="$1" build="$2" dest="$3"
  cat > "$dest" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>${id}</string>
<key>CFBundleVersion</key><string>${build}</string>
</dict></plist>
EOF
}

make_zip() {
  local id="$1" build="$2" zip="$3"
  local src="$BASE/bundle"
  rm -rf "$src"
  mkdir -p "$src/Skyline.app/Contents/MacOS" \
    "$src/Skyline.app/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS"
  write_plist "$id" "$build" "$src/Skyline.app/Contents/Info.plist"
  write_plist "${id}.Widget" "$build" "$src/Skyline.app/Contents/PlugIns/SkylineWidget.appex/Contents/Info.plist"
  printf 'bin\n' > "$src/Skyline.app/Contents/MacOS/Skyline"
  printf 'widget\n' > "$src/Skyline.app/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget"
  chmod +x "$src/Skyline.app/Contents/MacOS/Skyline" \
    "$src/Skyline.app/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget"
  rm -f "$zip"
  python3 - "$src" "$zip" <<'PY'
import os, sys, zipfile
src, dest = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(dest, "w") as archive:
    for dirpath, _, files in os.walk(src):
        for name in files:
            full = os.path.join(dirpath, name)
            archive.write(full, os.path.relpath(full, src))
PY
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$zip" | awk '{print $1}' > "${zip%.zip}.sha256"
  else
    shasum -a 256 "$zip" | awk '{print $1}' > "${zip%.zip}.sha256"
  fi
}

new_case() {
  CASE="$BASE/case-$1"
  rm -rf "$CASE"
  mkdir -p "$CASE/tmp" "$CASE/Applications" "$CASE/home/Library/Preferences" \
    "$CASE/home/Library/Application Support/com.briangage.Skyline" \
    "$CASE/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline" \
    "$CASE/zip"
  export HOME="$CASE/home"
  export TMPDIR="$CASE/tmp"
  DEST="$CASE/Applications/Skyline.app"
  export SKYLINE_INSTALL_DEST="$DEST"
  export SKYLINE_TEST_PS_LOG="$CASE/ps.log"
  export SKYLINE_TEST_PGREP_LOG="$CASE/pgrep.log"
  export SKYLINE_TEST_PKILL_LOG="$CASE/pkill.log"
  export SKYLINE_TEST_OSA_LOG="$CASE/osa.log"
  export SKYLINE_TEST_OPEN_LOG="$CASE/open.log"
  : > "$CASE/ps.log"; : > "$CASE/pgrep.log"; : > "$CASE/pkill.log"; : > "$CASE/osa.log"; : > "$CASE/open.log"
  printf 'cities-canary\n' > "$HOME/Library/Preferences/com.briangage.Skyline.plist"
  printf 'support-canary\n' > "$HOME/Library/Application Support/com.briangage.Skyline/sync-state.json"
  printf 'sync-canary\n' > "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json"
  printf 'accuracy-canary\n' > "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline/accuracy.json"
  unset SKYLINE_TEST_OPEN_FAIL SKYLINE_TEST_HEALTH_PATH SKYLINE_TEST_HEALTH_BODY \
    SKYLINE_TEST_POSTSWAP_FAIL SKYLINE_TEST_DITTO_FAIL_STAGE SKYLINE_TEST_PS_PID SKYLINE_TEST_PS_COMM \
    SKYLINE_LOCK_DIR || true
  export SKYLINE_START_PROBE="$BASE/bin/probe-ok"
  export SKYLINE_TEST_SIGNING_SHA1="$NEO"
  export SKYLINE_DOWNLOAD_TIMEOUT=2
}

sha_file() { sha256sum "$1" 2>/dev/null | awk '{print $1}' || shasum -a 256 "$1" | awk '{print $1}'; }

assert_canaries() {
  [[ "$(cat "$HOME/Library/Preferences/com.briangage.Skyline.plist")" == "cities-canary" ]] || fail "$1 prefs"
  [[ "$(cat "$HOME/Library/Application Support/com.briangage.Skyline/sync-state.json")" == "support-canary" ]] || fail "$1 support"
  [[ "$(cat "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")" == "sync-canary" ]] || fail "$1 sync"
  [[ "$(cat "$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline/accuracy.json")" == "accuracy-canary" ]] || fail "$1 accuracy"
}

assert_no_name_kill() {
  if grep -q -- '-x Skyline' "$CASE/ps.log" "$CASE/pgrep.log" "$CASE/pkill.log" "$CASE/osa.log" "$CASE/open.log"; then
    fail "$1 logged -x Skyline"
  fi
  [[ ! -s "$CASE/pgrep.log" && ! -s "$CASE/pkill.log" ]] || fail "$1 invoked pgrep or pkill"
}

assert_open_count() {
  local want="$1" n
  n="$(grep -c . "$CASE/open.log" || true)"
  [[ "$n" == "$want" ]] || { echo "open.log:" >&2; cat "$CASE/open.log" >&2; fail "$2 opened $n time(s), want $want"; }
  if [[ "$want" != 0 ]]; then
    grep -q -- '-a ' "$CASE/open.log" && fail "$2 used open -a"
    grep -qxF "$DEST" "$CASE/open.log" || fail "$2 did not open $DEST by path"
  fi
}

run_share() {
  set +e
  "$BASH_BIN" "$BAKED" "$@" >"$CASE/out.txt" 2>&1
  RC=$?
  set -e
}

# --- Brian-id destination is refused before any quit ---
new_case brian-dest
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$BRIAN_ID" 100 "$DEST/Contents/Info.plist"
printf 'brian\n' > "$DEST/BRIAN"
before="$(sha_file "$DEST/BRIAN")"
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "brian dest rc=$RC"
grep -q 'nothing changed' "$CASE/out.txt" || fail "brian dest message"
[[ "$(sha_file "$DEST/BRIAN")" == "$before" ]] || fail "brian dest changed"
[[ ! -s "$CASE/osa.log" && ! -s "$CASE/open.log" ]] || fail "brian dest ran a hook"
assert_no_name_kill "brian dest"
assert_canaries "brian dest"
pass "share script refuses a Brian-id destination"

# --- good N+1 installs, health marker removes the backup ---
new_case good
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
export SKYLINE_TEST_HEALTH_PATH="$HOME/Library/Caches/$SHARE_ID/update-health"
export SKYLINE_TEST_HEALTH_BODY=$'build=201\nwrittenAt=9999999999'
run_share --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "good install rc=$RC"; }
grep -q 'Signature OK' "$CASE/out.txt" || fail "good install signature"
[[ -f "$DEST/Contents/Info.plist" ]] || fail "good install missing dest"
[[ ! -f "$DEST/OLD" ]] || fail "good install left the old marker in place"
compgen -G "$CASE/Applications/.Skyline.app.previous.*" >/dev/null && fail "good install kept the backup"
assert_no_name_kill "good install"
assert_canaries "good install"
assert_open_count 1 "good install"
pass "good share install removes the backup after the health marker"

# --- tampered sidecar, missing sidecar, downgrade, equal, mismatch, truncated, ad-hoc, M1 ---
refuse() {
  local name="$1"; shift
  [[ "$RC" != 0 ]] || fail "$name rc=0"
  grep -q 'nothing changed\|Not a readable zip\|Not newer\|REFUSING' "$CASE/out.txt" || { cat "$CASE/out.txt" >&2; fail "$name message"; }
  [[ ! -s "$CASE/osa.log" && ! -s "$CASE/open.log" && ! -s "$CASE/pgrep.log" && ! -s "$CASE/pkill.log" ]] || fail "$name invoked a hook"
  assert_canaries "$name"
  pass "$name"
}

# People with the share copy have no build Mac to go to, and the folder the update came from is no way out of it.
assert_safe_advice() {
  grep -qF "Don't open anything in the folder it came from, including Install Skyline.command." "$CASE/out.txt" \
    || { cat "$CASE/out.txt" >&2; fail "$1 didn't warn about the folder"; }
  grep -qF "Ask Brian to publish Skyline again." "$CASE/out.txt" || fail "$1 didn't say what to do instead"
  if grep -qF "Update Skyline.command" "$CASE/out.txt"; then fail "$1 named the build Mac's updater"; fi
}

new_case bad-sha
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
printf 'deadbeef\n' > "$CASE/zip/Skyline.sha256"
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
refuse "tampered sidecar"
assert_safe_advice "tampered sidecar"

new_case missing-sha
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
rm -f "$CASE/zip/Skyline.sha256"
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
refuse "missing sidecar"

new_case downgrade
make_zip "$SHARE_ID" 150 "$CASE/zip/Skyline.zip"
run_share --expect-build 150 --newer-than 200 "$CASE/zip/Skyline.zip"
refuse "downgrade"

new_case downgrade-by-hand
make_zip "$SHARE_ID" 150 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
run_share "$CASE/zip/Skyline.zip" </dev/null
[[ "$RC" == 3 ]] || { cat "$CASE/out.txt" >&2; fail "downgrade by hand rc=$RC"; }
grep -qF "This Mac has build 200, and this is build 150." "$CASE/out.txt" || fail "downgrade by hand didn't warn"
refuse "downgrade by hand"

new_case equal-build
make_zip "$SHARE_ID" 200 "$CASE/zip/Skyline.zip"
run_share --expect-build 200 --newer-than 200 "$CASE/zip/Skyline.zip"
refuse "equal build"

new_case mismatch
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
run_share --expect-build 999 --newer-than 100 "$CASE/zip/Skyline.zip"
refuse "build mismatch"
assert_safe_advice "build mismatch"

new_case truncated
printf 'not a zip\n' > "$CASE/zip/Skyline.zip"
printf 'abc\n' > "$CASE/zip/Skyline.sha256"
run_share "$CASE/zip/Skyline.zip"
refuse "truncated zip"

new_case adhoc
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
export SKYLINE_TEST_SIGNING_SHA1="0123456789abcdef0123456789abcdef01234567"
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
refuse "ad-hoc leaf"
assert_safe_advice "ad-hoc leaf"

new_case m1-leaf
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
export SKYLINE_TEST_SIGNING_SHA1="$M1"
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
refuse "M1 leaf"
assert_safe_advice "M1 leaf"

# --- Brian's installer rejects a share-id bundle; the share installer rejects a Brian-id bundle ---
new_case cross-brian
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
export SKYLINE_TEST_SIGNING_SHA1="$NEO"
set +e
"$BASH_BIN" "$ROOT/scripts/install-verified.sh" "$CASE/zip/Skyline.zip" >"$CASE/out.txt" 2>&1
RC=$?
set -e
[[ "$RC" != 0 ]] || fail "default installer accepted a share bundle"
pass "default installer rejects a share bundle"

new_case cross-share
make_zip "$BRIAN_ID" 201 "$CASE/zip/Skyline.zip"
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "share installer accepted a Brian bundle"
pass "share installer rejects a Brian bundle"

# --- open failure and missing health roll back; probe failure records a bad build ---
new_case open-fail
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
export SKYLINE_TEST_OPEN_FAIL=1
run_share --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "open fail rc=0"
[[ "$(cat "$DEST/OLD")" == "old" ]] || fail "open fail did not restore"
[[ -f "$HOME/Library/Caches/$SHARE_ID/update-bad-build" ]] || fail "open fail did not record the bad build"
# Three tries for the new copy, then three for the one put back.
assert_open_count 6 "open failure"
pass "open failure rolls back"

new_case no-health
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
unset SKYLINE_TEST_HEALTH_PATH SKYLINE_TEST_HEALTH_BODY || true
run_share --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "missing health rc=0"
[[ "$(cat "$DEST/OLD")" == "old" ]] || fail "missing health did not restore"
assert_open_count 2 "missing health"
pass "missing health marker rolls back"

new_case probe-fail
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
export SKYLINE_START_PROBE="$BASE/bin/probe-fail"
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "probe fail rc=0"
[[ ! -d "$DEST" ]] || fail "probe fail installed"
[[ "$(cat "$HOME/Library/Caches/$SHARE_ID/update-bad-build" 2>/dev/null || true)" == "201" ]] || fail "probe fail bad build"
[[ ! -s "$CASE/open.log" ]] || fail "probe fail opened"
pass "probe failure leaves the destination unchanged"

new_case probe-reopen
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
export SKYLINE_START_PROBE="$BASE/bin/probe-fail"
run_share --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "probe reopen rc=0"
[[ "$(cat "$DEST/OLD")" == "old" ]] || fail "probe reopen replaced the app"
assert_open_count 0 "probe reopen"
assert_no_name_kill "probe reopen"
pass "pre-swap probe failure leaves the destination unopened"

new_case probe-at-quit
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
export SKYLINE_START_PROBE="$BASE/bin/probe-fail"
run_share --no-relaunch --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
[[ "$RC" == 2 ]] || { cat "$CASE/out.txt" >&2; fail "at-quit rc=$RC"; }
grep -q 'unsupported' "$CASE/out.txt" || fail "at-quit message"
[[ "$(cat "$DEST/OLD")" == "old" ]] || fail "at-quit replaced the app"
assert_open_count 0 "at-quit"
[[ ! -s "$CASE/osa.log" && ! -s "$CASE/ps.log" ]] || fail "at-quit quit the app"
pass "--no-relaunch exits 2 before the probe"

new_case brian-process
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
export SKYLINE_TEST_PS_PID=4242
export SKYLINE_TEST_PS_COMM="/Applications/Skyline.app/Contents/MacOS/Skyline"
export SKYLINE_TEST_HEALTH_PATH="$HOME/Library/Caches/$SHARE_ID/update-health"
export SKYLINE_TEST_HEALTH_BODY=$'build=201\nwrittenAt=9999999999'
run_share --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "brian process rc=$RC"; }
grep -q -- 'pid=,comm=' "$CASE/ps.log" || fail "running check did not ask ps for the executable path"
grep -q -- '-ww' "$CASE/ps.log" || fail "running check did not ask ps for a wide executable path"
assert_no_name_kill "brian process"
assert_open_count 1 "brian process"
pass "a Brian Skyline process is not the share app"

new_case short-zip
printf 'short\n' > "$CASE/zip/Skyline.zip"
printf 'abc\n999999\n' > "$CASE/zip/Skyline.sha256"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
export SKYLINE_DOWNLOAD_TIMEOUT=30
start=$(date +%s)
run_share --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
end=$(date +%s)
[[ "$RC" != 0 ]] || fail "short zip rc=0"
grep -q 'expected 999999' "$CASE/out.txt" || { cat "$CASE/out.txt" >&2; fail "short zip message"; }
[[ "$(cat "$DEST/OLD")" == "old" ]] || fail "short zip replaced the app"
assert_open_count 0 "short zip"
[[ $((end - start)) -lt 10 ]] || fail "short zip waited out the download timeout ($((end - start))s)"
pass "short zip is refused before the download timeout"

new_case probe-timeout
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
export SKYLINE_START_PROBE="$BASE/bin/probe-sleep"
export SKYLINE_PROBE_TIMEOUT=1
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "probe timeout rc=0"
[[ ! -d "$DEST" ]] || fail "probe timeout installed"
pass "probe timeout leaves the destination unchanged"

# --- no-relaunch keeps the backup; a running share app aborts ---
new_case no-relaunch
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$DEST/Contents"
write_plist "$SHARE_ID" 200 "$DEST/Contents/Info.plist"
printf 'old\n' > "$DEST/OLD"
run_share --no-relaunch --expect-build 201 --newer-than 200 "$CASE/zip/Skyline.zip"
[[ "$RC" == 2 ]] || { cat "$CASE/out.txt" >&2; fail "no-relaunch rc=$RC"; }
grep -q 'unsupported' "$CASE/out.txt" || fail "no-relaunch message"
[[ "$(cat "$DEST/OLD")" == "old" ]] || fail "no-relaunch replaced the app"
compgen -G "$CASE/Applications/.Skyline.app.previous.*" >/dev/null && fail "no-relaunch created a backup"
[[ ! -s "$CASE/open.log" ]] || fail "no-relaunch opened the app"
pass "--no-relaunch exits 2 and leaves the destination"

new_case relaunched
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
export SKYLINE_TEST_PS_PID=4242
export SKYLINE_TEST_PS_COMM="$DEST/Contents/MacOS/Skyline"
run_share --no-relaunch --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" == 2 ]] || fail "relaunched rc=$RC"
grep -q 'unsupported' "$CASE/out.txt" || fail "relaunched message"
[[ ! -d "$DEST" ]] || fail "relaunched installed"
[[ ! -s "$CASE/open.log" ]] || fail "relaunched opened"
pass "--no-relaunch exits 2 even when a share process is listed"

# --- locks ---
new_case share-lock
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$TMPDIR/skyline-share-install.lock"
echo $$ > "$TMPDIR/skyline-share-install.lock/pid"
export SKYLINE_TEST_HEALTH_PATH="$HOME/Library/Caches/$SHARE_ID/update-health"
export SKYLINE_TEST_HEALTH_BODY=$'build=201\nwrittenAt=9999999999'
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" == 4 ]] || fail "concurrent share rc=$RC"
pass "second share install exits 4"

new_case brian-lock
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
mkdir -p "$TMPDIR/skyline-install.lock"
echo $$ > "$TMPDIR/skyline-install.lock/pid"
export SKYLINE_TEST_HEALTH_PATH="$HOME/Library/Caches/$SHARE_ID/update-health"
export SKYLINE_TEST_HEALTH_BODY=$'build=201\nwrittenAt=9999999999'
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "brian lock blocked share rc=$RC"; }
pass "Brian's lock does not block the share installer"

new_case share-lock-vs-brian
make_zip "$BRIAN_ID" 201 "$CASE/zip/plain.zip"
export SKYLINE_TEST_SIGNING_SHA1="$NEO"
mkdir -p "$TMPDIR/skyline-share-install.lock"
echo $$ > "$TMPDIR/skyline-share-install.lock/pid"
src="$CASE/plain"
rm -rf "$src"
mkdir -p "$src/Skyline.app/Contents/MacOS" "$src/Skyline.app/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS"
write_plist "$BRIAN_ID" 201 "$src/Skyline.app/Contents/Info.plist"
write_plist "${BRIAN_ID}.Widget" 201 "$src/Skyline.app/Contents/PlugIns/SkylineWidget.appex/Contents/Info.plist"
printf 'b\n' > "$src/Skyline.app/Contents/MacOS/Skyline"
printf 'w\n' > "$src/Skyline.app/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget"
python3 - "$src" "$CASE/zip/plain.zip" <<'PY'
import os, sys, zipfile
src, dest = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(dest, "w") as archive:
    for dirpath, _, files in os.walk(src):
        for name in files:
            full = os.path.join(dirpath, name)
            archive.write(full, os.path.relpath(full, src))
PY
if command -v sha256sum >/dev/null; then sha256sum "$CASE/zip/plain.zip" | awk '{print $1}' > "$CASE/zip/plain.sha256"
else shasum -a 256 "$CASE/zip/plain.zip" | awk '{print $1}' > "$CASE/zip/plain.sha256"; fi
export SKYLINE_TEST_HEALTH_PATH="$HOME/Library/Caches/com.briangage.Skyline/update-health"
export SKYLINE_TEST_HEALTH_BODY=$'build=201\nwrittenAt=9999999999'
set +e
"$BASH_BIN" "$ROOT/scripts/install-verified.sh" "$CASE/zip/plain.zip" >"$CASE/out.txt" 2>&1
RC=$?
set -e
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "share lock blocked Brian rc=$RC"; }
pass "share lock does not block Brian's installer"

# --- preflight does not install ---
new_case preflight
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
run_share --preflight --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" == 0 ]] || { cat "$CASE/out.txt" >&2; fail "preflight rc=$RC"; }
grep -q 'Preflight OK' "$CASE/out.txt" || fail "preflight message"
[[ ! -d "$DEST" ]] || fail "preflight installed"
[[ ! -s "$CASE/osa.log" && ! -s "$CASE/open.log" ]] || fail "preflight hooked"
pass "preflight does not install"

# --- stage corruption ---
new_case stage
make_zip "$SHARE_ID" 201 "$CASE/zip/Skyline.zip"
export SKYLINE_TEST_DITTO_FAIL_STAGE=1
run_share --expect-build 201 --newer-than 100 "$CASE/zip/Skyline.zip"
[[ "$RC" != 0 ]] || fail "stage rc=0"
[[ ! -d "$DEST" ]] || fail "stage installed"
pass "corrupted stage refuses"

# --- first-install location ---
# shellcheck source=share-install-dest.sh
source "$ROOT/scripts/share-install-dest.sh"
apps="$BASE/apps"
home="$BASE/first-home"
mkdir -p "$apps" "$home"
dest="$(choose_share_install_dest "$apps" "$home")"
[[ "$dest" == "$apps/Skyline.app" ]] || fail "writable Applications was not chosen ($dest)"
chmod a-w "$apps"
dest="$(choose_share_install_dest "$apps" "$home")"
[[ "$dest" == "$home/Applications/Skyline.app" ]] || fail "unwritable Applications did not fall back ($dest)"
[[ -d "$home/Applications" ]] || fail "fallback did not create ~/Applications"
mkdir -p "$home/Applications/Skyline.app/Contents"
write_plist "$SHARE_ID" 1 "$home/Applications/Skyline.app/Contents/Info.plist"
dest="$(choose_share_install_dest "$apps" "$home")"
[[ "$dest" == "$home/Applications/Skyline.app" ]] || fail "existing share app was not preferred ($dest)"
chmod u+w "$apps"
mkdir -p "$apps/Skyline.app/Contents"
write_plist "$BRIAN_ID" 1 "$apps/Skyline.app/Contents/Info.plist"
dest="$(choose_share_install_dest "$apps" "$home")"
[[ "$dest" == "$home/Applications/Skyline.app" ]] || fail "Brian's app was treated as the share dest ($dest)"
# Writable /Applications, Brian's id already there, and no share app anywhere.
apps2="$BASE/apps-brian-only"
home2="$BASE/home-brian-only"
mkdir -p "$apps2" "$home2"
mkdir -p "$apps2/Skyline.app/Contents"
write_plist "$BRIAN_ID" 1 "$apps2/Skyline.app/Contents/Info.plist"
dest="$(choose_share_install_dest "$apps2" "$home2")"
[[ "$dest" == "$home2/Applications/Skyline.app" ]] || fail "Brian-only Applications was reused ($dest)"
[[ -d "$home2/Applications" ]] || fail "Brian-only fallback did not create ~/Applications"
pass "first-install location"

# --- publish scripts ---
pub="$BASE/pub"
mkdir -p "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline" \
  "$pub/apps/share/Contents" "$pub/apps/brian/Contents" \
  "$pub/releases-parent"
printf 'zip-canary\n' > "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip"
printf 'ver-canary\n' > "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.version"
printf 'sync-canary\n' > "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json"
printf 'accuracy-canary\n' > "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/accuracy.json"
write_plist "$SHARE_ID" 201 "$pub/apps/share/Contents/Info.plist"
write_plist "$BRIAN_ID" 201 "$pub/apps/brian/Contents/Info.plist"
mkdir -p "$pub/apps/share/Contents/MacOS" "$pub/apps/brian/Contents/MacOS"
printf 'x\n' > "$pub/apps/share/Contents/MacOS/Skyline"
printf 'x\n' > "$pub/apps/brian/Contents/MacOS/Skyline"
before_sync="$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")"
before_acc="$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/accuracy.json")"
before_zip="$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip")"
set +e
HOME="$pub/home" "$BASH_BIN" "$ROOT/scripts/publish-icloud.sh" "$pub/apps/share" >"$pub/default.out" 2>&1
rc=$?
set -e
[[ "$rc" != 0 ]] || fail "default publish of a share app succeeded"
[[ "$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip")" == "$before_zip" ]] || fail "default publish wrote the zip"
[[ "$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")" == "$before_sync" ]] || fail "default publish touched sync"
pass "default publish refuses a share-id app"

feed="$pub/Skyline-Releases"
trace="$pub/trace"
rm -f "$trace"
set +e
SKYLINE_PUBLISH_TRACE="$trace" "$BASH_BIN" "$ROOT/scripts/publish-shared-release.sh" "$pub/apps/share" "$feed" >"$pub/share.out" 2>&1
rc=$?
set -e
[[ "$rc" == 0 ]] || { cat "$pub/share.out" >&2; fail "share publish rc=$rc"; }
for name in Skyline.zip Skyline.sha256 "Install Skyline.command" VERSION.txt HOW-TO-INSTALL.txt Skyline.version; do
  [[ -f "$feed/$name" ]] || fail "share publish missing $name"
done
[[ "$(tail -1 "$trace")" == "Skyline.version" ]] || fail "Skyline.version was not last"
grep -qF 'set -- "$@" "$ZIPFILE"' "$feed/Install Skyline.command" || fail "Install Skyline.command drops --allow-downgrade"
zip_bytes="$(wc -c < "$feed/Skyline.zip" | tr -d '[:space:]')"
sha_line2="$(awk 'NR==2 { print $1; exit }' "$feed/Skyline.sha256")"
[[ "$sha_line2" == "$zip_bytes" ]] || fail "sidecar size was $sha_line2, zip is $zip_bytes"
[[ "$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")" == "$before_sync" ]] || fail "share publish touched sibling sync"
[[ "$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/accuracy.json")" == "$before_acc" ]] || fail "share publish touched sibling accuracy"
grep -q 'Privacy & Security' "$feed/HOW-TO-INSTALL.txt" || fail "guide missing macOS 15 wording"
grep -q 'or has disappeared' "$feed/HOW-TO-INSTALL.txt" || fail "guide missing the disappeared sentence"
grep -q '500' "$feed/HOW-TO-INSTALL.txt" || fail "guide missing the radar note"
set +e
"$BASH_BIN" "$ROOT/scripts/publish-shared-release.sh" "$pub/apps/share" "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline" >"$pub/bad-dest.out" 2>&1
rc=$?
set -e
[[ "$rc" != 0 ]] || fail "share publish accepted CloudDocs/Skyline"
[[ "$(sha_file "$pub/home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")" == "$before_sync" ]] || fail "refused publish touched sync"
mkdir -p "$pub/Skyline-Releases-dirty"
# basename must be Skyline-Releases; a sibling named Skyline is the refusal above.
printf 'sync\n' > "$feed/sync.json"
set +e
"$BASH_BIN" "$ROOT/scripts/publish-shared-release.sh" "$pub/apps/brian" "$feed" >"$pub/bad-id.out" 2>&1
rc=$?
set -e
[[ "$rc" != 0 ]] || fail "share publish accepted a Brian id"
# The sync.json we planted must still be there (refused before write) and the canary zip unchanged.
[[ -f "$feed/sync.json" ]] || fail "refused publish removed sync.json"
pass "share publish allow-list and refusals"

# --- build-app.sh flag refusals ---
plist_before="$(sha_file "$ROOT/Resources/Info.plist")"
stub="$BASE/stub.app"
mkdir -p "$stub/Contents/MacOS" "$stub/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS" "$stub/Contents/Resources"
python3 - "$stub" <<'PY'
import os, plistlib, sys
root = sys.argv[1]
with open(os.path.join(root, "Contents/Info.plist"), "wb") as handle:
    plistlib.dump({"CFBundleIdentifier": "com.briangage.Skyline", "CFBundleVersion": "7"}, handle)
with open(os.path.join(root, "Contents/PlugIns/SkylineWidget.appex/Contents/Info.plist"), "wb") as handle:
    plistlib.dump({"CFBundleIdentifier": "com.briangage.Skyline.Widget", "CFBundleVersion": "7"}, handle)
PY
printf '#!/bin/bash\nexit 0\n' > "$stub/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget"
chmod +x "$stub/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget"
printf 'stub\n' > "$stub/Contents/MacOS/Skyline"
printf 'build 7\n' > "$stub/Contents/Resources/VERSION.txt"
cat > "$BASE/bin/security-neo" <<'EOF'
#!/bin/bash
echo "SHA-1 hash: 54F905943CCCFD406F9E8CE0089B192DCA6B7F30"
EOF
cat > "$BASE/bin/security-m1" <<'EOF'
#!/bin/bash
echo "SHA-1 hash: 7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6"
EOF
cat > "$BASE/bin/security-none" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$BASE/bin/pluginkit" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$BASE/bin/ditto-pub" <<'EOF'
#!/bin/bash
out="${@: -1}"
printf 'published-zip\n' > "$out"
EOF
cat > "$BASE/bin/git-clean" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$BASE/bin/security-neo" "$BASE/bin/security-m1" "$BASE/bin/security-none" "$BASE/bin/pluginkit" "$BASE/bin/ditto-pub" "$BASE/bin/git-clean"
set +e
SKYLINE_BUILD_NUMBER=999 SKYLINE_TEST_APP="$stub" SKYLINE_SECURITY="$BASE/bin/security-none" \
  "$BASH_BIN" "$ROOT/build-app.sh" --no-install --no-zip >"$BASE/build-default.out" 2>&1
rc=$?
set -e
[[ "$rc" != 2 ]] || { cat "$BASE/build-default.out" >&2; fail "default --no-install --no-zip refused SKYLINE_BUILD_NUMBER"; }
[[ "$(sha_file "$ROOT/Resources/Info.plist")" == "$plist_before" ]] || fail "default build rewrote Info.plist"
set +e
SKYLINE_BUILD_NUMBER=999 "$BASH_BIN" "$ROOT/build-app.sh" >"$BASE/build-install-num.out" 2>&1
rc=$?
set -e
[[ "$rc" == 2 ]] || fail "default install accepted SKYLINE_BUILD_NUMBER rc=$rc"
set +e
"$BASH_BIN" "$ROOT/build-app.sh" --publish --no-install >"$BASE/build-pub-noinst.out" 2>&1
rc=$?
set -e
[[ "$rc" == 2 ]] || fail "--publish --no-install rc=$rc"
grep -q 'refused for the default build' "$BASE/build-pub-noinst.out" || fail "--publish --no-install message"
set +e
"$BASH_BIN" "$ROOT/build-app.sh" --shared --publish --no-zip >"$BASE/build-combo.out" 2>&1
rc=$?
set -e
[[ "$rc" == 2 ]] || fail "--shared --publish --no-zip rc=$rc"
set +e
SKYLINE_BUILD_NUMBER=5 "$BASH_BIN" "$ROOT/build-app.sh" --shared --publish >"$BASE/build-pub.out" 2>&1
rc=$?
set -e
[[ "$rc" == 2 ]] || fail "--publish with SKYLINE_BUILD_NUMBER rc=$rc"
dirty="$ROOT/skyline-d1-dirty-canary"
printf 'dirty\n' > "$dirty"
set +e
"$BASH_BIN" "$ROOT/build-app.sh" --publish >"$BASE/build-dirty.out" 2>&1
rc=$?
set -e
rm -f "$dirty"
[[ "$rc" == 2 ]] || fail "dirty --publish rc=$rc"
grep -q 'dirty tree' "$BASE/build-dirty.out" || fail "dirty --publish message"

install_home="$BASE/install-home"
mkdir -p "$BASE/install-tmp" "$BASE/publish-tmp" \
  "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline" \
  "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline-Releases"
printf 'zip-canary\n' > "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip"
printf 'rel-canary\n' > "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline-Releases/Skyline.zip"
printf 'sync-canary\n' > "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json"
installed="$BASE/installed/Skyline.app"
openlog="$BASE/install-open.log"
: > "$openlog"
set +e
HOME="$install_home" TMPDIR="$BASE/install-tmp" \
  SKYLINE_TEST_APP="$stub" SKYLINE_SECURITY="$BASE/bin/security-neo" \
  SKYLINE_INSTALL_DEST="$installed" SKYLINE_PLUGINKIT="$BASE/bin/pluginkit" \
  SKYLINE_TEST_OPEN_LOG="$openlog" \
  SKYLINE_TEST_HEALTH_PATH="" SKYLINE_TEST_HEALTH_BODY="" \
  "$BASH_BIN" "$ROOT/build-app.sh" >"$BASE/build-install.out" 2>&1
rc=$?
set -e
[[ "$rc" == 0 ]] || { cat "$BASE/build-install.out" >&2; fail "local install rc=$rc"; }
[[ -f "$installed/Contents/MacOS/Skyline" ]] || fail "local install did not copy the app"
[[ "$(cat "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip")" == "zip-canary" ]] || fail "local install wrote the main feed"
[[ "$(cat "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline-Releases/Skyline.zip")" == "rel-canary" ]] || fail "local install wrote the share feed"
[[ "$(cat "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")" == "sync-canary" ]] || fail "local install touched sync"
grep -q "$installed" "$openlog" || fail "local install did not open the destination"

set +e
HOME="$install_home" SKYLINE_TEST_APP="$stub" SKYLINE_SECURITY="$BASE/bin/security-m1" \
  SKYLINE_INSTALL_DEST="$BASE/m1-installed/Skyline.app" \
  "$BASH_BIN" "$ROOT/build-app.sh" --no-launch >"$BASE/build-m1.out" 2>&1
rc=$?
set -e
[[ "$rc" != 0 ]] || fail "M1-only keychain was accepted"
[[ ! -e "$BASE/m1-installed/Skyline.app" ]] || fail "M1-only keychain installed"
grep -q '7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6' "$BASE/build-m1.out" || fail "M1 refusal omitted the hash"
grep -q '54F905943CCCFD406F9E8CE0089B192DCA6B7F30' "$BASE/build-m1.out" || fail "M1 refusal omitted Neo"

cp "$BASE/bin/ditto-pub" "$BASE/bin/ditto"
pub_dest="$BASE/published/Skyline.app"
set +e
PATH="$BASE/bin:$PATH" HOME="$install_home" TMPDIR="$BASE/publish-tmp" \
  SKYLINE_TEST_APP="$stub" SKYLINE_SECURITY="$BASE/bin/security-neo" \
  SKYLINE_INSTALL_DEST="$pub_dest" SKYLINE_PLUGINKIT="$BASE/bin/pluginkit" \
  SKYLINE_GIT_STATUS_CMD="$BASE/bin/git-clean" \
  SKYLINE_TEST_HEALTH_PATH="" SKYLINE_TEST_HEALTH_BODY="" \
  "$BASH_BIN" "$ROOT/build-app.sh" --publish >"$BASE/build-publish.out" 2>&1
rc=$?
set -e
[[ "$rc" == 0 ]] || { cat "$BASE/build-publish.out" >&2; fail "publish rc=$rc"; }
[[ -f "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip" ]] || fail "publish did not write the zip"
[[ "$(cat "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip")" != "zip-canary" ]] || fail "publish left the canary zip"
[[ -f "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.sha256" ]] || fail "publish did not write the sidecar"
[[ -f "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.version" ]] || fail "publish did not write Skyline.version"
[[ "$(cat "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")" == "sync-canary" ]] || fail "publish touched sync"
[[ "$(cat "$install_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline-Releases/Skyline.zip")" == "rel-canary" ]] || fail "publish wrote the share feed"

# publish-after-failed-install: a held skyline-install.lock fails the local install.
# The default --publish must not have written the feed.
fail_home="$BASE/fail-publish-home"
fail_feed="$fail_home/Library/Mobile Documents/com~apple~CloudDocs/Skyline"
mkdir -p "$fail_feed" "$BASE/fail-publish-tmp/skyline-install.lock"
echo $$ > "$BASE/fail-publish-tmp/skyline-install.lock/pid"
printf 'zip-canary\n' > "$fail_feed/Skyline.zip"
printf 'sha-canary\n' > "$fail_feed/Skyline.sha256"
printf 'latest-canary\n' > "$fail_feed/latest.json"
feed_snap() {
  local dir="$1" name
  find "$dir" -type f | sort | while IFS= read -r name; do
    sha_file "$name"
    printf ' %s\n' "${name#"$dir"/}"
  done
}
before_feed="$(feed_snap "$fail_feed")"
set +e
PATH="$BASE/bin:$PATH" HOME="$fail_home" TMPDIR="$BASE/fail-publish-tmp" \
  SKYLINE_TEST_APP="$stub" SKYLINE_SECURITY="$BASE/bin/security-neo" \
  SKYLINE_INSTALL_DEST="$BASE/fail-installed/Skyline.app" SKYLINE_PLUGINKIT="$BASE/bin/pluginkit" \
  SKYLINE_GIT_STATUS_CMD="$BASE/bin/git-clean" \
  SKYLINE_TEST_HEALTH_PATH="" SKYLINE_TEST_HEALTH_BODY="" \
  "$BASH_BIN" "$ROOT/build-app.sh" --publish >"$BASE/build-publish-fail.out" 2>&1
rc=$?
set -e
[[ "$rc" != 0 ]] || { cat "$BASE/build-publish-fail.out" >&2; fail "publish-after-failed-install rc=0"; }
after_feed="$(feed_snap "$fail_feed")"
[[ "$before_feed" == "$after_feed" ]] || { echo "$before_feed"; echo "$after_feed"; fail "publish-after-failed-install changed the feed"; }
[[ ! -e "$BASE/fail-installed/Skyline.app" ]] || fail "publish-after-failed-install installed"
pass "publish-after-failed-install"

# The local install holds skyline-install.lock until a gate file appears. A second installer exits 4.
# Quit during that install signals only the destination executable.
gate="$BASE/install.gate"
mkdir -p "$BASE/gate-tmp"
sleep 60 &
gate_other=$!
sleep 60 &
gate_mine=$!
printf '%s /Applications/OtherSkyline.app/Contents/MacOS/Skyline\n%s %s\n' \
  "$gate_other" "$gate_mine" "$BASE/gated/Skyline.app/Contents/MacOS/Skyline" > "$BASE/gate-ps.txt"
cat > "$BASE/bin/ps-gate" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${SKYLINE_TEST_PS_LOG:-/tmp/skyline-gate-ps.log}"
cat "${SKYLINE_TEST_PS_FILE:?}"
EOF
chmod +x "$BASE/bin/ps-gate"
: > "$BASE/gate-ps.log"
HOME="$install_home" TMPDIR="$BASE/gate-tmp" \
  SKYLINE_TEST_APP="$stub" SKYLINE_SECURITY="$BASE/bin/security-neo" \
  SKYLINE_INSTALL_DEST="$BASE/gated/Skyline.app" SKYLINE_PLUGINKIT="$BASE/bin/pluginkit" \
  SKYLINE_TEST_INSTALL_GATE="$gate" SKYLINE_PS="$BASE/bin/ps-gate" \
  SKYLINE_TEST_PS_FILE="$BASE/gate-ps.txt" SKYLINE_TEST_PS_LOG="$BASE/gate-ps.log" \
  SKYLINE_TEST_HEALTH_PATH="" SKYLINE_TEST_HEALTH_BODY="" \
  "$BASH_BIN" "$ROOT/build-app.sh" --no-launch >"$BASE/build-gate.out" 2>&1 &
gate_build=$!
i=0
while [[ ! -d "$BASE/gate-tmp/skyline-install.lock" ]]; do
  i=$((i + 1))
  if (( i > 200 )); then
    kill -TERM "$gate_build" 2>/dev/null || true
    wait "$gate_build" 2>/dev/null || true
    cat "$BASE/build-gate.out" >&2 || true
    fail "install never took the lock"
  fi
  sleep 0.05
done
set +e
TMPDIR="$BASE/gate-tmp" SKYLINE_INSTALL_DEST="$BASE/second-dest/Skyline.app" \
  "$BASH_BIN" "$ROOT/scripts/install-verified.sh" "$BASE/missing.zip" >"$BASE/gate-second.out" 2>&1
second_rc=$?
set -e
[[ "$second_rc" == 4 ]] || { cat "$BASE/gate-second.out" >&2; fail "second install rc=$second_rc"; }
: > "$gate"
set +e
wait "$gate_build"
gate_rc=$?
set -e
[[ "$gate_rc" == 0 ]] || { cat "$BASE/build-gate.out" >&2; fail "gated install rc=$gate_rc"; }
kill -0 "$gate_other" 2>/dev/null || fail "gated install killed a different path"
if kill -0 "$gate_mine" 2>/dev/null; then
  kill -TERM "$gate_mine" 2>/dev/null || true
  fail "gated install left the destination executable running"
fi
kill -TERM "$gate_other" 2>/dev/null || true
grep -q -- '-ww' "$BASE/gate-ps.log" || fail "gated install did not ask ps for a wide path"

echo '#!/bin/bash' > "$BASE/bin/lipo"
echo 'echo arm64' >> "$BASE/bin/lipo"
chmod +x "$BASE/bin/lipo"
printf 'binary\n' > "$BASE/fake-bin"
set +e
SKYLINE_LIPO="$BASE/bin/lipo" "$BASH_BIN" "$ROOT/build-app.sh" --check-universal "$BASE/fake-bin" >"$BASE/lipo.out" 2>&1
rc=$?
set -e
[[ "$rc" != 0 ]] || fail "native-only lipo was accepted"
echo '#!/bin/bash' > "$BASE/bin/lipo"
echo 'echo "arm64 x86_64"' >> "$BASE/bin/lipo"
chmod +x "$BASE/bin/lipo"
SKYLINE_LIPO="$BASE/bin/lipo" "$BASH_BIN" "$ROOT/build-app.sh" --check-universal "$BASE/fake-bin" >/dev/null
set +e
"$BASH_BIN" "$ROOT/build-app.sh" --print-shared-signing-identity "$M1" >"$BASE/m1.out" 2>&1
rc=$?
set -e
[[ "$rc" != 0 ]] || fail "M1 leaf was accepted for the share"
got="$("$BASH_BIN" "$ROOT/build-app.sh" --print-shared-signing-identity "$NEO" "$M1")"
[[ "$got" == "$NEO" ]] || fail "shared identity was $got"
count="$("$BASH_BIN" "$ROOT/build-app.sh" --print-build-number)"
[[ "$count" =~ ^[0-9]+$ ]] || fail "print-build-number was $count"
got="$(SKYLINE_BUILD_NUMBER=4321 "$BASH_BIN" "$ROOT/build-app.sh" --shared --print-build-number)"
[[ "$got" == "4321" ]] || fail "shared build number was $got"
pass "build-script refusals"

"$BASH_BIN" "$ROOT/scripts/check-share-gating.sh"
pass "gating"

echo "SHARE PASS"
