#!/usr/bin/env bash
# Resolver markers are string literals on the branch the engine compiles.
# Skyline-Releases is not a needle. SkylineReleasesDir and the other variants' markers must be absent
# from a Release binary of this variant. The contiguous SkylineQA folder spelling must be absent too.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

python3 - <<'PY'
import pathlib, sys
root = pathlib.Path("Sources")
markers = {
    "[share-feed] resolver": "#if SKYLINE_SHARE",
    "[qa-feed] resolver": "#elseif SKYLINE_QA_IDENTITY",
    "[main-feed] resolver": "#else",
}
found = {m: [] for m in markers}
for path in root.rglob("*.swift"):
    branch = None
    depth = 0
    share_depth = None
    for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("#if ") or stripped.startswith("#elseif ") or stripped.startswith("#else"):
            if stripped.startswith("#if "):
                depth += 1
            if stripped == "#if SKYLINE_SHARE" or stripped == "#elseif SKYLINE_QA_IDENTITY" or (
                stripped == "#else" and share_depth == depth
            ):
                branch = stripped
                if stripped == "#if SKYLINE_SHARE":
                    share_depth = depth
            elif stripped.startswith("#if "):
                if share_depth is None:
                    branch = None
        elif stripped.startswith("#endif"):
            if share_depth == depth:
                share_depth = None
                branch = None
            depth = max(0, depth - 1)
            if depth == 0:
                branch = None
        for marker in markers:
            if marker in line:
                found[marker].append((str(path), i, branch))
bad = []
for marker, gate in markers.items():
    hits = found[marker]
    if not hits:
        bad.append(f"missing {marker}")
        continue
    for path, line, branch in hits:
        if branch != gate:
            bad.append(f"{path}:{line}: {marker} under {branch!r}, want {gate}")
if bad:
    sys.stderr.write("feed resolver literals:\n" + "\n".join(bad) + "\n")
    sys.exit(1)
print("GREEN feed resolver literals are on their branches")
PY

# Planted ungated literal. The real Sources tree is not modified.
RED="$(mktemp -d)"
mkdir -p "$RED/Sources"
cp scripts/fixtures/ungated-share-feed.swift "$RED/Sources/planted.swift"
if python3 - "$RED" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1]) / "Sources"
needle = "[share-feed] resolver"
for path in root.rglob("*.swift"):
    branch = None
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped == "#if SKYLINE_SHARE":
            branch = stripped
        elif stripped.startswith("#endif"):
            branch = None
        if needle in line and branch != "#if SKYLINE_SHARE":
            sys.exit(1)
sys.exit(0)
PY
then
  echo "RED FAIL: planted ungated [share-feed] resolver was accepted" >&2
  rm -rf "$RED"
  exit 1
fi
rm -rf "$RED"
echo "RED planted ungated [share-feed] resolver"

variant=""
binary=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --variant) variant="${2:?}"; shift 2 ;;
    --binary) binary="${2:?}"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$binary" ]] || exit 0
[[ -n "$variant" ]] || { echo "Missing --variant" >&2; exit 2; }
if [[ ! -f "$binary" ]]; then
  echo "FAIL: missing release executable: $binary" >&2
  exit 1
fi

count() { strings -a "$binary" | grep -F -c -e "$1" || true; }
share_n="$(count "[share-feed]")"
main_n="$(count "[main-feed]")"
main_full="$(count "[main-feed] resolver")"
qa_n="$(count "[qa-feed]")"
main_sym="$(count "mainReleaseFeed")"
dir_n="$(count "SkylineReleasesDir")"
# The folder spelling. WeatherService already contains -SkylineQABackgroundTTLMinutes, and that
# file stays byte-identical, so a bare SkylineQA search cannot pass on any variant.
qa_folder="$(count "SkylineQA-Releases")"
echo "strings variant=$variant binary=$binary share=$share_n main=$main_n main_resolver=$main_full qa=$qa_n mainReleaseFeed=$main_sym SkylineReleasesDir=$dir_n SkylineQA-Releases=$qa_folder"
if [[ "$qa_folder" != 0 ]]; then
  echo "FAIL: contiguous SkylineQA-Releases in $binary" >&2
  exit 1
fi
case "$variant" in
  default)
    [[ "$main_full" != 0 && "$share_n" == 0 && "$qa_n" == 0 && "$dir_n" == 0 ]] || {
      echo "FAIL: default release strings" >&2; exit 1; }
    ;;
  share)
    [[ "$share_n" != 0 && "$main_n" == 0 && "$main_sym" == 0 && "$qa_n" == 0 && "$dir_n" != 0 ]] || {
      echo "FAIL: share release strings" >&2; exit 1; }
    ;;
  qa)
    [[ "$qa_n" != 0 && "$main_n" == 0 && "$share_n" == 0 && "$main_sym" == 0 && "$dir_n" != 0 ]] || {
      echo "FAIL: qa release strings" >&2; exit 1; }
    ;;
  *) echo "Unknown variant $variant" >&2; exit 2 ;;
esac
echo "GREEN release strings ($variant)"
