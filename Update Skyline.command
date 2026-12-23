#!/bin/bash
# Updates Skyline on the MacBook Neo, and on your other Macs if you say so. Double-click it, or run it in Terminal.
# It gets the newest version from GitHub, backs up your settings and the app you have now, then builds the new
# version and installs it here. Answer y, and once that version has opened with all of your cities, it goes to the
# other Macs through iCloud Drive.
# If this Mac has a newer build than GitHub does, it asks before going back. --allow-downgrade answers yes.
set -euo pipefail

REAL=com.briangage.Skyline
APP="${SKYLINE_INSTALL_DEST:-/Applications/Skyline.app}" # the two variables are build-app.sh's own test hooks
PLISTBUDDY="${SKYLINE_PLISTBUDDY:-/usr/libexec/PlistBuddy}"
KEEP="$HOME/SkylinePrefsBackup"
FINISHED=""
trap '[ -n "$FINISHED" ] || printf "\nIt stopped before it finished. Paste the lines above into your Claude chat.\n"' EXIT

build_of() { "$PLISTBUDDY" -c "Print :CFBundleVersion" "$1/Contents/Info.plist" 2>/dev/null || echo none; }
cities_in() { { "$PLISTBUDDY" -c "Print :savedLocations.v1" "$1" 2>/dev/null || true; } | { grep -o '"coordinate"' || true; } | grep -c . || true; }

# Skyline writes this file about 20 seconds after it opens. The old copy can have left one for this same build, so that goes first.
wait_until_running() {
  local marker="$HOME/Library/Caches/$REAL/update-health" seconds=0
  rm -f "$marker"
  until grep -qsx "build=$1" "$marker"; do
    [ "$seconds" -lt "${SKYLINE_UPDATE_WAIT:-90}" ] || return 1
    sleep 1
    seconds=$((seconds + 1))
  done
}

# All of it is a function, so bash has read it to the end before the update replaces this file.
main() {
  local self="$0" others=n older=n problem="" have newest changes backup before after
  if [ -L "$self" ]; then self="$(readlink "$self")"; fi
  cd "$(dirname "$self")"

  if [ "$(git symbolic-ref --short -q HEAD)" != main ]; then
    echo "This copy of Skyline isn't on main, so there's nothing to update from: $PWD"
    exit 1
  fi
  # Asked first, so you can walk away while it builds.
  if [ -t 0 ]; then read -r -p "Update your other Macs too? Type y or n, then press Return: " others; fi
  if [[ "$others" == [yY]* ]]; then others=yes; fi

  echo "Getting the newest version."
  git pull --quiet --ff-only
  newest="$(git rev-list --count HEAD)"
  have="$(build_of "$APP")"
  if [ "$have" = "$newest" ] && [ "$others" != yes ]; then
    FINISHED=yes
    echo "You already have the newest version, build $newest."
    return
  fi
  if [[ "$have" =~ ^[0-9]+$ ]] && [ "$have" -gt "$newest" ]; then
    echo "WARNING: this Mac has build $have, and the newest on GitHub is build $newest. Going on puts the older one on this Mac."
    if [ "${1:-}" = --allow-downgrade ]; then
      older=y
    elif [ -t 0 ]; then
      read -r -p "Go back to build $newest? Type y or n, then press Return: " older
    else
      echo "To do it anyway, run this again with --allow-downgrade."
    fi
    if [[ "$older" != [yY]* ]]; then
      FINISHED=yes
      echo "Kept build $have. Nothing changed."
      exit 1
    fi
  fi
  if [ "$others" = yes ]; then
    changes="$(git status --porcelain)"
    if [ -n "$changes" ]; then
      echo "This copy of Skyline has changes that aren't on GitHub, so it can't go to your other Macs:"
      echo "$changes"
      exit 1
    fi
  fi

  echo "Backing up your settings and build $have to $KEEP."
  mkdir -p "$KEEP"
  backup="$KEEP/$(date +%Y%m%d-%H%M%S)"
  defaults export "$REAL" "$backup"
  before="$(cities_in "$backup")"
  if [ "$others" = yes ] && [ "$before" -eq 0 ]; then
    echo "No saved cities were found on this Mac, so there's no way to check the new version before it goes to your other Macs."
    exit 1
  fi
  if [ -d "$APP" ] && [ ! -f "$KEEP/Skyline-build-$have.zip" ]; then
    ditto -c -k --keepParent "$APP" "$KEEP/Skyline-build-$have.zip"
  fi

  echo "Building build $newest. This takes several minutes."
  ./build-app.sh

  echo "Checking that it opens with your cities."
  wait_until_running "$newest" || problem="Skyline didn't say it was running"
  defaults export "$REAL" "$backup-after"
  after="$(cities_in "$backup-after")"
  rm -f "$backup-after"
  if [ "$after" -lt "$before" ]; then problem="you had $before cities and now there are $after"; fi
  echo
  echo "Skyline build $(build_of "$APP") is on this Mac."
  if [ -n "$problem" ]; then
    FINISHED=yes
    echo "CHECK THIS: $problem. Your old settings are in $backup."
    if [ "$others" = yes ]; then echo "This version wasn't sent to your other Macs."; fi
    echo "Paste this into your Claude chat before you change anything."
    exit 1
  fi
  echo "All $after of your cities are there."

  if [ "$others" = yes ]; then
    echo "Sending build $newest to your other Macs."
    ./scripts/publish-icloud.sh
    echo "They update themselves once iCloud Drive brings them the new version."
  fi
  FINISHED=yes
  if [ ! -e "$HOME/Desktop/Update Skyline.command" ] && ln -s "$PWD/Update Skyline.command" "$HOME/Desktop/Update Skyline.command" 2>/dev/null; then
    echo "Next time, just double-click Update Skyline on your Desktop."
  fi
}

main "$@"; exit
