#!/bin/bash
# Checks this checkout of Skyline on a real Mac before a publish: the radar loop's CPU and memory, launching,
# the menu bar dropdown, and Apple's on-device model reading unusual Ask Skyline questions.
#
#   ./scripts/mac-check/check.sh
#
# It backs up the installed Skyline's settings first. Then it builds a separate test app in ~/SkylineTest/check,
# with its own settings and three test cities. It doesn't touch /Applications or the installed app's settings,
# and it publishes nothing. Written for the bash 3.2 that macOS ships.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
W="$HOME/SkylineTest/check"
LOGS="$W/logs"
APP="$W/Skyline Check.app"
BIN="$APP/Contents/MacOS/Skyline"
TOOL="$W/measure"
RESULTS="$W/results-$(date +%Y%m%d-%H%M%S).txt"
REAL=com.briangage.Skyline
ID=com.briangage.Skyline.citest       # no real Skyline has this ID, so -SkylineSyncFile gives it settings of its own
SUITE=com.briangage.Skyline.synctest  # those settings
MIAMI="25.7617,-80.1918"
MEMORY_LIMIT=200                      # MB the playing loop may add (paused fetches 1 scan instead of 13, so playing adds 12 scans + painted frames)
P=""

say() { printf '%s\n' "$*" | tee -a "$RESULTS"; }
row() { printf '%-5s %-27s %s\n' "$1" "$2" "$3" | tee -a "$RESULTS"; }
open_copies() { # every running app whose program is called Skyline, by its full path
  ps -ww -axo pid=,comm= | sed 's/^ *//' | grep '/Contents/MacOS/Skyline$'
}
stop() { # the test app, and only the test app
  [ -n "$P" ] || return 0
  kill "$P" 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$P" 2>/dev/null || break; sleep 0.5; done
  P=""
}
start() { # log, then the app's options. Opened the way Finder does it, so its window comes to the front.
  local log=$1
  shift
  rm -f "$log" "$log.err"
  open -n "$APP" --stdout "$log" --stderr "$log.err" --args -SkylineSyncFile "$W/cities.json" -SkylineAutoUpdate NO ${1+"$@"} || return 1
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    P="$(open_copies | awk -v bin="$BIN" '{pid = $1; sub(/^[0-9]+ +/, ""); if ($0 == bin) {print pid; exit}}')"
    [ -n "$P" ] && return 0
    sleep 0.5
  done
  return 1
}
saved_cities() { /usr/libexec/PlistBuddy -c "Print :savedLocations.v1" "$1" 2>/dev/null; }

[ "$(uname)" = Darwin ] || { echo "This only runs on a Mac."; exit 2; }
if open_copies | grep -q .; then
  echo "Skyline is open:"
  open_copies | sed 's/^[0-9]*/ /'
  echo "Quit it first (click its menu bar icon, then Quit Skyline), then run this again."
  exit 2
fi
mkdir -p "$LOGS" "$HOME/SkylinePrefsBackup"
trap 'stop; [ -n "${AWAKE:-}" ] && kill "$AWAKE" 2>/dev/null' EXIT
trap 'exit 130' INT TERM

say "Skyline check, $(date '+%Y-%m-%d %H:%M')"
say "$(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion), code $(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null)$(pmset -g 2>/dev/null | awk '/lowpowermode/ && $2 == 1 {print ", LOW POWER MODE IS ON, so the CPU numbers are not typical"}')"
say ""

# 1. The installed app's settings, before anything runs.
BACKUP="$HOME/SkylinePrefsBackup/$(date +%Y%m%d-%H%M%S)"
if ! defaults export "$REAL" "$BACKUP" 2>"$LOGS/backup.err"; then
  row FAIL "Settings backup" "$(tail -1 "$LOGS/backup.err"). Nothing was run."
  exit 1
fi
row OK "Settings backup" "$BACKUP"
BEFORE="$(saved_cities "$BACKUP" | shasum)"

# 2. The test app.
echo "      Building the test app. The first time takes a few minutes."
cd "$ROOT" || exit 1
FLAGS=(-c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY)
if ! swift build "${FLAGS[@]}" >"$LOGS/build.log" 2>&1 || ! swiftc -O "$HERE/measure.swift" -o "$TOOL" >"$LOGS/measure.log" 2>&1; then
  grep -hsE 'error' "$LOGS/build.log" "$LOGS/measure.log" | head -15
  row FAIL "Test build" "see $LOGS/build.log"
  exit 1
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build "${FLAGS[@]}" --show-bin-path)/Skyline" "$BIN"
cp Resources/Info.plist "$APP/Contents/Info.plist"
for pair in "CFBundleIdentifier $ID" "CFBundleName Skyline Check" "CFBundleDisplayName Skyline Check"; do
  /usr/libexec/PlistBuddy -c "Set :$pair" "$APP/Contents/Info.plist"
