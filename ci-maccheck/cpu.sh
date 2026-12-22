#!/bin/bash
# cpu.sh <speed> <variant...>: 30 s of CPU per variant while the expanded Miami loop plays, measured
# after the loop has loaded and played through. Same Mac, same order forwards then backwards.
set -u
. ci/ci-maccheck/lib.sh
SPEED=$1; shift
setup
prep_city "$1"; city "$MIAMI"
run=0
for v in "$@"; do
  run=$((run + 1)); tag="$v-x$SPEED-r$run"; log="$O/$tag.log"
  "$(bin "$v")" -SkylineSyncFile "$W/sync.json" -SkylineAutoUpdate NO -SkylineOpenRadar YES -SkylinePlayRadar YES \
    -radarPlaybackSpeed "$SPEED" -SkylineWindowSize 1360x860 > "$log" 2>&1 & p=$!
  for _ in $(seq 1 55); do grep -qE 'progress=(0\.9[89]|1\.0)' "$log" && break; sleep 1; done
  ready=$(grep -cE 'progress=(0\.9[89]|1\.0)' "$log")
  sleep 25   # let the site scans finish decoding and the loop play through at least twice
  start=$(date '+%Y-%m-%d %H:%M:%S')
  out=$("$TOOL" sample $p 30)
  echo "RESULT $v x$SPEED run=$run loaded=$([ "$ready" -gt 0 ] && echo yes || echo NO) $out"
  /usr/bin/log show --start "$start" --info --predicate "processID == $p AND eventMessage CONTAINS \"radar level2\"" --style compact 2>/dev/null \
    | grep -o 'radar level2.*' | sed -E 's/ index=[0-9]+//; s/ volume=[^ ]*//; s/ screen=.*//' | sort | uniq -c | sort -rn | head -6 | sed 's/^/    log /'
  grep -E '^\[measure\] (window|packed)' "$log" | tail -2 | sed 's/^/    /'
  [ $run -le 4 ] && shot $p "$tag" 1000
  kill $p 2>/dev/null; wait $p 2>/dev/null; sleep 2
done
echo "CPU DONE"
