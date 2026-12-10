#!/usr/bin/env bash
# Baked installers refuse a foreign bundle at DEST and a foreign zip identity.
# Preflight only. Nothing is installed and nothing is published.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="$(mktemp -d "${TMPDIR:-/tmp}/skyline-bake.XXXXXX")"
trap 'rm -rf "$BASE"' EXIT
MAIN_ID="com.briangage.Skyline"
SHARE_ID="com.briangage.Skyline.share"
QA_ID="com.briangage.Skyline.qa"
fail() { echo "FAIL bake: $*" >&2; exit 1; }
pass() { echo "PASS bake: $*"; }

command -v python3 >/dev/null 2>&1 || fail "python3 is required"

cat > "$BASE/plistbuddy" <<'EOF'
#!/usr/bin/env python3
import plistlib, sys
args = sys.argv[1:]
if args and args[0] == "-c" and args[1].startswith("Print :"):
    key = args[1].split(":", 1)[1].strip()
    path = args[2]
    with open(path, "rb") as handle:
        data = plistlib.load(handle)
    print(data.get(key, ""))
    raise SystemExit(0)
raise SystemExit(1)
EOF
chmod +x "$BASE/plistbuddy"

cat > "$BASE/codesign" <<'EOF'
#!/usr/bin/env python3
import plistlib, sys
req = ""
target = ""
for arg in sys.argv[1:]:
    if arg.startswith("-R="):
        req = arg[3:]
    elif not arg.startswith("-"):
        target = arg
info = target + "/Contents/Info.plist"
with open(info, "rb") as handle:
    ident = plistlib.load(handle).get("CFBundleIdentifier", "")
token = 'identifier "%s"' % ident
raise SystemExit(0 if token in req else 1)
EOF
chmod +x "$BASE/codesign"

cat > "$BASE/ditto" <<'EOF'
#!/usr/bin/env python3
import os, shutil, sys, zipfile
args = sys.argv[1:]
if args[:2] == ["-x", "-k"]:
    zipfile.ZipFile(args[2]).extractall(args[3])
    raise SystemExit(0)
shutil.copytree(args[0], args[1], symlinks=False)
EOF
chmod +x "$BASE/ditto"

cat > "$BASE/zipinfo" <<'EOF'
#!/usr/bin/env python3
import sys, zipfile
flag, path = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(path) as archive:
    for name in archive.namelist():
        if flag == "-1":
            print(name)
        else:
            print("----------  " + name)
EOF
chmod +x "$BASE/zipinfo"

make_app() {
  local ident="$1" dest="$2"
  mkdir -p "$dest/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS"
  python3 - "$ident" "$dest" <<'PY'
import plistlib, sys
ident, dest = sys.argv[1], sys.argv[2]
app = {"CFBundleIdentifier": ident, "CFBundleVersion": "8"}
widget = {"CFBundleIdentifier": ident + ".Widget", "CFBundleVersion": "8"}
with open(dest + "/Contents/Info.plist", "wb") as handle:
    plistlib.dump(app, handle)
w = dest + "/Contents/PlugIns/SkylineWidget.appex/Contents/Info.plist"
with open(w, "wb") as handle:
    plistlib.dump(widget, handle)
open(dest + "/Contents/PlugIns/SkylineWidget.appex/Contents/MacOS/SkylineWidget", "wb").write(b"widget")
PY
}

zip_app() {
  local src="$1" zip="$2"
  python3 - "$src" "$zip" <<'PY'
import os, sys, zipfile
src, dest = sys.argv[1], sys.argv[2]
base = os.path.basename(src)
with zipfile.ZipFile(dest, "w") as archive:
    for dirpath, _, names in os.walk(src):
        for name in names:
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, os.path.dirname(src))
            archive.write(full, rel)
PY
}

bake() {
  local variant="$1" out="$2"
  "$ROOT/scripts/bake-installer.sh" "$variant" "$ROOT/scripts/install-verified.sh" "$out"
}

write_sidecar() {
  local zip="$1" sum
  if command -v sha256sum >/dev/null 2>&1; then
    sum="$(sha256sum "$zip" | awk '{print $1}')"
  else
    sum="$(shasum -a 256 "$zip" | awk '{print $1}')"
  fi
  printf '%s\n' "$sum" > "${zip%.zip}.sha256"
}

preflight() {
  local installer="$1" dest="$2" zip="$3"
  SKYLINE_INSTALL_DEST="$dest" \
  SKYLINE_CODESIGN="$BASE/codesign" \
  SKYLINE_DITTO="$BASE/ditto" \
  SKYLINE_ZIPINFO="$BASE/zipinfo" \
  SKYLINE_PLISTBUDDY="$BASE/plistbuddy" \
  SKYLINE_OSASCRIPT="true" \
  SKYLINE_PGREP="true" \
  SKYLINE_PKILL="true" \
  HOME="$BASE/home" \
    /bin/bash "$installer" --preflight --expect-build 8 --newer-than 1 "$zip"
}

