#!/usr/bin/env bash
# App Intents metadata for the widget extension, so "Edit Widget" can offer the saved cities
# (Sources/SkylineWidget/WidgetCityIntent.swift).
#
# build-app.sh extracts metadata for the app target only, into Skyline.app/Contents/Resources. macOS reads a
# widget's settings from the extension's own bundle, so the per-city widget needs the same step run for
# Sources/SkylineWidget, written into SkylineWidget.appex/Contents/Resources. The extension checks for it at
# launch and offers the per-city widget only when it is there, so a build without this step is unchanged.
#
# build-app.sh calls this after the appex is assembled and BEFORE it is signed (the metadata is inside the
# signed bundle), and stops the build if the metadata is missing:
#
#   "$ROOT/scripts/widget-appintents-metadata.sh" "$APPEX" "$MODULE_BIN" "$BUILD_DIR" ${SHARE_DEFINE:+"$SHARE_DEFINE"}
#
# It mirrors build-app.sh's "App Intents metadata" block. On failure it removes partial metadata and warns;
# build-app.sh then fails because the metadata is missing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APPEX="${1:?path to SkylineWidget.appex}"
MODULE_BIN="${2:?SwiftPM bin path that holds the SkylineCore module}"
BUILD_DIR="${3:?scratch directory}"
DEFINE="${4:-}"

AI_DIR="$BUILD_DIR/appintents-widget"; rm -rf "$AI_DIR"; mkdir -p "$AI_DIR"
SDK="$(xcrun --show-sdk-path)"
TRIPLE="$(uname -m)-apple-macosx15.0"
TOOLCHAIN="$(dirname "$(dirname "$(dirname "$(xcrun -f swiftc)")")")"
# SwiftUI macros such as @State live in the macOS platform's plugins, not the toolchain's.
PLATFORM_PLUGINS="$(xcode-select -p)/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
SOURCES=$(find "$ROOT/Sources/SkylineWidget" -name '*.swift' | sort)
printf '%s\n' $SOURCES > "$AI_DIR/sources.txt"
CV_LIST="$AI_DIR/constvals.txt"; : > "$CV_LIST"
ok=1
for f in $(grep -l 'AppIntent\|AppEntity\|EntityQuery' $SOURCES); do
  name="$(basename "$f" .swift)"
  # No -parse-as-library: this target starts in main.swift.
  if xcrun swiftc -frontend -c -primary-file "$f" $(echo "$SOURCES" | grep -vx "$f") \
      -module-name SkylineWidget -sdk "$SDK" -target "$TRIPLE" -I "$MODULE_BIN/Modules" -I "$MODULE_BIN" \
      ${DEFINE:+$DEFINE} -application-extension \
      -swift-version 5 -O -plugin-path "$TOOLCHAIN/usr/lib/swift/host/plugins" -plugin-path "$PLATFORM_PLUGINS" \
      -const-gather-protocols-file "$ROOT/scripts/appintents-protocols.json" \
      -emit-const-values-path "$AI_DIR/$name.swiftconstvalues" -o "$AI_DIR/$name.o" 2>"$AI_DIR/$name.log"; then
    echo "$AI_DIR/$name.swiftconstvalues" >> "$CV_LIST"
  else
    ok=0; echo "    WARNING: widget const-value extraction failed for $name (see $AI_DIR/$name.log)" >&2
  fi
done
mkdir -p "$APPEX/Contents/Resources"
if [[ $ok -eq 1 ]] && xcrun appintentsmetadataprocessor --output "$APPEX/Contents/Resources" \
    --toolchain-dir "$TOOLCHAIN" --module-name SkylineWidget \
    --sdk-root "$SDK" --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
    --platform-family macOS --deployment-target 15.0 --target-triple "$TRIPLE" \
    --source-file-list "$AI_DIR/sources.txt" --swift-const-vals-list "$CV_LIST" \
    --deployment-aware-processing >"$AI_DIR/processor.log" 2>&1 &&
   [[ -d "$APPEX/Contents/Resources/Metadata.appintents" ]]; then
  echo "    widget: $(ls "$APPEX/Contents/Resources/Metadata.appintents" | tr '\n' ' ')"
else
  # Half-written metadata would switch the per-city widget on with a picker that may not work.
  rm -rf "$APPEX/Contents/Resources/Metadata.appintents"
  echo "    WARNING: no widget App Intents metadata; the per-city widget stays off (see $AI_DIR/processor.log)" >&2
fi
