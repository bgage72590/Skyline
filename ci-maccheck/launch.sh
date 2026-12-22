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

echo "== A. dropdown opened before any forecast has loaded, then watched while its height changes"
start "$O/$V-drift.log" -SkylineShowDropdown 0.6
seen=""; icon=""
for n in $(seq 1 60); do
  p=$(pid); now=$("$TOOL" windows "${p:-0}" | grep 'onscreen=true' | grep 'w=344 ' | grep -o 'x=.* h=[0-9]*' | head -1)
  [ -n "$now" ] && [ "$now" != "$seen" ] && { echo "DRIFT $V t=$n panel $now"; seen=$now; }
  [ -n "$now" ] && icon=$(echo "$now" | sed -E 's/x=(-?[0-9]+).*/\1/' | awk '{print $1 + 172}')
  sleep 0.25
done
echo "  icon centre: ${icon:-not found},15"
stop

echo "== A2. dropdown opened once the app has settled"
start "$O/$V-settled.log" -SkylineShowDropdown 10; sleep 13; p=$(pid)
now=$("$TOOL" windows "${p:-0}" | grep 'onscreen=true' | grep 'w=344 ' | grep -o 'x=.* h=[0-9]*' | head -1)
echo "SETTLED $V panel ${now:-none}"
icon=$(echo "$now" | sed -E 's/x=(-?[0-9]+).*/\1/' | awk '{print $1 + 172}')
echo "  icon centre: ${icon:-not found},15"
stop

echo "== B. real clicks: open the dropdown, click the main window, click the icon again"
start "$O/$V-click.log"; sleep 11; p=$(pid)
panel() { "$TOOL" windows "$p" | awk '/onscreen=true/ && / w=344 / {sub(/^ +window /, ""); print "OPEN " $0; f = 1} END {if (!f) print "closed"}'; }
front() { osascript -e 'tell application "System Events" to name of first process whose frontmost is true' 2>&1 | cut -c1-80; }
if [ -n "$icon" ]; then
  for round in 1 2 3 4; do
    "$TOOL" click "$icon" 15; sleep 1.6; echo "CLICK $V round=$round icon -> $(panel)"
    [ $round = 1 ] && { screencapture -x -R0,0,1512,982 "$O/$V-clicked.png"; sips -s format jpeg -s formatOptions 55 --resampleWidth 1300 "$O/$V-clicked.png" --out "$O/$V-clicked.jpg" >/dev/null 2>&1; }
    "$TOOL" click 700 884; sleep 1.4; echo "CLICK $V round=$round main window -> $(panel) front=$(front)"
  done
  "$TOOL" click "$icon" 15; sleep 1.6; echo "CLICK $V icon -> $(panel)"
  "$TOOL" click "$icon" 15; sleep 1.4; echo "CLICK $V same icon again (should close) -> $(panel)"
  "$TOOL" click "$icon" 15; sleep 1.6; echo "CLICK $V and once more (should open) -> $(panel)"
  "$TOOL" click "$icon" 0; sleep 1.6; echo "CLICK $V at the very top edge of the screen (should close) -> $(panel)"
  for i in 1 2 3; do
    "$TOOL" click "$icon" 15; sleep 1.2; echo "CLICK $V repeat $i open -> $(panel)"
    "$TOOL" click "$icon" 15; sleep 1.2; echo "CLICK $V repeat $i close -> $(panel)"
  done
  echo "ALIVE $V responsive=$(perl -e 'alarm 6; exec @ARGV' osascript -e "tell application id \"$ID\" to get name" 2>&1 | cut -c1-80)"
  [ -s "$O/$V-clicked.jpg" ] && { echo "BEGIN64 $V-clicked"; base64 -i "$O/$V-clicked.jpg" | fold -w 4000; echo; echo "END64 $V-clicked"; }
fi
stop

echo "LAUNCH DONE"
