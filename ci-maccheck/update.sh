#!/bin/bash
# Temporary: presses Update Skyline… in the real app. $1 = label, $2 = the checkout to build.
# Two builds signed with a throwaway certificate, a release folder, and nothing pretended after the click.
set -u
WHO="$1"; R="$2"; W="$HOME/SkylineTest/update-$WHO"; L="$W/log"; ID=com.briangage.Skyline.qa; DEST="$HOME/Applications/Skyline.app"; FEED="$W/SkylineQA-Releases"
rm -rf "$W" "$DEST"; mkdir -p "$L" "$FEED" "$HOME/Applications"; cp "$R/scripts/mac-check/cities.json" "$W/cities.json"
shot() { screencapture -x "$L/$1.png" && sips -s format jpeg -s formatOptions 50 --resampleWidth 1200 "$L/$1.png" --out "$L/$1.jpg" >/dev/null 2>&1; echo "BEGIN64 $WHO-$1"; base64 -i "$L/$1.jpg" | fold -w 4000; echo; echo "END64 $WHO-$1"; }
cd "$R" && swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY > "$L/build.log" 2>&1 || { grep -m12 "error:" "$L/build.log"; echo "BUILD FAILED"; exit 0; }
BIN="$(swift build -c release --product Skyline --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY --show-bin-path)/Skyline"; WIDGET="$(dirname "$BIN")/SkylineWidget"
swift build -c release --product SkylineWidget --scratch-path "$W/build" -Xswiftc -DSKYLINE_QA_IDENTITY >> "$L/build.log" 2>&1; ls -la "$WIDGET"
# A certificate that exists only for this run.
cd "$W"; K="$W/test.keychain-db"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Skyline Throwaway $WHO" -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" -addext "basicConstraints=critical,CA:false" -keyout key.pem -out cert.pem 2>/dev/null
openssl pkcs12 -export -legacy -inkey key.pem -in cert.pem -out id.p12 -passout pass:x 2>/dev/null || openssl pkcs12 -export -inkey key.pem -in cert.pem -out id.p12 -passout pass:x
security create-keychain -p x "$K"; security set-keychain-settings "$K"; security unlock-keychain -p x "$K"
security import id.p12 -k "$K" -P x -T /usr/bin/codesign >/dev/null; security set-key-partition-list -S apple-tool:,apple: -s -k x "$K" >/dev/null 2>&1
security list-keychains -d user -s "$K" login.keychain-db
HASH="$(openssl x509 -in cert.pem -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"; echo "certificate $HASH"
make() { # build number, where
  local A="$2/Skyline.app"; rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"; cp "$BIN" "$A/Contents/MacOS/Skyline"; cp "$R/Resources/Info.plist" "$A/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" -c "Set :CFBundleVersion $1" "$A/Contents/Info.plist"
  X="$A/Contents/PlugIns/SkylineWidget.appex"; mkdir -p "$X/Contents/MacOS"; cp "$WIDGET" "$X/Contents/MacOS/SkylineWidget"; cp "$R/Resources/Widget/Info.plist" "$X/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID.widget" -c "Set :CFBundleVersion $1" "$X/Contents/Info.plist"; codesign --force --options runtime --sign "$HASH" --keychain "$K" "$X" 2>/dev/null
  "$R/scripts/bake-installer.sh" qa "$R/scripts/install-verified.sh" "$A/Contents/Resources/install-verified.sh"
  sed -i '' "s/^CERT_SHA1_NEO=.*/CERT_SHA1_NEO=\"$HASH\"/" "$A/Contents/Resources/install-verified.sh"
  codesign --force --deep --options runtime --sign "$HASH" --keychain "$K" "$A" 2>&1 | tail -1
  codesign --verify --strict --deep -R="identifier \"$ID\" and certificate leaf = H\"$HASH\"" "$A" && echo "build $1 signed"
}
mkdir -p "$W/new"; make 9002 "$W/new"; make 9001 "$HOME/Applications"
(cd "$W/new" && ditto -c -k --keepParent Skyline.app "$FEED/Skyline.zip"); shasum -a 256 "$FEED/Skyline.zip" | awk '{print $1}' > "$FEED/Skyline.sha256"; echo 9002 > "$FEED/Skyline.version"
ver() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$DEST/Contents/Info.plist"; }
pid() { ps -ww -axo pid=,comm= | sed 's/^ *//' | awk -v b="$DEST/Contents/MacOS/Skyline" '{p=$1; sub(/^[0-9]+ +/, ""); if ($0 == b) {print p; exit}}'; }
echo "the installer's own check:"; env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$HOME" TMPDIR="$TMPDIR" SKYLINE_INSTALL_DEST="$DEST" /bin/bash "$DEST/Contents/Resources/install-verified.sh" --preflight --expect-build 9002 --newer-than 9001 "$FEED/Skyline.zip" 2>&1 | tail -6
echo "$WHO: before: build $(ver)"
open -n "$DEST" --stdout "$L/app.log" --stderr "$L/app.err" --args -SkylineSyncFile "$W/cities.json" -SkylineAutoUpdate NO -SkylineReleasesDir "$FEED"
sleep 15; FIRST="$(pid)"; echo "running as $FIRST"
osascript -e 'tell application "System Events" to set frontmost of (first process whose unix id is '"$FIRST"') to true' -e 'delay 1' \
  -e 'tell application "System Events" to tell (first process whose unix id is '"$FIRST"') to click menu item "Update Skyline…" of menu 1 of menu bar item 2 of menu bar 1' && echo "pressed Update Skyline…"
sleep 12; shot asked
osascript -e 'tell application "System Events" to key code 36' && echo "agreed"
for i in $(seq 1 45); do sleep 1; [ "$(ver 2>/dev/null)" = 9002 ] && [ -n "$(pid)" ] && [ "$(pid)" != "$FIRST" ] && break; done
sleep 6; shot after; echo "$WHO: after $i s: build $(ver), running as $(pid)"
grep -h "autoupdate\|reason" "$L/app.log" | tail -4; ls "$HOME/Library/Logs" | grep -i "skyline-qa-update" | while read -r f; do echo "installer log:"; tail -5 "$HOME/Library/Logs/$f"; done
P="$(pid)"; [ -n "$P" ] && kill "$P"; security delete-keychain "$K"; echo "UPDATE DONE $WHO"
