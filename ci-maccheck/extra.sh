#!/bin/bash
# Temporary: the dropdown right after launch, icon clicks on both displays, and the updater with real macOS tools.
set -u
W="$HOME/SkylineTest/check"; APP="$W/Skyline Check.app"; BIN="$APP/Contents/MacOS/Skyline"; T="$RUNNER_TEMP/mactool"
pid() { ps -ww -axo pid=,comm= | sed 's/^ *//' | awk -v b="$BIN" '{p=$1; sub(/^[0-9]+ +/, ""); if ($0 == b) {print p; exit}}'; }
go() { open -n "$APP" --args -SkylineSyncFile "$W/cities.json" -SkylineAutoUpdate NO ${1+"$@"}; sleep "${WAIT:-0}"; for _ in $(seq 1 30); do P=$(pid); [ -n "$P" ] && break; sleep 0.2; done; }
end() { [ -n "$P" ] && kill "$P"; sleep 2; }
panel() { "$T" windows "$P" | awk '/onscreen=true/ && /layer=101/ {sub(/^ +window /, ""); print; f = 1} END {if (!f) print "closed"}' | cut -c1-90; }
P=$(pid); [ -n "$P" ] && end
echo "=== early: opened 0.6 s after launch, then watched"
for round in 1 2 3 4 5 6; do
  go -SkylineShowDropdown 0.6
  last=""; for n in $(seq 1 40); do now=$(panel); [ "$now" != "$last" ] && echo "EARLY round=$round n=$n $now"; last=$now; sleep 0.15; done
  end
done
X=$(echo "$last" | sed -E 's/.* x=(-?[0-9]+) .*/\1/'); C=$((X + 172)); SECOND=$((1512 + 1920 - (1512 - C)))
echo "icon centre: $C on the main display, $SECOND expected on the second"
echo "=== clicks"
WAIT=9 go
for x in $C $SECOND; do
  for dx in 0 -15 15; do
    "$T" click $((x + dx)) 15 >/dev/null; sleep 1.5; r=$(panel); echo "CLICK x=$((x + dx)) -> $r"
    [ "$r" != closed ] && break
  done
  "$T" click $((x + dx)) 15 >/dev/null; sleep 1.5; echo "CLICK x=$((x + dx)) again -> $(panel)"
  "$T" click $((x + dx)) 15 >/dev/null; sleep 1.5; echo "CLICK x=$((x + dx)) third -> $(panel)"
  "$T" click 700 700 >/dev/null; sleep 1.2; echo "CLICK elsewhere -> $(panel)"
done
echo "alive=$(kill -0 "$P" && echo yes)"; end
