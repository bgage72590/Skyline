#!/bin/bash
# Temporary: warnings that can't be checked, and a Mac that got its notification setting from another Mac.
set -u
W="$HOME/SkylineTest/check"; APP="$W/Skyline Check.app"; BIN="$APP/Contents/MacOS/Skyline"; L="$W/live"; R="$GITHUB_WORKSPACE/Skyline"; ID=com.briangage.Skyline.citest; SUITE=com.briangage.Skyline.synctest
mkdir -p "$L"; cp "$R/scripts/mac-check/cities.json" "$W/cities.json"
pid() { ps -ww -axo pid=,comm= | sed 's/^ *//' | awk -v b="$BIN" '{p=$1; sub(/^[0-9]+ +/, ""); if ($0 == b) {print p; exit}}'; }
go() { open -n "$APP" --stdout "$L/$1.log" --stderr "$L/$1.err" --args -SkylineSyncFile "$W/cities.json" -SkylineAutoUpdate NO "${@:2}"; sleep 3; }
end() { P=$(pid); [ -n "$P" ] && kill "$P"; sleep 2; }
shot() { screencapture -x "$L/$1.png" && sips -s format jpeg -s formatOptions 55 --resampleWidth 1500 "$L/$1.png" --out "$L/$1.jpg" >/dev/null 2>&1; echo "BEGIN64 $1"; base64 -i "$L/$1.jpg" | fold -w 4000; echo; echo "END64 $1"; }
asked() { plutil -convert xml1 -o - "$HOME/Library/Preferences/com.apple.ncprefs.plist" 2>/dev/null | grep -c "$ID"; }
cd "$R" && swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY > "$L/build.log" 2>&1 || { grep -m12 "error:" "$L/build.log"; echo "BUILD FAILED"; exit 0; }
grep -c "warning:" "$L/build.log"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"; cp "$(swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY --show-bin-path)/Skyline" "$BIN"; cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$APP/Contents/Info.plist"; codesign --force --sign - "$APP" 2>/dev/null; echo "BUILT"
go first; sleep 12; end; echo "asked for permission with notifications off: $(asked)"
defaults write "$SUITE" selectedLocationID "25.7617,-80.1918"
defaults write "$SUITE" notifications.prefs.v1 -data "$(printf '{"alerts":true,"minimumSeverity":"Severe"}' | xxd -p | tr -d '\n')"
began="$(date '+%Y-%m-%d %H:%M:%S')"; go synced; sleep 4; shot permission; sleep 12; defaults read "$SUITE" notifications.prefs.v1 | head -c 200; echo
/usr/bin/log show --start "$began" --info --predicate 'eventMessage CONTAINS[c] "citest" AND (subsystem CONTAINS[c] "usernotif" OR process == "usernoted" OR process == "NotificationCenter" OR process == "usernotificationsd")' --style compact 2>/dev/null | grep -iE "authoriz|permission|prompt|request" | cut -c1-260 | head -12; end
# The weather service is out of reach only for the last part.
# The weather service can't be reached, and nothing is saved from before.
echo "127.0.0.1 api.weather.gov" | sudo tee -a /etc/hosts >/dev/null; sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder; sleep 2
rm -rf "$HOME/Library/Caches/com.briangage.Skyline.qa" "$HOME/Library/Caches/$ID"
go blocked -SkylineShowDropdown 8; sleep 30; shot blocked; end; echo "LIVE DONE"
