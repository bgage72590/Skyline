#!/usr/bin/env bash
# Proves share-only auto-update code stays behind SKYLINE_SHARE, and that the default
# build's pinned files did not drift. C5: the Neo strings check must NOT look for
# "Skyline-Releases" (that literal lives in ReleaseFeed, which the default binary contains).
# The check is the literals that exist only inside #if SKYLINE_SHARE:
#   updates.automatic.v1  SkylineReleasesDir  SkylineAutoUpdate  SkylineStartProbe
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
fail() { echo "FAIL gating: $*" >&2; exit 1; }

python3 - <<'PY'
import pathlib, sys
root = pathlib.Path("Sources")
needles = ["updates.automatic.v1", "SkylineReleasesDir", "SkylineAutoUpdate", "SkylineStartProbe"]
found = {n: [] for n in needles}
for path in root.rglob("*.swift"):
    depth = 0
    share = False
    for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("#if SKYLINE_SHARE"):
            if depth == 0:
                share = True
            depth += 1
        elif stripped.startswith("#if "):
            depth += 1
        elif stripped.startswith("#endif"):
            depth = max(0, depth - 1)
            if depth == 0:
                share = False
        if not share:
            for needle in needles:
                if needle in line:
                    found[needle].append(f"{path}:{i}")
missing = []
for needle in needles:
    if found[needle]:
        sys.stderr.write(f"ungated {needle}: {found[needle]}\n")
        sys.exit(1)
    present = False
    for path in root.rglob("*.swift"):
        if needle in path.read_text(encoding="utf-8"):
            present = True
            break
    if not present:
        missing.append(needle)
if missing:
    sys.stderr.write(f"missing gated literals: {missing}\n")
    sys.exit(1)
PY

if grep -n 'NSAlert' Sources/Skyline/Sync/ShareAutoUpdate.swift Sources/SkylineCore/Support/AutoUpdate.swift; then
  fail "NSAlert in an auto-update engine file"
fi

if grep -R -nE 'administrator privileges|AuthorizationExecute' Sources scripts --exclude=check-share-gating.sh; then
  fail "privilege API in Sources or scripts"
fi
if grep -R -nE '(^|[^[:alnum:]_])sudo([^[:alnum:]_]|$)' Sources scripts --exclude=check-share-gating.sh; then
  fail "sudo in Sources or scripts"
fi
if grep -R -nE 'skyline\.mac\.weather|PLACEHOLDER' Sources Tests scripts --exclude=check-share-gating.sh; then
  fail "placeholder contact"
fi
# Name-based process matches are refused. The pattern is split so this file does not contain it.
if grep -R -nE "pgrep"' -x|'"pkill"' -x' scripts "$ROOT/build-app.sh" --exclude=check-share-gating.sh; then
  fail "name-based process match"
fi

python3 - <<'PY'
import pathlib, sys
allow = {
    "Sources/SkylineCore/Support/SkylineIdentity.swift",
    "Sources/SkylineCore/Support/SkylineLog.swift",
    "Sources/SkylineCore/Verification/BiasCorrection.swift",
    "Sources/SkylineCore/Radar/PrecipType/PrecipTypeRecolor.swift",
    "Sources/Skyline/Sync/SyncCoordinator.swift",
}
needle = "com.briangage.Skyline"
bad = []
for path in pathlib.Path("Sources").rglob("*.swift"):
    rel = str(path)
    if rel in allow:
        continue
    for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if needle in line:
            bad.append(f"{rel}:{i}:{line.strip()}")
if bad:
    sys.stderr.write("bundle id outside SkylineIdentity and the logger allow-list:\n")
    sys.stderr.write("\n".join(bad) + "\n")
    sys.exit(1)
PY

base=096fa3bc9e5c913b83c351637df8f9881da08653
# pull_request checkouts are shallow, so the base commit is not always present.
if ! git cat-file -e "${base}^{commit}" >/dev/null 2>&1; then
  git fetch --depth=1 origin "$base" >/dev/null 2>&1 \
    || fail "base commit $base is not in this checkout"
fi
git diff --exit-code "$base" -- Sources/SkylineCore/Services/HTTPClient.swift \
  || fail "HTTPClient.swift changed"
git diff --exit-code "$base" -- Package.swift Resources/Skyline.entitlements \
  Resources/Widget/Info.plist Resources/Widget/SkylineWidget.entitlements \
  || fail "Package.swift or entitlements or widget plist changed"
plist_diff="$(git diff -U0 "$base" -- Resources/Info.plist || true)"
if printf '%s\n' "$plist_diff" | grep -E '^[+-]' | grep -vE '^[+-]{3} ' | grep -v 'RainViewer'; then
  fail "Info.plist changed beyond the copyright string"
fi
grep -q 'Weather data from MET Norway (CC BY 4.0)' Resources/Info.plist || fail "copyright missing MET Norway"

grep -q 'private var globalHotkey = false' Sources/Skyline/Views/SettingsView.swift \
  || fail "hotkey default is not off"
if grep -n 'updates.automatic' Sources/SkylineCore/Sync/SyncDocument.swift Sources/Skyline/Stores/WeatherStore.swift; then
  fail "auto-update key leaked into synced settings or WeatherStore.Keys"
fi

echo "gating OK"
