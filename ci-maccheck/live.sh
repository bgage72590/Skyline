#!/bin/bash
# Temporary: leaves the real app open and paused, to see whether the radar keeps up and what each reload downloads.
set -u
W="$HOME/SkylineTest/check"; APP="$W/Skyline Check.app"; BIN="$APP/Contents/MacOS/Skyline"; L="$W/live"; R="$GITHUB_WORKSPACE/Skyline"; ID=com.briangage.Skyline.citest; SUITE=com.briangage.Skyline.synctest
mkdir -p "$L"; cp "$R/scripts/mac-check/cities.json" "$W/cities.json"
pid() { ps -ww -axo pid=,comm= | sed 's/^ *//' | awk -v b="$BIN" '{p=$1; sub(/^[0-9]+ +/, ""); if ($0 == b) {print p; exit}}'; }
go() { open -n "$APP" --stdout "$L/$1.log" --stderr "$L/$1.err" --args -SkylineSyncFile "$W/cities.json" -SkylineAutoUpdate NO "${@:2}"; sleep 3; }
end() { P=$(pid); [ -n "$P" ] && kill "$P"; sleep 2; }
shot() { screencapture -x "$L/$1.png" && sips -s format jpeg -s formatOptions 55 --resampleWidth 1500 "$L/$1.png" --out "$L/$1.jpg" >/dev/null 2>&1; echo "BEGIN64 $1"; base64 -i "$L/$1.jpg" | fold -w 4000; echo; echo "END64 $1"; }
cd "$R" && swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY > "$L/build.log" 2>&1 || { grep -m12 "error:" "$L/build.log"; echo "BUILD FAILED"; exit 0; }
grep -c "warning:" "$L/build.log"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"; cp "$(swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY --show-bin-path)/Skyline" "$BIN"; cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$APP/Contents/Info.plist"; codesign --force --sign - "$APP" 2>/dev/null; echo "BUILT"
go first; sleep 12; end
defaults write "$SUITE" selectedLocationID "25.7617,-80.1918"
# Notifications switched on as if another Mac had done it: this one has never been asked.
defaults write "$SUITE" notifications.prefs.v1 -data "$(printf '{"alerts":true,"minimumSeverity":"Severe"}' | xxd -p | tr -d '\n')"
began="$(date '+%Y-%m-%d %H:%M:%S')"; echo "opened at $(date +%T)"
go open; sleep 40; shot opened; sleep 440; shot later; echo "looked again at $(date +%T)"
/usr/bin/log show --start "$began" --info --predicate 'process == "Skyline" AND eventMessage CONTAINS "radar level2"' --style compact 2>/dev/null | grep -E "reason=start|radials=|source=iem reason=composite|matched=" | sed -E 's/^([0-9-]+ [0-9:]+)[^r]*radar/\1 radar/' | cut -c1-190
echo "CPU used over the 8 minutes: $(ps -o time= -p "$(pid)")"; end; echo "LIVE DONE"
