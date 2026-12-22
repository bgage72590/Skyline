#!/bin/bash
# Temporary: the published build's blank menu bar item, then the fixed build installed over it, in every way Skyline starts.
set -u
W="$HOME/SkylineTest/check"; APP="$W/Skyline Check.app"; BIN="$APP/Contents/MacOS/Skyline"; T="$RUNNER_TEMP/mactool"; L="$W/iconlogs"; R="$GITHUB_WORKSPACE/Skyline"
mkdir -p "$L" "$W/logs"; cp "$R/scripts/mac-check/cities.json" "$W/cities.json"
pid() { ps -ww -axo pid=,comm= | sed 's/^ *//' | awk -v b="$BIN" '{p=$1; sub(/^[0-9]+ +/, ""); if ($0 == b) {print p; exit}}'; }
go() { local log=$1; shift; rm -f "$log"; open -n "$APP" --stdout "$log" --stderr "$log.err" --args -SkylineSyncFile "$W/cities.json" -SkylineAutoUpdate NO ${1+"$@"}; for _ in $(seq 1 30); do P=$(pid); [ -n "$P" ] && break; sleep 0.2; done; }
end() { P=$(pid); [ -n "$P" ] && kill "$P"; sleep 2; }
panel() { "$T" windows "$P" | awk '/onscreen=true/ && /layer=101/ {sub(/^ +window /, ""); print; f = 1} END {if (!f) print "closed"}' | cut -c1-90; }
window() { "$T" windows "$P" | grep -c 'layer=0 onscreen=true x=.* w=\(8[6-9][0-9]\|9[0-9][0-9]\|[1-9][0-9][0-9][0-9]\) '; }
bar() { screencapture -x -R712,0,800,31 "$L/$1.png"; echo "BEGIN64 $1"; base64 -i "$L/$1.png" | fold -w 4000; echo; echo "END64 $1"; }
build() { # commit: the app at that commit, in the same place and with the same ID
  (cd "$R" && swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY > "$W/logs/$1.log" 2>&1) || { grep -m5 "error" "$W/logs/$1.log"; echo "BUILD FAILED $1"; return 1; }
  rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"; cp "$(cd "$R" && swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY --show-bin-path)/Skyline" "$BIN"; cp "$R/Resources/Info.plist" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.briangage.Skyline.citest" -c "Set :CFBundleVersion $(git -C "$R" rev-list --count HEAD)" "$APP/Contents/Info.plist"
  codesign --force --sign - "$APP" 2>/dev/null; echo "BUILT $1 build $(git -C "$R" rev-list --count HEAD)"
}
hook() { # name, then options: one of the app's own tests
  local name=$1 log="$L/hook-$1.log"; shift
  go "$log" "$@"
  for _ in $(seq 1 45); do grep -qE '\] .*(PASS|FAIL)' "$log" 2>/dev/null && break; sleep 1; done
  echo "HOOK $name: $(grep -E '\] .*(PASS|FAIL)' "$log" | tail -1 | cut -c1-230)"; grep -h "registered=" "$log" | cut -c1-200; grep -h "handler missing" "$log"
  end
}
V=$1; ID=com.briangage.Skyline.citest
case "$V" in old) (cd "$R" && git checkout -q 35c8a70b6b94d198c5050b818b40b3f4c87024b0 -- Sources);; new) ;; *) (cd "$R" && python3 ci-maccheck/variant.py "$V");; esac
build HEAD || exit 0
quit() { perl -e 'alarm 6; exec @ARGV' osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1; for _ in 1 2 3 4 5 6 7 8; do [ -z "$(pid)" ] && return; sleep 0.5; done; echo "  quit did not end it"; end; }
for dock in YES NO; do for how in quit kill; do for round in 1 2 3; do
  rm -rf ~/Library/"Saved Application State/$ID.savedState"
  go "$L/a.log" -showInDock $dock; sleep 7; before=$(window)
  if [ $how = quit ]; then quit; else end; fi
  go "$L/b.log" -showInDock $dock -SkylineLaunchKind login; sleep 7
  echo "LOGIN $V dock=$dock after=$how round=$round: window before $before, at login $(window)"
  quit
done; done; done
# A Mac that restarts with Skyline only in the menu bar: the window was closed before it quit.
for dock in YES NO; do
  go "$L/c.log" -showInDock $dock -SkylineCloseMainWindowAfter 4; sleep 8; before=$(window); quit
  go "$L/d.log" -showInDock $dock -SkylineLaunchKind login; sleep 7; echo "LOGIN $V dock=$dock after=closed: window before $before, at login $(window)"; quit
done
echo "ICON DONE"
