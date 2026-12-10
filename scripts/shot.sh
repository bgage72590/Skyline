#!/usr/bin/env bash
# QA screenshot: launch build/Skyline.app with launch-arg hooks, wait, capture the window only, quit.
#   scripts/shot.sh <out.png> <wait-seconds> [app args...]
set -euo pipefail
cd "$(dirname "$0")/.."
out="$1"; wait="$2"; shift 2
[[ -x build/window-id ]] || swiftc -O scripts/window-id.swift -o build/window-id
osascript -e 'tell application id "com.briangage.Skyline" to quit' >/dev/null 2>&1 || true
want="$(pwd)/build/Skyline.app/Contents/MacOS/Skyline"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  still=0
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -n "$line" ]] || continue
    pid="${line%% *}"
    comm="${line#"$pid"}"
    comm="${comm#"${comm%%[![:space:]]*}"}"
    if [[ "$comm" == "$want" ]]; then
      still=1
    fi
  done < <(ps -ww -axo pid=,comm= 2>/dev/null || true)
  [[ "$still" == 0 ]] && break
  sleep 0.25
done
open -n build/Skyline.app --args "$@"
sleep "$wait"
screencapture -o -x -l "$(build/window-id)" "$out"
echo "$out"
