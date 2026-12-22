#!/bin/bash
# icontest.sh: logs the order of events for real clicks on the menu bar icon, for an app linked against
# the macOS 26 SDK and against the macOS 27 one.
set -u
. ci/ci-maccheck/lib.sh
swiftc -O "$HERE/mactool.swift" -o "$TOOL" 2>&1 | grep error: ; sw_vers | tr '\n' ' '; echo
caffeinate -dimsu &
mkdir -p it && cd it
swiftc -swift-version 5 -O ../ci/ci-maccheck/icontest/main.swift -o icontest-27 > swiftc.log 2>&1 || { grep -A3 error: swiftc.log | head -60; echo "ICONTEST did not build"; exit 1; }
xcrun vtool -set-build-version macos 26.0 26.5 -replace -output icontest-26 icontest-27 2>&1 | tail -1
for sdk in 26 27; do
  a=IconTest$sdk.app; mkdir -p $a/Contents/MacOS; cp icontest-$sdk $a/Contents/MacOS/icontest
  cat > $a/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>icontest</string><key>CFBundleIdentifier</key><string>test.icon.sdk$sdk</string><key>CFBundleName</key><string>IconTest$sdk</string><key>CFBundlePackageType</key><string>APPL</string><key>NSPrincipalClass</key><string>NSApplication</string></dict></plist>
P
  codesign -f -s - $a 2>&1 | tail -1
done
xcrun vtool -show-build icontest-26 | grep -E "sdk|minos"; xcrun vtool -show-build icontest-27 | grep -E "sdk|minos"
for run in "26 asis" "27 asis" "26 leave" "27 leave" "26 guard" "27 guard"; do
  set -- $run; log=$PWD/log-$1-$2.txt; : > "$log"
  open -n IconTest$1.app --stdout "$log" --args $2; sleep 3.2
  p=$(pgrep -f "IconTest$1.app/Contents/MacOS/icontest" | head -1); x=$(grep -o 'ICON [0-9]*' "$log" | awk '{print $2}')
  step() { echo "   ---- $1" >> "$log"; }
  c() { step "$1"; "$TOOL" click "$2" "$3" >/dev/null; sleep 1.3; }
  c "click icon: should open" "$x" 15; c "click icon again: should close" "$x" 15; c "click icon: should open" "$x" 15
  c "click main window: should close" 400 500; c "click icon: should open" "$x" 15; c "click icon again: should close" "$x" 15
  step "hotkey: should open"; kill -USR1 "$p"; sleep 1; c "click icon: should close" "$x" 15; c "click icon: should open" "$x" 15
  kill "$p"; echo "######## sdk $1 mode $2"; cat "$log"; sleep 0.6
done
echo "ICONTEST DONE"