done
printf 'APPL????' > "$APP/Contents/PkgInfo"
if ! codesign --force --sign - "$APP" 2>"$LOGS/codesign.log"; then
  row FAIL "Test build" "$(tail -1 "$LOGS/codesign.log")"
  exit 1
fi
cp "$HERE/cities.json" "$W/cities.json"

# The Ask Skyline check is a small program of its own, built around the app's code for Apple's model.
ASK="$W/ask"
ASK_BIN=""
rm -f "$LOGS/ask.txt"
mkdir -p "$ASK/Sources/AskCheck"
cp "$HERE/AskCheck.swift" "$ASK/Sources/AskCheck/main.swift"
cp "$ROOT/Sources/Skyline/Assistant/OnDeviceForecastAssistant.swift" "$ASK/Sources/AskCheck/"
cat > "$ASK/Package.swift" <<PACKAGE
// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "AskCheck", platforms: [.macOS("26.0")], dependencies: [.package(path: "$ROOT")], targets: [
    .executableTarget(name: "AskCheck", dependencies: [.product(name: "SkylineCore", package: "$(basename "$ROOT")")],
                      swiftSettings: [.swiftLanguageMode(.v5)])])
PACKAGE
if swift build --package-path "$ASK" >"$LOGS/ask-build.log" 2>&1; then
  ASK_BIN="$(swift build --package-path "$ASK" --show-bin-path)/AskCheck"
else
  grep -h error "$LOGS/ask-build.log" | head -5
  row FAIL "Apple's model" "the check didn't build, see $LOGS/ask-build.log"
fi
row OK "Test build" "$APP"

echo "      A test window opens and closes several times over about five minutes."
echo "      Please leave it in front and don't use the Mac until the results are in."
caffeinate -dimsu -w $$ & AWAKE=$!
# The first run brings in the test cities. Later runs start on Miami.
start "$LOGS/first.log" && sleep 14
stop
defaults write "$SUITE" selectedLocationID "$MIAMI"

# 3. The radar loop.
frames() { # what the app logged about each radar picture it showed since $1
  /usr/bin/log show --start "$1" --info --predicate "process == \"Skyline\" AND eventMessage CONTAINS \"radar level2\"" --style compact 2>/dev/null \
    | grep -o 'px=[0-9x]* .*cached=[a-z]*'
}
size() { grep -o 'px=[0-9x]*' "$1" | sort | uniq -c | sort -rn | awk 'NR == 1 {sub("px=", "", $2); print $2}'; }

began="$(date '+%Y-%m-%d %H:%M:%S')"
still=""
if start "$LOGS/still.log" -SkylineOpenRadar YES -SkylineWindowSize 1360x860; then
  sleep 42
  still="$("$TOOL" sample "$P" 3)"
fi
stop
frames "$began" > "$LOGS/still-frames.txt"

loop() { # speed, then build 225's average and peak on the MacBook Neo
  local log="$LOGS/loop-$1x.log" shown="$LOGS/loop-$1x-frames.txt" began out count fresh
  if ! start "$log" -SkylineOpenRadar YES -SkylinePlayRadar YES -radarPlaybackSpeed "$1" -SkylineWindowSize 1360x860; then
    row FAIL "Radar loop at $1x" "the test app didn't start"
    return
  fi
  for _ in $(seq 1 55); do grep -qE 'progress=(0\.9[89]|1\.0)' "$log" 2>/dev/null && break; sleep 1; done
  sleep 25 # the site scans finish decoding and the loop plays through at least twice
  began="$(date '+%Y-%m-%d %H:%M:%S')"
  out="$("$TOOL" sample "$P" 30)"
  frames "$began" > "$shown"
  stop
  count="$(grep -c . "$shown")"
  fresh="$(grep -c 'cached=miss' "$shown")"
  if [ "$out" = gone ] || [ -z "$out" ]; then
    row FAIL "Radar loop at $1x" "the test app closed early, see $log.err"
  elif [ "$count" -lt 15 ]; then # a covered window pauses the loop, and that would look like a very good number
    row "?" "Radar loop at $1x" "not measured: only $count radar pictures in 30 seconds. Was the test window covered? (CPU read ${out%% *}%)"
  else
    # shellcheck disable=SC2086
    set -- "$@" $out
    row "$(awk -v a="$4" -v b="$2" 'BEGIN {print (a <= b) ? "PASS" : "FAIL"}')" "Radar loop at $1x" "$4% CPU on average, $5% at most (build 225: $2% and $3%)"
    row "$([ "$fresh" -eq 0 ] && echo PASS || echo NOTE)" "Pictures reused at $1x" "$((count - fresh)) of $count, $(size "$shown") pixels"
    [ "$1" = 1 ] && PLAYING="$out"
  fi
}
PLAYING=""
loop 1 34 62
loop 4 86 111
row "$([ -s "$LOGS/still-frames.txt" ] && echo OK || echo "?")" "Picture when paused" "$(size "$LOGS/still-frames.txt") pixels"
if [ -n "$PLAYING" ] && [ -n "$still" ] && [ "$still" != gone ]; then
  # shellcheck disable=SC2086
  set -- $still $PLAYING
  row "$(awk -v a="$3" -v b="$7" -v m="$MEMORY_LIMIT" 'BEGIN {print (b - a < m) ? "PASS" : "FAIL"}')" "Memory the loop adds" \
    "$(($7 - $3)) MB (radar open and still $3 MB, playing $7 MB, limit $MEMORY_LIMIT MB more)"
