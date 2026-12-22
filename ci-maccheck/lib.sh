# Shared by the temporary Mac-check scripts. Everything stays under $W on the CI Mac.
W="$PWD/work"; O="$W/out"; mkdir -p "$O"
HERE="$PWD/ci/ci-maccheck"
SUITE=com.briangage.Skyline.synctest   # the app's own isolated -SkylineSyncFile test suite
ID=com.briangage.Skyline.citest
MIAMI="25.7617,-80.1918"; BURLINGTON="44.4759,-73.2121"
TOOL="$W/mactool"
app() { echo "$PWD/apps/$1/Skyline.app"; }
bin() { echo "$(app "$1")/Contents/MacOS/Skyline"; }
setup() {
  swiftc -O "$HERE/mactool.swift" -o "$TOOL" 2>&1 | grep error: ; [ -x "$TOOL" ] || { echo "SETUP mactool did not build"; exit 1; }
  sw_vers | tr '\n' ' '; echo; sysctl -n machdep.cpu.brand_string hw.ncpu | tr '\n' ' '; echo
  caffeinate -dimsu & 
  "$TOOL" display; sleep 2; "$TOOL" scale
  if ! "$TOOL" scale | grep -q '@2.0'; then
    clang -fobjc-arc "$HERE/vdisplay.m" -framework CoreGraphics -framework Foundation -o "$W/vdisplay" 2>&1 | grep error:
    ("$W/vdisplay" > "$O/vdisplay.log" 2>&1 &) ; sleep 5; cat "$O/vdisplay.log"; "$TOOL" scale
  fi
  cp "$HERE/sync.json" "$W/sync.json"
}
# First run imports the test cities into the isolated suite; later runs start on the chosen one.
prep_city() {
  "$(bin "$1")" -SkylineSyncFile "$W/sync.json" -SkylineAutoUpdate NO > "$O/prep.log" 2>&1 & local p=$!
  sleep 14; kill $p 2>/dev/null; wait $p 2>/dev/null
}
city() { defaults write $SUITE selectedLocationID "$1"; }
shot() { # window-only picture of pid $1 to $2, printed into the log as a small JPEG
  local id; id=$("$TOOL" windows "$1" | awk '/layer=0 onscreen=true/ {split($2,a,"="); split($7,w,"="); if (w[2] > best) {best = w[2]; id = a[2]}} END {print id}')
  if [ -n "$id" ]; then screencapture -x -o -l "$id" "$O/$2.png"; else screencapture -x "$O/$2.png"; fi
  sips -s format jpeg -s formatOptions 60 --resampleWidth "${3:-1300}" "$O/$2.png" --out "$O/$2.jpg" >/dev/null 2>&1
  [ -s "$O/$2.jpg" ] || { echo "SHOT $2 failed"; return; }
  echo "BEGIN64 $2"; base64 -i "$O/$2.jpg" | fold -w 4000; echo; echo "END64 $2"
}
