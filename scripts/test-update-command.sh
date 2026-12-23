#!/bin/bash
# Shell tests for "Update Skyline.command". Runs on macOS (/bin/bash 3.2) and Linux.
# Git and publish-icloud.sh are the real ones, in a throwaway repository and home folder. build-app.sh, defaults and
# ditto are stand-ins, so nothing is built and nobody's settings are read.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASH_BIN="${SKYLINE_TEST_BASH:-/bin/bash}"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/skyline-update-tests.XXXXXX")"
trap 'rm -rf "$BASE"' EXIT
CASE=""

fail() {
  echo "FAIL: $*" >&2
  if [[ -f "$CASE/out.txt" ]]; then cat "$CASE/out.txt" >&2; fi
  exit 1
}
pass() { echo "PASS: $*"; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid

# --- stand-ins ---
FAKE="$BASE/fake"
mkdir -p "$FAKE"

cat > "$FAKE/plist.py" <<'EOF'
import json, os, plistlib, sys
action, path = sys.argv[1], sys.argv[2]
if action == "app":
    os.makedirs(os.path.dirname(path), exist_ok=True)
    value = {"CFBundleIdentifier": "com.briangage.Skyline", "CFBundleVersion": sys.argv[3]}
elif action == "cities":
    cities = [{"name": "City %d" % i, "coordinate": {"latitude": i, "longitude": i}} for i in range(int(sys.argv[3]))]
    value = {"savedLocations.v1": json.dumps(cities).encode()} if cities else {}
else:
    with open(path, "rb") as handle:
        value = plistlib.load(handle)[sys.argv[3]]
    print(value.decode() if isinstance(value, bytes) else value)
    sys.exit(0)
with open(path, "wb") as handle:
    plistlib.dump(value, handle)
EOF

cat > "$FAKE/plistbuddy" <<'EOF'
#!/bin/bash
exec python3 "$(dirname "$0")/plist.py" print "$3" "${2#Print :}"
EOF

cat > "$FAKE/defaults" <<'EOF'
#!/bin/bash
echo "defaults $1" >> "$SKYLINE_TEST_STEPS"
[[ "$1" == export && "$2" == com.briangage.Skyline ]] || exit 1
cp "$SKYLINE_TEST_PREFS" "$3"
EOF

cat > "$FAKE/ditto" <<'EOF'
#!/bin/bash
zip="${!#}"
echo "zip $(basename "$zip")" >> "$SKYLINE_TEST_STEPS"
echo zipped > "$zip"
EOF

chmod +x "$FAKE/plistbuddy" "$FAKE/defaults" "$FAKE/ditto"
export SKYLINE_PLISTBUDDY="$FAKE/plistbuddy"
export PATH="$FAKE:$PATH"

# --- a repository with three commits, so main is build 3 ---
SEED="$BASE/seed"
mkdir -p "$SEED/scripts"
cp "$ROOT/Update Skyline.command" "$SEED/"
for f in publish-icloud.sh install-verified.sh install-command-header.sh install-command-footer.sh; do
  cp "$ROOT/scripts/$f" "$SEED/scripts/"
done
echo "build/" > "$SEED/.gitignore"
cat > "$SEED/build-app.sh" <<'EOF'
#!/bin/bash
# Stand-in: installs this commit's build and opens it. SKYLINE_TEST_KEEPS is how many cities the new version still has,
# and SKYLINE_TEST_OPENS=no is one that never says it's running.
set -euo pipefail
cd "$(dirname "$0")"
echo "build-app.sh${*:+ $*}" >> "$SKYLINE_TEST_STEPS"
build="$(git rev-list --count HEAD)"
python3 "$SKYLINE_TEST_FAKE/plist.py" app build/Skyline.app/Contents/Info.plist "$build"
python3 "$SKYLINE_TEST_FAKE/plist.py" app "$SKYLINE_INSTALL_DEST/Contents/Info.plist" "$build"
if [[ -n "${SKYLINE_TEST_KEEPS:-}" ]]; then
  python3 "$SKYLINE_TEST_FAKE/plist.py" cities "$SKYLINE_TEST_PREFS" "$SKYLINE_TEST_KEEPS"
fi
# The old copy can leave a file for this same build, and that one says nothing about the new copy.
marker="$HOME/Library/Caches/com.briangage.Skyline/update-health"
mkdir -p "$(dirname "$marker")"
printf 'build=%s\nwrittenAt=1.0\n' "$build" > "$marker"
if [[ "${SKYLINE_TEST_OPENS:-yes}" == yes ]]; then
  (
    for _ in $(seq 1 100); do
      [[ -e "$marker" ]] || break
      sleep 0.1
    done
    printf 'build=%s\nwrittenAt=2.0\n' "$build" > "$marker"
  ) </dev/null >/dev/null 2>&1 &
fi
EOF
chmod +x "$SEED/build-app.sh"
git -C "$SEED" init --quiet
git -C "$SEED" checkout --quiet -b main
git -C "$SEED" add .
for n in 1 2 3; do git -C "$SEED" commit --quiet --allow-empty -m "Build $n"; done

# A Mac with the given build installed and 16 cities. Its copy of the repository is one commit behind.
new_case() {
  CASE="$BASE/$1"
  export HOME="$CASE/home"
  REPO="$CASE/Skyline"
  FEED="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Skyline"
  mkdir -p "$(dirname "$FEED")"
  git clone --quiet "$SEED" "$REPO"
  git -C "$REPO" reset --quiet --hard HEAD~1
  export SKYLINE_INSTALL_DEST="$CASE/Applications/Skyline.app"
  export SKYLINE_TEST_FAKE="$FAKE" SKYLINE_TEST_STEPS="$CASE/steps.txt" SKYLINE_TEST_PREFS="$CASE/prefs.plist"
  export SKYLINE_UPDATE_WAIT=20
  unset SKYLINE_TEST_KEEPS SKYLINE_TEST_OPENS
  : > "$SKYLINE_TEST_STEPS"
  python3 "$FAKE/plist.py" app "$SKYLINE_INSTALL_DEST/Contents/Info.plist" "$2"
  python3 "$FAKE/plist.py" cities "$SKYLINE_TEST_PREFS" 16
}

# The first argument is the answers to type, such as "y n". Empty means there's no terminal to ask in.
run_update() {
  local answers="$1"
  shift
  set +e
  if [[ -n "$answers" ]]; then
    "$ROOT/scripts/type-answers.py" "$answers" "$BASH_BIN" "$REPO/Update Skyline.command" "$@" >"$CASE/out.txt" 2>&1
  else
    "$BASH_BIN" "$REPO/Update Skyline.command" "$@" </dev/null >"$CASE/out.txt" 2>&1
  fi
  RC=$?
  set -e
}

says() { grep -qF -- "$1" "$CASE/out.txt" || fail "$(basename "$CASE"): missing \"$1\""; }
never_says() { if grep -qF -- "$1" "$CASE/out.txt"; then fail "$(basename "$CASE"): shouldn't say \"$1\""; fi; }
assert_rc() { [[ "$RC" == "$1" ]] || fail "$(basename "$CASE"): exit $RC, expected $1"; }
assert_not_sent() { [[ ! -e "$FEED" ]] || fail "$(basename "$CASE"): it went to the other Macs"; }
assert_not_built() {
  if grep -q build-app.sh "$SKYLINE_TEST_STEPS"; then fail "$(basename "$CASE"): it built"; fi
  assert_not_sent
}
installed_build() { "$SKYLINE_PLISTBUDDY" -c "Print :CFBundleVersion" "$SKYLINE_INSTALL_DEST/Contents/Info.plist"; }

# --- the cities are counted again before anything is published ---
new_case sent 1
run_update y
assert_rc 0
says "All 16 of your cities are there."
says "They update themselves once iCloud Drive brings them the new version."
[[ "$(cat "$FEED/Skyline.version")" == 3 ]] || fail "sent: the feed isn't build 3"
[[ "$(installed_build)" == 3 ]] || fail "sent: build 3 isn't installed"
cat > "$CASE/expected.txt" <<'EOF'
defaults export
zip Skyline-build-1.zip
build-app.sh
defaults export
zip .Skyline.zip.tmp
EOF
cmp -s "$CASE/expected.txt" "$SKYLINE_TEST_STEPS" || { cat "$SKYLINE_TEST_STEPS" >&2; fail "sent: wrong order of steps"; }
pass "the new version is checked here before it goes to the other Macs"

new_case lost 1
export SKYLINE_TEST_KEEPS=15
run_update y
assert_rc 1
says "CHECK THIS: you had 16 cities and now there are 15. Your old settings are in $HOME/SkylinePrefsBackup/"
says "This version wasn't sent to your other Macs."
never_says "It stopped before it finished"
assert_not_sent
pass "a missing city stops it before publishing"

new_case silent 3
export SKYLINE_TEST_OPENS=no SKYLINE_UPDATE_WAIT=2
run_update y
assert_rc 1
says "CHECK THIS: Skyline didn't say it was running."
says "This version wasn't sent to your other Macs."
assert_not_sent
pass "a new version that never says it's running isn't published"

# --- what stops it before the build ---
new_case no-cities 1
python3 "$FAKE/plist.py" cities "$SKYLINE_TEST_PREFS" 0
run_update y
assert_rc 1
says "No saved cities were found on this Mac"
assert_not_built
pass "with no cities to check against, nothing is built or published"

new_case changed 1
echo "not on GitHub" > "$REPO/extra.txt"
run_update y
assert_rc 1
says "so it can't go to your other Macs:"
says "extra.txt"
assert_not_built
pass "changes that aren't on GitHub aren't published"

# --- this Mac only ---
new_case only-here 1
run_update n
assert_rc 0
says "All 16 of your cities are there."
never_says "other Macs."
[[ "$(installed_build)" == 3 ]] || fail "only-here: build 3 isn't installed"
assert_not_sent
pass "answering n updates this Mac and publishes nothing"

new_case only-here-lost 1
export SKYLINE_TEST_KEEPS=0
run_update n
assert_rc 1
says "CHECK THIS: you had 16 cities and now there are 0."
assert_not_sent
pass "missing cities are reported when only this Mac is updated"

new_case current 3
run_update n
assert_rc 0
says "You already have the newest version, build 3."
assert_not_built
pass "the newest version isn't built again"

# --- this Mac has a newer build than GitHub ---
warning="WARNING: this Mac has build 9, and the newest on GitHub is build 3."
new_case newer-unasked 9
run_update ""
assert_rc 1
says "$warning"
says "run this again with --allow-downgrade"
says "Kept build 9. Nothing changed."
assert_not_built
pass "a newer build is kept when there's nobody to ask"

new_case newer-no 9
run_update "y n"
assert_rc 1
says "$warning"
says "Kept build 9. Nothing changed."
assert_not_built
pass "a newer build is kept when the answer is n"

new_case newer-yes 9
run_update "n y"
assert_rc 0
says "$warning"
[[ "$(installed_build)" == 3 ]] || fail "newer-yes: build 3 isn't installed"
pass "a newer build is replaced when the answer is y"

new_case newer-allowed 9
run_update "" --allow-downgrade
assert_rc 0
says "$warning"
[[ "$(installed_build)" == 3 ]] || fail "newer-allowed: build 3 isn't installed"
pass "--allow-downgrade replaces a newer build without asking"

echo "UPDATE COMMAND PASS"
