#!/bin/bash
# Updates Skyline on the MacBook Neo, and on your other Macs if you say so. Double-click it, or run it in Terminal.
# It gets the newest version from GitHub, backs up your settings and the app you have now, then builds the new
# version and installs it. Answer y, and build-app.sh --publish sends it to the other Macs through iCloud Drive.
set -euo pipefail

REAL=com.briangage.Skyline
APP="${SKYLINE_INSTALL_DEST:-/Applications/Skyline.app}" # the variable is build-app.sh's own test hook
KEEP="$HOME/SkylinePrefsBackup"
FINISHED=""
trap '[ -n "$FINISHED" ] || printf "\nIt stopped before it finished. Paste the lines above into your Claude chat.\n"' EXIT

build_of() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$1/Contents/Info.plist" 2>/dev/null || echo none; }
cities_in() { { /usr/libexec/PlistBuddy -c "Print :savedLocations.v1" "$1" 2>/dev/null || true; } | { grep -o '"coordinate"' || true; } | grep -c . || true; }

# All of it is a function, so bash has read it to the end before the update replaces this file.
main() {
  local self="$0" others=n have newest backup before after
  if [ -L "$self" ]; then self="$(readlink "$self")"; fi
  cd "$(dirname "$self")"

  if [ "$(git symbolic-ref --short -q HEAD)" != main ]; then
    echo "This copy of Skyline isn't on main, so there's nothing to update from: $PWD"
    exit 1
  fi
  # Asked first, so you can walk away while it builds.
  if [ -t 0 ]; then read -r -p "Update your other Macs too? Type y or n, then press Return: " others; fi

  echo "Getting the newest version."
  git pull --quiet --ff-only
  newest="$(git rev-list --count HEAD)"
  have="$(build_of "$APP")"
  if [ "$have" = "$newest" ] && [[ "$others" != [yY]* ]]; then
    FINISHED=yes
    echo "You already have the newest version, build $newest."
    return
  fi

  echo "Backing up your settings and build $have to $KEEP."
  mkdir -p "$KEEP"
  backup="$KEEP/$(date +%Y%m%d-%H%M%S)"
  defaults export "$REAL" "$backup"
  before="$(cities_in "$backup")"
  if [ -d "$APP" ] && [ ! -f "$KEEP/Skyline-build-$have.zip" ]; then
    ditto -c -k --keepParent "$APP" "$KEEP/Skyline-build-$have.zip"
  fi

  echo "Building build $newest. This takes several minutes."
  if [[ "$others" == [yY]* ]]; then ./build-app.sh --publish; else ./build-app.sh; fi

  sleep "${SKYLINE_UPDATE_PAUSE:-5}" # Skyline has opened by now and read its cities
  defaults export "$REAL" "$backup-after"
  after="$(cities_in "$backup-after")"
  rm -f "$backup-after"
  FINISHED=yes
  echo
  echo "Skyline build $(build_of "$APP") is on this Mac."
  if [ "$after" -lt "$before" ]; then
    echo "CHECK THIS: you had $before cities and now there are $after. Your old settings are in $backup."
    echo "Paste this into your Claude chat before you change anything."
  else
    echo "All $after of your cities are there."
  fi
  if [[ "$others" == [yY]* ]]; then echo "Your other Macs update themselves once iCloud Drive brings them the new version."; fi
  if [ ! -e "$HOME/Desktop/Update Skyline.command" ] && ln -s "$PWD/Update Skyline.command" "$HOME/Desktop/Update Skyline.command" 2>/dev/null; then
    echo "Next time, just double-click Update Skyline on your Desktop."
  fi
}

main "$@"; exit
