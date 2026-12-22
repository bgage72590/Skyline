#!/bin/bash
# launch.sh <variant>: does the window open on every launch, does a login launch stay up, do the app's
# own menu-bar checks pass, and does the dropdown stay under the menu bar.
set -u
. ci/ci-maccheck/lib.sh
V=$1; APP=$(app "$V"); BIN=$(bin "$V")
setup
pid() { pgrep -f "$BIN" | head -1; }
stop() {
  perl -e 'alarm 5; exec @ARGV' osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1
  sleep 2; local p; p=$(pid); [ -n "$p" ] && { kill "$p" 2>/dev/null; sleep 1; }
}
main_window() { "$TOOL" windows "$1" | grep -c 'layer=0 onscreen=true x=.* w=\(8[6-9][0-9]\|9[0-9][0-9]\|[1-9][0-9][0-9][0-9]\) '; }
start() { local log=$1; shift; open -n "$APP" --stdout "$log" --stderr "$log.err" --args -SkylineAutoUpdate NO "$@"; }

echo "== 1. four ordinary launches in a row"
for n in 1 2 3 4; do
  start "$O/$V-launch$n.log"; sleep 9; p=$(pid)
  echo "LAUNCH $V #$n running=$([ -n "$p" ] && echo yes || echo NO) main_window=$(main_window "${p:-0}") $(grep -hE '^\[open\]' "$O/$V-launch$n.log" | tr '\n' ' ')"
  "$TOOL" windows "${p:-0}"
  defaults read $ID 2>/dev/null | grep -i 'NSStatusItem' | sed 's/^/  saved /'
  [ $n = 1 ] && shot "$p" "$V-first-launch" 1300
  stop
done

echo "== 2. login launch: no window, stays running, then opens from the Dock or Finder"
start "$O/$V-login.log" -SkylineLaunchKind login; sleep 15; p=$(pid)
echo "LOGIN $V running=$([ -n "$p" ] && echo yes || echo NO) main_window=$(main_window "${p:-0}") (0 is right)"
"$TOOL" windows "${p:-0}"
open "$APP"; sleep 5; p2=$(pid)
echo "REOPEN $V same_process=$([ -n "$p" ] && [ "$p" = "$p2" ] && echo yes || echo NO) main_window=$(main_window "${p2:-0}") (1 is right)"
stop

echo "== 3. the app's own checks"
hook() { # name seconds args...
  local name=$1 secs=$2; shift 2
  local log="$O/$V-hook-$name.log"
  "$BIN" -SkylineAutoUpdate NO "$@" > "$log" 2>&1 & local p=$!
  for _ in $(seq 1 "$secs"); do grep -qE '(PASS|FAIL)' "$log" && break; kill -0 $p 2>/dev/null || break; sleep 1; done
  echo "HOOK $V $name: $(grep -E '(PASS|FAIL)' "$log" | tail -1 | cut -c1-260)"
  grep -qE '(PASS)' "$log" || tail -4 "$log" | cut -c1-260 | sed 's/^/    /'
  kill $p 2>/dev/null; wait $p 2>/dev/null; sleep 1
}
hook hotkey 25 -SkylineHotkeyTest YES
hook quit-key 45 -SkylineQuitKeyTest YES
hook reopen 40 -SkylineLaunchKind login -SkylineSlimOpenTest reopen -SkylineSlimOpenCycles 2 -SkylineSlimOpenAt 3
hook open-from-dropdown 40 -SkylineLaunchKind login -SkylineSlimOpenTest dropdown -SkylineSlimOpenCycles 2 -SkylineSlimOpenAt 3
hook dropdown-cycles 40 -SkylineDropdownCycles 3 -SkylineDropdownAt 4

echo "== 4. dropdown position"
start "$O/$V-drop.log" -SkylineShowDropdown 5; sleep 12; p=$(pid)
grep -h '^\[dropdown\]' "$O/$V-drop.log"; "$TOOL" windows "${p:-0}"
screencapture -x "$O/$V-dropdown.png" && sips -s format jpeg -s formatOptions 60 --resampleWidth 1500 "$O/$V-dropdown.png" --out "$O/$V-dropdown.jpg" >/dev/null 2>&1
[ -s "$O/$V-dropdown.jpg" ] && { echo "BEGIN64 $V-dropdown"; base64 -i "$O/$V-dropdown.jpg" | fold -w 4000; echo; echo "END64 $V-dropdown"; }
stop

echo "== 5. real clicks: open the dropdown, click the main window, click the icon again"
start "$O/$V-click.log"; sleep 10; p=$(pid)
item=$("$TOOL" windows "${p:-0}" | awk '/layer=25/ {for (i = 1; i <= NF; i++) {split($i, a, "="); f[a[1]] = a[2]} if (f["w"] > 8 && f["w"] < 160 && f["h"] < 60) print f["x"] + f["w"] / 2, f["y"] + f["h"] / 2}' | tail -1)
echo "  icon centre: ${item:-not found}"
if [ -n "$item" ]; then
  panel() { "$TOOL" windows "$p" | awk '/onscreen=true/ && /w=344 / {print "open " $0; f = 1} END {if (!f) print "closed"}'; }
  main=$("$TOOL" windows "$p" | awk '/layer=0 onscreen=true/ {for (i = 1; i <= NF; i++) {split($i, a, "="); f[a[1]] = a[2]} if (f["w"] > 800) print f["x"] + 300, f["y"] + f["h"] - 40}' | head -1)
  for round in 1 2 3; do
    "$TOOL" click $item; sleep 2; echo "CLICK $V round=$round icon -> $(panel)"
    "$TOOL" click $main; sleep 1.5; echo "CLICK $V round=$round main window -> $(panel)"
  done
  "$TOOL" click $item; sleep 2; echo "CLICK $V last icon click -> $(panel)"
  "$TOOL" click $item; sleep 1.5; echo "CLICK $V same icon again -> $(panel)"
fi
stop
echo "LAUNCH DONE"
