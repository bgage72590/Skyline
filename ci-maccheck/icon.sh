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
  (cd "$R" && git checkout -q "$1" && swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY > "$W/logs/$1.log" 2>&1) || { grep -m5 "error" "$W/logs/$1.log"; echo "BUILD FAILED $1"; return 1; }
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
NEW=$(git -C "$R" rev-parse HEAD); OLD=35c8a70b6b94d198c5050b818b40b3f4c87024b0
echo "=== the published build"; build $OLD || exit 0
go "$L/old1.log"; sleep 9; bar old; end
hook old-hotkey -SkylineHotkeyTest YES
go "$L/old2.log" -showInDock NO -SkylineLaunchKind login; sleep 7; end
echo "=== the fixed build, installed over it"; build "$NEW" || exit 0
go "$L/new1.log"; sleep 9; echo "main window: $(window) (1 is right)"; bar new
"$T" windows "$P" | grep "layer=25" | head
end
for round in 1 2; do hook "new-hotkey-$round" -SkylineHotkeyTest YES; done
echo "=== a real click on the icon"
go "$L/drop.log" -SkylineShowDropdown 4; sleep 7; X=$(panel | sed -E 's/.* x=(-?[0-9]+) .*/\1/'); end; C=$((X + 172)); echo "icon centre $C"
go "$L/click.log" -showInDock NO; sleep 9
"$T" click $C 15 >/dev/null; sleep 1.5; echo "CLICK opens -> $(panel)"; "$T" click $C 15 >/dev/null; sleep 1.5; echo "CLICK again -> $(panel)"
"$T" click $((3432 - 1512 + C)) 15 >/dev/null; sleep 1.5; echo "CLICK second display -> $(panel)"; end
for dock in YES NO; do
  echo "=== started at login, Show in Dock $dock"
  go "$L/login-$dock.log" -showInDock $dock -SkylineLaunchKind login; sleep 8; echo "LOGIN running=$([ -n "$(pid)" ] && echo yes || echo NO) main window: $(window) (0 is right)"; [ $dock = NO ] && bar login
  A=$(pid); open "$APP"; sleep 5; P=$(pid); echo "REOPEN same app: $([ "$A" = "$P" ] && echo yes || echo NO), main window: $(window) (1 is right)"; end
  hook "settings-$dock" -showInDock $dock -SkylineLaunchKind login -SkylineSlimSettingsTest YES
  hook "reopen-$dock" -showInDock $dock -SkylineLaunchKind login -SkylineSlimOpenTest reopen -SkylineSlimOpenCycles 2 -SkylineSlimOpenAt 3
  hook "from-dropdown-$dock" -showInDock $dock -SkylineLaunchKind login -SkylineSlimOpenTest dropdown -SkylineSlimOpenCycles 2 -SkylineSlimOpenAt 3
  hook "quit-key-$dock" -showInDock $dock -SkylineQuitKeyTest YES
done
hook hotkey-before-window -showInDock NO -SkylineLaunchKind login -SkylineSlimOpenTest hotkey -SkylineSlimOpenAt 3
echo "ICON DONE"