fi

# 4. Launching, and the menu bar icon with its dropdown. The app's own test opens it, closes it and quits.
for n in 1 2; do
  log="$LOGS/launch-$n.log"
  shown=none
  start "$log" -SkylineHotkeyTest YES && shown="$("$TOOL" window "$P" 10)"
  for _ in $(seq 1 30); do grep -qE 'hotkey-test\] (PASS|FAIL)' "$log" 2>/dev/null && break; sleep 0.5; done
  if [ "$shown" != none ] && [ "$shown" != gone ] && grep -q 'hotkey-test\] PASS' "$log"; then
    row PASS "Launch $n of 2" "window up, one menu bar icon, dropdown opens and closes"
  else
    row FAIL "Launch $n of 2" "window: $shown. $(grep -h 'registered=' "$log" 2>/dev/null | cut -c1-150)"
  fi
  sleep 2
  stop
done
# Opened before macOS has placed the icon, which is the hardest moment for it.
panel=none
start "$LOGS/dropdown.log" -SkylineShowDropdown 0.6 && panel="$("$TOOL" panel "$P" 14)"
stop
# shellcheck disable=SC2086
set -- $panel
if [ $# -eq 4 ]; then # a menu bar is about 24 to 40 points tall, and the dropdown hangs 4 below it
  # Before the icon is in place, the dropdown waits at the top right, which can be a point lower.
  row "$([ $(($2 - $1)) -le 2 ] && [ "$2" -le 60 ] && echo PASS || echo FAIL)" "Dropdown stays put" \
    "$1 to $2 points below the top of the screen, while its height went from $3 to $4"
elif [ "$panel" = off ]; then
  row FAIL "Dropdown stays put" "it opened off the screen"
else
  row FAIL "Dropdown stays put" "it never showed"
fi

# 5. Apple's on-device model, through the app's own code.
if [ -n "$ASK_BIN" ]; then
  "$ASK_BIN" "$ROOT/Tests/SkylineCoreTests/Fixtures/danger_questions.txt" >"$LOGS/ask.txt" 2>&1
  # shellcheck disable=SC2046
  set -- $(grep '^DANGER' "$LOGS/ask.txt" | tail -1)
  if [ -n "${5:-}" ]; then
    row "$([ "$3" -eq 0 ] && [ $((10 * $5)) -le $((2 * $4)) ] && echo PASS || echo FAIL)" "Dangerous questions" "$3 of $2 got a go-ahead, $5 of $4 ordinary ones were held back"
  fi
  # shellcheck disable=SC2046
  set -- $(grep '^RESULT' "$LOGS/ask.txt" | tail -1)
  case "${2:-}" in
    on) row "$([ "$5" -eq 0 ] && [ $((10 * $3)) -ge $((8 * $4)) ] && echo PASS || echo FAIL)" "Apple's model" \
          "read $3 of $4 unusual questions as expected, $5 failed. First took $6 s, slowest $7 s (limit 8 s)" ;;
    off) row "?" "Apple's model" "$(sed -n 's/^RESULT off //p' "$LOGS/ask.txt")" ;;
    *) row FAIL "Apple's model" "the check stopped early, see $LOGS/ask.txt" ;;
  esac
fi

# 6. The installed app's settings, afterwards.
defaults export "$REAL" "$W/after.plist" 2>/dev/null
if [ "$(saved_cities "$W/after.plist" | shasum)" = "$BEFORE" ]; then
  row PASS "Installed app's cities" "unchanged ($(saved_cities "$BACKUP" | grep -o '"coordinate"' | grep -c .) saved)"
else
  row FAIL "Installed app's cities" "changed during the check. The backup is $BACKUP"
fi
rm -f "$W/after.plist"

if grep -q '^Q: ' "$LOGS/ask.txt" 2>/dev/null; then
  say ""
  say "What Ask Skyline said, on a made-up forecast (rain Wednesday and Thursday, snow early Friday, then a cold, dry weekend):"
  grep -vE '^(RESULT|DANGER)' "$LOGS/ask.txt" | tee -a "$RESULTS"
fi
start "$LOGS/by-hand.log"
P="" # stays open for you
cat <<DONE

Three things to try by hand. The test app is open now, and it's called Skyline Check.
  1. Click its menu bar icon: the dropdown opens. Click the icon again: it closes.
  2. Click the main window, then the icon: the dropdown opens again.
  3. Ask it a few odd questions of your own.
Quit it when you're done. The results are in $RESULTS
DONE
! grep -q '^FAIL' "$RESULTS"
