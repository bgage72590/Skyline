#!/usr/bin/env bash
# M1: every stored property of SkylineApp above init(), including #if branches.
# Allowed initializers: none, except a RHS of exactly UpdateActivity.shared.
# A '(' above init() is allowed only inside @NSApplicationDelegateAdaptor(AppDelegate.self).
# That rejects @State(initialValue: AppStores.make()) as well as WeatherStore.forApp().
# The first statement in init() contains -SkylineStartProbe.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$ROOT" "$@" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
args = sys.argv[2:]

def check(path):
    lines = pathlib.Path(path).read_text(encoding="utf-8").splitlines()
    start = None
    init_at = None
    for i, line in enumerate(lines):
        if start is None and "struct SkylineApp" in line:
            start = i
        if start is not None and init_at is None and line.strip().startswith("init("):
            init_at = i
            break
    if start is None or init_at is None:
        return [f"{path}: struct SkylineApp or init() not found"]
    problems = []
    for i in range(start + 1, init_at):
        raw = lines[i]
        stripped = raw.strip()
        if not stripped or stripped.startswith("//"):
            continue
        if "(" in raw:
            rest = raw.replace("@NSApplicationDelegateAdaptor(AppDelegate.self)", "", 1)
            if "(" in rest:
                problems.append(f"{path}:{i + 1}: call in a stored property {stripped}")
                continue
        if "=" not in raw:
            continue
        rhs = raw.split("=", 1)[1].strip()
        if rhs == "UpdateActivity.shared":
            continue
        problems.append(f"{path}:{i + 1}: stored property initializer {stripped}")
    depth = 0
    begun = False
    body = []
    for line in lines[init_at:]:
        depth += line.count("{") - line.count("}")
        if "{" in line:
            begun = True
        if begun:
            body.append(line)
            if depth <= 0:
                break
    first = None
    for line in body[1:-1]:
        stripped = line.strip()
        if not stripped or stripped.startswith("//") or stripped.startswith("#"):
            continue
        first = stripped
        break
    if first is None or "-SkylineStartProbe" not in first:
        problems.append(f"{path}: first init statement is {first!r}")
    return problems

def expect(path, should_fail, label):
    problems = check(path)
    if should_fail:
        if not problems:
            print(f"RED FAIL {label}: expected a rejection, file passed", file=sys.stderr)
            return 1
        print(f"RED {label}: {problems[0]}")
        return 0
    if problems:
        print("GREEN FAIL", file=sys.stderr)
        print("\n".join(problems), file=sys.stderr)
        return 1
    print(f"GREEN {label}")
    return 0

if args and args[0] == "--file":
    sys.exit(expect(args[1], False, args[1]))

status = 0
status |= expect(root / "Sources/Skyline/App/SkylineApp.swift", False, "SkylineApp.swift")
status |= expect(root / "scripts/fixtures/skyline-app-init-d8e14c8.swift", True, "d8e14c8 layout")
status |= expect(root / "scripts/fixtures/skyline-app-init-helper.swift", True, "helper-made store")
status |= expect(root / "scripts/fixtures/skyline-app-init-wrapper.swift", True, "wrapper initialValue")
sys.exit(status)
PY
