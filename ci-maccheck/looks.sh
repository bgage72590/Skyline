#!/bin/bash
# looks.sh: pictures of the real map. Miami rain and Burlington snow, dark and light, and the old map.
set -u
. ci/ci-maccheck/lib.sh
setup
prep_city combined
look() { # name variant city args...
  local name=$1 v=$2 c=$3; shift 3
  city "$c"
  "$(bin "$v")" -SkylineSyncFile "$W/sync.json" -SkylineAutoUpdate NO -SkylineWindowSize 1360x860 "$@" > "$O/$name.log" 2>&1 & local p=$!
  sleep "${WAIT:-38}"
  echo "LOOK $name"
  /usr/bin/log show --last 45s --info --predicate "processID == $p AND eventMessage CONTAINS \"draw=\"" --style compact 2>/dev/null \
    | grep -o 'radar level2.*' | sort | uniq -c | tail -4 | sed 's/^/    log /'
  shot $p "$name" 1500
  kill $p 2>/dev/null; wait $p 2>/dev/null; sleep 1
}
look miami-before    b225     "$MIAMI"      -SkylineOpenRadar YES
look miami-dark      combined "$MIAMI"      -SkylineOpenRadar YES
look miami-light     combined "$MIAMI"      -SkylineOpenRadar YES -radarMapStyle.v1 light
look burlington-dark  combined "$BURLINGTON" -SkylineOpenRadar YES
look burlington-light combined "$BURLINGTON" -SkylineOpenRadar YES -radarMapStyle.v1 light
look burlington-pr74 pr74     "$BURLINGTON" -SkylineOpenRadar YES
WAIT=25 look card-dark  combined "$MIAMI"
WAIT=25 look card-light combined "$MIAMI" -radarMapStyle.v1 light
echo "LOOKS DONE"
