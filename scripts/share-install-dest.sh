#!/usr/bin/env bash
# First-install location for the share copy. Prefer an existing share app so two copies
# are not created. Otherwise /Applications when it is writable without authorization,
# otherwise ~/Applications. Never prompts. Brian's id at /Applications is not reused.
choose_share_install_dest() {
  local apps_dir="${1:-/Applications}" home="${2:-$HOME}"
  local share_id="com.briangage.Skyline.share"
  local candidate existing
  for candidate in "$apps_dir/Skyline.app" "$home/Applications/Skyline.app"; do
    if [[ -d "$candidate" ]]; then
      existing="$(share_plist_id "$candidate/Contents/Info.plist")"
      if [[ "$existing" == "$share_id" ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    fi
  done
  # /Applications only when that Skyline.app is absent (and the directory is writable)
  # or the loop above already returned an app that carries the share id.
  # A different bundle id there, including Brian's, is never reused.
  if [[ ! -e "$apps_dir/Skyline.app" && -d "$apps_dir" && -w "$apps_dir" ]]; then
    printf '%s\n' "$apps_dir/Skyline.app"
    return 0
  fi
  mkdir -p "$home/Applications"
  printf '%s\n' "$home/Applications/Skyline.app"
}

share_plist_id() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  if [[ -n "${SKYLINE_PLISTBUDDY:-}" ]]; then
    "$SKYLINE_PLISTBUDDY" -c 'Print :CFBundleIdentifier' "$file" 2>/dev/null | tr -d '[:space:]' || true
  elif [[ -x /usr/libexec/PlistBuddy ]]; then
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$file" 2>/dev/null | tr -d '[:space:]' || true
  else
    python3 - "$file" <<'PY' 2>/dev/null || true
import plistlib, sys
with open(sys.argv[1], "rb") as handle:
    data = plistlib.load(handle)
print(data.get("CFBundleIdentifier", ""))
PY
  fi
}
