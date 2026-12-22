#!/bin/bash
# build.sh <name>: src/ -> apps/<name>/Skyline.app, ad-hoc signed for this throwaway CI Mac only.
set -euo pipefail
NAME=$1; OUT="$PWD/apps/$NAME/Skyline.app"
cd src
FLAGS=(-c release --product Skyline -Xswiftc -DSKYLINE_QA_IDENTITY)
swift build "${FLAGS[@]}" 2>&1 | tail -3
BIN=$(swift build "${FLAGS[@]}" --show-bin-path)
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN/Skyline" "$OUT/Contents/MacOS/Skyline"
cp Resources/Info.plist "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.briangage.Skyline.citest" "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$OUT/Contents/Info.plist"
printf 'APPL????' > "$OUT/Contents/PkgInfo"
codesign --force --sign - "$OUT"
cd ..; tar czf "$NAME.tgz" apps
echo "BUILT $NAME $(git -C src rev-parse --short HEAD)"