mkdir -p "$BASE/home"
bake main "$BASE/main.sh"
bake share "$BASE/share.sh"
bake qa "$BASE/qa.sh"
grep -q 'BUNDLE_ID="com.briangage.Skyline.qa"' "$BASE/qa.sh" || fail "QA id was not baked"
grep -q 'if \[\[ "$VERIFY_ONLY" -eq 0 && -d "$DEST" \]\]' "$BASE/qa.sh" || fail "DEST guard was not widened"
# The hand installer still does not read a bad-build record. A manual reinstall is not blocked by it.
if grep -n 'update-bad-build' "$ROOT/scripts/install-verified.sh" | grep -v 'update-bad-build"'; then
  fail "install-verified.sh reads update-bad-build"
fi
pass "Install Skyline.command does not consult update-bad-build"

make_app "$MAIN_ID" "$BASE/apps/main/Skyline.app"
make_app "$SHARE_ID" "$BASE/apps/share/Skyline.app"
make_app "$QA_ID" "$BASE/apps/qa/Skyline.app"
zip_app "$BASE/apps/main/Skyline.app" "$BASE/main.zip"
zip_app "$BASE/apps/share/Skyline.app" "$BASE/share.zip"
zip_app "$BASE/apps/qa/Skyline.app" "$BASE/qa.zip"
write_sidecar "$BASE/main.zip"
write_sidecar "$BASE/share.zip"
write_sidecar "$BASE/qa.zip"

# Foreign DEST is refused before the zip is used. The app that is there stays put.
cp -R "$BASE/apps/main/Skyline.app" "$BASE/dest-main.app"
cp -R "$BASE/apps/share/Skyline.app" "$BASE/dest-share.app"
cp -R "$BASE/apps/qa/Skyline.app" "$BASE/dest-qa.app"
set +e
preflight "$BASE/qa.sh" "$BASE/dest-main.app" "$BASE/missing.zip" >"$BASE/out" 2>&1
code=$?
set -e
[[ "$code" != 0 ]] || fail "QA installer accepted a main DEST"
grep -q 'REFUSING:' "$BASE/out" || fail "QA DEST refusal had no REFUSING line"
cmp -s "$BASE/dest-main.app/Contents/Info.plist" "$BASE/apps/main/Skyline.app/Contents/Info.plist" \
  || fail "main DEST was modified"
pass "QA installer refuses a main DEST"

set +e
preflight "$BASE/qa.sh" "$BASE/dest-share.app" "$BASE/missing.zip" >"$BASE/out" 2>&1
code=$?
set -e
[[ "$code" != 0 ]] || fail "QA installer accepted a share DEST"
pass "QA installer refuses a share DEST"

set +e
preflight "$BASE/main.sh" "$BASE/dest-qa.app" "$BASE/missing.zip" >"$BASE/out" 2>&1
code=$?
set -e
[[ "$code" != 0 ]] || fail "main installer accepted a QA DEST"
pass "main installer refuses a QA DEST"

set +e
preflight "$BASE/share.sh" "$BASE/dest-qa.app" "$BASE/missing.zip" >"$BASE/out" 2>&1
code=$?
set -e
[[ "$code" != 0 ]] || fail "share installer accepted a QA DEST"
pass "share installer refuses a QA DEST"

# No DEST on disk: the zip's identity has to match the baked id.
rm -rf "$BASE/empty-dest.app"
set +e
out="$(preflight "$BASE/qa.sh" "$BASE/empty-dest.app" "$BASE/main.zip" 2>&1)"
code=$?
set -e
[[ "$code" != 0 ]] || fail "QA installer accepted a main zip"
printf '%s\n' "$out" | grep -q 'REFUSING TO INSTALL' || fail "main zip was not a signature refusal"
pass "QA installer refuses a main zip"

set +e
out="$(preflight "$BASE/qa.sh" "$BASE/empty-dest.app" "$BASE/share.zip" 2>&1)"
code=$?
set -e
[[ "$code" != 0 ]] || fail "QA installer accepted a share zip"
pass "QA installer refuses a share zip"

set +e
out="$(preflight "$BASE/main.sh" "$BASE/empty-dest.app" "$BASE/qa.zip" 2>&1)"
code=$?
set -e
[[ "$code" != 0 ]] || fail "main installer accepted a QA zip"
pass "main installer refuses a QA zip"

set +e
out="$(preflight "$BASE/share.sh" "$BASE/empty-dest.app" "$BASE/qa.zip" 2>&1)"
code=$?
set -e
[[ "$code" != 0 ]] || fail "share installer accepted a QA zip"
pass "share installer refuses a QA zip"

out="$(preflight "$BASE/qa.sh" "$BASE/empty-dest.app" "$BASE/qa.zip" 2>&1)"
printf '%s\n' "$out" | grep -q 'Preflight OK' || fail "QA preflight of a QA zip did not pass: $out"
[[ ! -d "$BASE/empty-dest.app" ]] || fail "preflight installed a QA app"
pass "QA preflight accepts its own zip and does not install"
echo "bake installer OK"
