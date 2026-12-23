# Skyline

A native macOS weather app (SwiftUI, macOS 15+) with an Apple-Weather-style main window **and** a
menu bar extra in one bundle. Forecasts are a weighted blend of several free models plus the official
National Weather Service forecast; radar is real NEXRAD (US) or RainViewer (global) on an
interactive MapKit map with an animated timeline. No API keys, nothing paid.

## Build / install

**The short way:** on the MacBook Neo, double-click **Update Skyline.command** (its first run puts a link to it
on the Desktop). It gets the newest `main`, backs up your settings and the installed app to
`~/SkylinePrefsBackup`, then builds and installs. Answer y and it publishes too, and the other Macs update themselves.
Nothing is published until the new version has opened on this Mac with all of your cities.

```bash
./build-app.sh            # swift build (release) → build/Skyline.app → sign (Neo leaf only) →
                          # quit that exact app → replace /Applications/Skyline.app → launch
./build-app.sh --publish # the same, then zip to iCloud Drive/Skyline/Skyline.zip
swift build && swift test # dev loop
scripts/mac-check/check.sh # before publishing: radar CPU and memory, launching, the dropdown, the on-device model
```

A plain `./build-app.sh` does not publish. Publishing is `--publish` (the default build) or
`--shared --publish` (Skyline-Releases). `--publish` refuses a dirty git tree, including untracked
files, and refuses `SKYLINE_BUILD_NUMBER`. `--publish --no-install` is refused for the default build:
publish runs only after that local install succeeds. The share build has no local install, so
`--shared --publish` publishes after the build. `--no-install` builds only. `--no-zip` installs
locally and does not zip. `--native` skips the universal arm64+x86_64 attempt.

The app is signed with a self-signed certificate already in the build Mac's login keychain ("Skyline Local
Signing"; no Developer ID). `build-app.sh` signs only the MacBook Neo leaf
(`54F905943CCCFD406F9E8CE0089B192DCA6B7F30`). The retired M1 Max leaf
(`7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6`) is refused even when that certificate is the one named
"Skyline Local Signing" in the keychain. Builds from the same certificate share a designated
requirement, so Location permission survives those updates. The Neo certificate is a different identity
from the M1, so the first Neo-signed build asks for Location again.

To rotate the signing certificate: (1) add the new leaf to the baked allow-list in a build that is still
signed by the current leaf; (2) publish that build; (3) wait until every copy reports that build;
(4) switch signing to the new leaf; (5) drop the old leaf in a later build. Before relying on the Neo
leaf, export it to an offline `.p12` with a passphrase, stored outside this repo and outside any iCloud
release folder, and record the certificate's expiry date. That export is manual. No script in this
repo touches the keychain or the private key.

### Installing and updating on other Macs (the easy way)

`./build-app.sh --publish` on the build Mac (Brian's MacBook Neo) puts `Skyline.zip`, `Install Skyline.command`,
`VERSION.txt` and `Skyline.version` in iCloud Drive/Skyline (`scripts/publish-icloud.sh`; a stale
`Skyline.app` or `install.sh` there is moved to `~/Skyline-iCloud-backup/`).

On any Mac: open iCloud Drive › Skyline in Finder and double-click **Install Skyline.command**. The first
time on a Mac, if macOS says it can't be opened, right-click it › Open › Open (once). It downloads the
zip from iCloud if needed, checks the signature (same check as `install-verified.sh`), quits Skyline,
replaces /Applications/Skyline.app, relaunches it and prints the installed build. If the zip holds an older
build than the Mac has, it says so and asks first. Later updates: the app's own "Update Skyline…", or the
.command again.

If it says the app isn't signed by the expected certificate, don't open anything in that folder. Someone may
have changed it. Run **Update Skyline.command** on the build Mac instead: it builds from GitHub and can publish again.

Note: the .command itself lives in iCloud, so whoever can edit that folder could change it (the zip's
signature check can't protect a modified installer). It's Brian's own iCloud; for the strict path use
a local copy of `install-verified.sh` as below. Without the .command, one command, once:

```bash
T=$(mktemp -d) && ditto -x -k ~/Library/Mobile\ Documents/com~apple~CloudDocs/Skyline/Skyline.zip "$T" && codesign --verify --strict --deep -R="identifier \"com.briangage.Skyline\" and certificate leaf = H\"54F905943CCCFD406F9E8CE0089B192DCA6B7F30\"" "$T/Skyline.app" && bash "$T/Skyline.app/Contents/Resources/install-verified.sh" "$T/Skyline.app"
```

It unzips to a temp folder, checks the app is signed by the Neo build-Mac certificate (the hash is in
the command, so a swapped zip is refused), then runs the verified installer that ships inside the app.

After that, updates are a menu item: **Skyline › Update Skyline…** (also in Settings › Sync & updates).
It reads `Skyline.version`, and when iCloud has a newer build it asks, then runs the installer bundled
in the installed (signed) app: signature check, refuses anything not newer, replaces
`/Applications/Skyline.app` and relaunches. Skyline also checks by itself, and installs a newer build when none of
its windows are open. After that kind of update it opens without a window. Location permission carries over between
builds signed by the same certificate.

Skyline stays open until the new copy has passed every check. If something fails after it closes, the installer puts
the old copy back, opens it, and Skyline says why: in an alert if you asked for the update, or in the dropdown and
Settings if it was automatic. It doesn't try the same build again right away.

### Installing on other Macs (verified script, manual)

The iCloud zip is only a transport: anyone who can edit that folder could swap it. So other Macs install
with `scripts/install-verified.sh`, which unzips to a temp folder, checks the app is signed by the Neo
build-Mac certificate (`identifier "com.briangage.Skyline" and certificate leaf = H"54F905943CCCFD406F9E8CE0089B192DCA6B7F30"`),
and only then replaces `/Applications/Skyline.app` and clears quarantine. Anything else (ad-hoc, the
retired M1 leaf, re-signed, modified) is refused and nothing is touched.

One-time setup per Mac. Copy the script there **outside iCloud** (AirDrop, USB stick or `scp`), then:

```bash
mkdir -p ~/bin && cp install-verified.sh ~/bin/skyline-install && chmod +x ~/bin/skyline-install
```

After each new build has synced:

```bash
~/bin/skyline-install                      # from iCloud Drive/Skyline/Skyline.zip
~/bin/skyline-install --verify-only ~/Downloads/Skyline.zip   # check only
~/bin/skyline-install --allow-downgrade    # put an older build back without being asked
```

It says which build this Mac has and which one it's installing. An older one goes in only if you answer y, or pass
`--allow-downgrade` when there's nobody to ask. Skyline's own updates never go back to an older build.

The trusted certificate hash is `CERT_SHA1_NEO` (`54F905943CCCFD406F9E8CE0089B192DCA6B7F30`, MacBook Neo)
in `scripts/install-verified.sh`. `CERT_SHA1_M1` (`7e4d9f1dc62e5fc81f7d9c2b3f882a9eb15a28d6`) is still
named there so the retired M1 Max leaf stays visible, and it is not in the allow-list. The same two
hashes are in `build-app.sh`, which signs only the Neo leaf and refuses the M1 leaf. A new certificate
is added to the allow-list in a build still signed by the current leaf, that build is published, and
only then does signing switch. The old leaf is dropped later. The Neo identity should be exported once
to an offline `.p12` (passphrase, outside the repo and outside any iCloud release folder) and its
expiry date recorded. That step is manual.
`build-app.sh` no longer puts an `install.sh` into iCloud Drive; an old one left there is unverified,
so delete it by hand and don't run it.

## Architecture

```
Sources/SkylineCore/      Foundation-only, Sendable, fully unit-tested (also builds on Linux)
  Models/                 WeatherLocation, CurrentConditions, Hourly/DailyForecast, WeatherAlert,
                          AirQuality, WeatherReport, WeatherCondition (WMO → text/SF Symbol), Units
  Parsing/                Open-Meteo (multi-model, unixtime), NWS (points/forecast/hourly/alerts),
                          RainViewer + IEM NEXRAD frame indexes, geocoding, air quality
  Blending/               ForecastBlender (weighted consensus) + Nowcast (15-min precip text)
  Services/               HTTPClient protocol + URLSession impl, ResponseCache (disk, TTL, stale
                          fallback), Endpoints, WeatherService (actor; concurrent fetch, de-dupe)
Sources/Skyline/          macOS app (SwiftUI + MapKit + CoreLocation)
  App/                    @main App: Window "main", Settings (no separate radar window)
  Stores/                 WeatherStore (@Observable, refresh policy), RadarPlayback (timeline)
  Radar/                  RadarMapView (MKMapView + one CALayer per frame), RadarImageCache
                          (URLCache, over-zoom crop/upscale beyond native zoom)
  Views/                  Sidebar, detail (hero, hourly, 10-day, tiles), module detail panels, alerts, radar, menu bar
  Support/                LocationProvider, WindowVisibilityReader, formatting & palettes
Tests/SkylineCoreTests/   XCTest with real fixture JSON captured from each API
```

## Data sources and why

| Need | Source | Why |
| --- | --- | --- |
| Global forecast | **Open-Meteo** `/v1/forecast` with `models=best_match,gfs_hrrr,ecmwf_ifs025,gfs_seamless,icon_seamless` | Free, no key, one request returns several models side by side. |
| US official forecast | **NWS api.weather.gov** `/points` → `/forecast` + `/forecast/hourly` | Forecaster-edited National Blend of Models, bias-corrected locally. Requires a User-Agent with a contact: `Skyline/1.0 (Brian.gage@gmail.com)` is sent to api.weather.gov and api.met.no; every other host gets plain `Skyline/1.0` (`URLSessionHTTPClient.userAgent(for:)`). |
| Alerts | NWS `/alerts/active?point=` | Authoritative US warnings/watches. |
| Next-2-hours precip | Open-Meteo `minutely_15` | HRRR 15-minute data in the US. |
| Air quality | Open-Meteo Air Quality (CAMS) | Free US AQI, PM2.5, ozone. |
| Search | Open-Meteo geocoding | Free, includes time zones. |
| Radar (US) | **Iowa Environmental Mesonet NEXRAD N0Q** tiles | NOAA radar mosaic at ~1 km, 5-minute frames, sharp to zoom 10+. |
| Radar (global) | **RainViewer** public tiles | Worldwide composite; free tier limits zoom to 7 (Skyline over-zooms). |

### Blending (`ForecastBlender`)

Weighted consensus with a short-range specialist. Averaging independent models beats any single model
on average; weights let the better sources count more:

| Source | Weight |
| --- | --- |
| NWS (US only) | 2.5 |
| NOAA HRRR (US only) | 3.0 up to 18 h, fading linearly to 0.5 at 36 h (data ends ~48 h) |
| Open-Meteo best_match | 2.0 |
| ECMWF IFS | 1.5 |
| GFS, ICON | 1.0 each |

Numeric fields (temperature, apparent temperature, precip probability/amount, wind, humidity, UV) are
weighted means of whichever sources have a value for that hour/day. Daily highs/lows map NWS daytime
periods to that day's high and the preceding night's period to the low. Categorical fields (weather code)
come from the best single source (HRRR for the first 18 h, otherwise best_match) and are then reconciled
with the blended precipitation numbers so the icon agrees with the percentages. The spread between sources
is kept and shown as a "Confidence" tile and per-day "model spread".

## Performance

* No continuous animations anywhere; backgrounds are static gradients.
* One refresh loop (`Task.sleep` with 90 s tolerance so macOS can coalesce timers), default every 15 min.
  It refreshes only the menu-bar location unless the main window is actually visible (occlusion-aware);
  also refreshes after wake.
* All API responses are cached on disk with TTLs (forecast 10 min, NWS 15 min, alerts 5 min, NWS point
  metadata 7 days); stale cache is served when offline. Concurrent requests for a location are de-duplicated.
* Radar: frame timer exists only while playing **and** the main window is visible and not occluded,
  and only after every frame's tiles are prefetched. Frames cross-fade by animating CALayer opacity on
  the GPU; tiles are decoded once into memory (disk URLCache behind it) and never re-downloaded per frame.
  Collapsing the expanded map pauses playback, so the inline map tile is idle by default.
* A paused map downloads and keeps one scan. Play, or a drag on the timeline, fetches the rest of the loop
  two scans at a time. 45 s after the last of either, or after the window is hidden, only the scan on screen
  stays. Scans are shared between maps and kept for the way back to a city (16 MB in memory, more on disk).
* In a wide window one `MKMapView` (about 100 MB) is kept from city to city and moved.
* The forecast-accuracy history (45 days) is read in the background after launch. Until it is there the
  forecast uses the weights saved last time.

## Radar design

The radar lives inline as Apple-Weather-style map module. Click it (or the expand button, the toolbar
map button, or ⇧⌘M) and it grows in place to fill the detail area with a matched-geometry spring;
Esc or the collapse button shrinks it back. The expanded map has pan/zoom, a source picker, opacity,
a legend, play/pause (Space) and a timeline scrubber; the tile has a compact play button and time.

Why not `MKTileOverlay`: re-alpha-ing or swapping tile overlays makes MapKit re-request and redraw
tiles, which flashes blank tiles. Instead a click-through layer view sits over the `MKMapView` with
one `CALayer` per frame (tile sublayers positioned in MapKit map points). On pan the existing tile
layers just move; on zoom the old zoom level's tiles stay up (scaled) until the new level is complete.
A new set of scans (every ~5 min) is built hidden and swapped in only once loaded.

### How the radar is painted

In the US the picture is drawn on device from the radar data itself, not from pre-coloured tiles:
the nearest site's NEXRAD Level II lowest tilt (250 m gates) and, for the national view, the NOAA MRMS
0.01° composite. `Level2Renderer` and `MRMSRenderer` (`SkylineCore/Radar/RadarFieldRenderer.swift`)
paint one bitmap for the visible map plus a 20 % margin:

* **Every pixel is filtered over its own footprint.** Smooth (the default) weighs nearby gates or
  cells with a tent kernel: bilinear interpolation when zoomed in, an alias-free average when zoomed
  out. Raw uses each gate's exact coverage of the pixel, so gates keep their own values with
  anti-aliased edges. Echo coverage is tracked apart from intensity, so the edge of the rain is
  anti-aliased at about one pixel instead of blurred.
* **Level II noise is evened out before interpolation** (smooth only): each gate is averaged along the
  beam over about one azimuth-bin width, then 1-2-1 across radials, so gate noise doesn't stretch into
  streaks. A narrow beam blockage (a run of radials 15 dB+ under their neighbourhood, at most 4° wide;
  KOKX loses about 305.5°–307.5°) is filled across from both sides.
* **Resolution follows the zoom.** The bitmap uses the screen's backing scale while the data is finer
  than a point, and one pixel per point once a gate or cell is bigger than a point. A settled zoom
  that changes the needed resolution, or a pan past the margin, paints again; a pinch scales the
  current picture with linear filtering until it settles. While the loop is moving, the bitmap is
  also held to one pixel per point and 1.6 million pixels, and those frames are kept (about 80 MB
  for a full loop). Pausing paints the frame on screen at the full cap again. 45 s after the last play
  or scrub, only the scan and the picture on screen are kept.
* **Off the main thread.** Rows are painted on every core, one frame at a time (Level II about 80 ms
  for a full Retina window on a 4-core Linux VM; the MRMS regional view about 15 ms). The next frame
  is painted ahead only when it is not already cached, so a second pass over the loop is a swap.
* **One colour ramp** (`RadarPalette`) for Level II, MRMS, the legend and the IEM placeholder tiles,
  made for the dark map: echo under 5 dBZ (clear air, clutter) stays off the map, light rain fades in
  through alpha, and a heavier echo is never darker or fainter than a lighter one. Snow (MRMS
  PrecipFlag) has its own ramp that starts lower and turns white rather than dark blue. The light map
  has its own rain and snow ramps, which skip the yellows and whites that vanish on a light basemap.
  A frame painted before its snow and hail mask downloads is painted again once the mask arrives.

IEM tiles remain the placeholder until a sweep or field decodes, and the fallback when one doesn't;
they are repainted into the same ramp. Smoothing is saved as `radarSmoothing.v2` (default Smooth).


## Radar and forecast extras (batch 5)

* **Future radar.** In the US (NEXRAD), the loop continues past "Now" with up to 2 h of NOAA HRRR
  simulated reflectivity from the Iowa Environmental Mesonet. Those frames are labelled "+N min ·
  Forecast", outlined in purple, and marked on the timeline; the legend says they're a model. Toggle:
  "Future radar (model)" in the radar options (saved as `radarFuture`, default off; HRRR REFP precip type).
* **Rainfall totals.** The expanded radar's Layer picker (US only) swaps the loop for MRMS 1-hour or
  24-hour rainfall totals (radar + gauges, IEM tiles), with a legend in your precipitation unit.
* **Outside the US** (decided by a border outline and the saved country, so Toronto, Windsor or Juárez
  aren't treated as US): RainViewer radar, no NWS requests, no HRRR. A 404 from NWS `/points` is
  remembered for a week so a border point isn't asked again every refresh.
* **Severe-storm outlook.** For the lower 48, the SPC Day 1/2 categorical outlook at your point shows
  under the big temperature ("Slight risk of severe storms today (level 2 of 5)") from Marginal up, and
  in the briefing line.
* **Snow.** Snowfall totals from the models are blended; snow days show the expected total in the 10-day
  list, and the rain/snow icon follows the blended snow-to-water ratio and temperature (NWS wording wins
  where it exists).
* **Model comparison.** "Model Comparison" (below Forecast Confidence) charts each model's next 48 h of
  temperature, NWS dashed, the Skyline blend in white. A Best Match that copies GFS/HRRR is one line.

## Menu-bar dropdown

Current conditions with feels-like and high/low, any alert (click for the full text), the day's headline,
when rain is next expected (with the 2-hour curve when it's close), the next 6 hours with rain chances,
a 3 × 2 grid (wind and gusts, humidity and dew point, UV, air quality, next sunrise/sunset, pressure),
5 days, and your other cities. Cards use Liquid Glass (`glassEffect`) on macOS 26+ and a frosted
material on older systems. It's drawn only while open: nothing animates and nothing runs while hidden.
The details scroll only when they're taller than the screen (`FitOrScroll`, a pure layout).

## Widgets, Shortcuts and quitting (batch 6)

- **Widgets** (small / medium / large): current conditions, next-2-hours rain line, 6-hour strip and
  5-day list. Add them from the desktop or Notification Center widget gallery ("Skyline"). The widget is
  a sandboxed extension with no network access: the app writes
  `~/Library/Application Support/com.briangage.Skyline/Widget/widget-snapshot.json` (menu-bar city)
  whenever data changes and asks WidgetKit to reload; the widget may only read that folder. Data older
  than 2 hours shows "Updated N ago" in orange; with no snapshot it says "Open Skyline to load the forecast".
- **Shortcuts / Siri / Spotlight**: "Get Skyline Weather", "Will It Rain Soon", "Show Skyline Radar",
  each with an optional City. Phrases: "Will it rain in Skyline", "Skyline forecast", "Show Skyline radar".
  `build-app.sh` generates the App Intents metadata (SwiftPM doesn't), from the compiler's const values
  plus `appintentsmetadataprocessor`.
- **Global hotkey**: Settings › "Open the menu-bar forecast with ⌃⌥W from any app" (off by default;
  Carbon hot key, no Accessibility permission).
- **Quitting**: closing the window or ⌘Q closes the window and leaves Skyline in the menu bar (the map
  and radar are torn down as before). "Quit Skyline" in the dropdown, Skyline › Quit Skyline Completely
  (⌥⌘Q), the Dock menu's Quit and logout really quit. Reopen with the dropdown's window button, the Dock
  icon, or by launching Skyline again. Works the same with "Show in Dock" off.

## Notifications and Focus

Extreme warnings are sent as *time-sensitive*. Without Apple's critical-alerts entitlement (which needs
a Developer ID and Apple's approval, and which Skyline does not request) macOS lets a time-sensitive
notification through Focus **only if** you allow it: System Settings › Notifications › Skyline › "Allow
time-sensitive notifications", and in each Focus, Skyline (or time-sensitive notifications) must be
allowed. With the self-signed build this may not be offered at all; nothing can break through "Do Not
Disturb" silently. Treat Skyline as a convenience, not your only warning source.

## Synced cities and settings

Saved cities and the settings worth keeping (units, clock, refresh interval, menu-bar city, notification
choices) sync through **iCloud Drive/Skyline/sync.json** to every Mac on the same Apple Account. iCloud
key-value storage would need an entitlement that only a paid developer account can sign, so a plain
file in iCloud Drive is the transport (the app isn't sandboxed, so it can read and write there).

- **Merging, not overwriting** (`SyncDocument`, tested in `PolishTests` and `SyncTwoMacsTests`): a city stays
  unless it was removed later than it was last added or changed; removals carry a date so they reach the
  other Macs (kept 180 days); settings are last-writer-wins per key. A city removed on one Mac and added back
  on another keeps its place in the list. The first launch of this build on each Mac counts all its cities as
  added "now", so existing cities from every Mac are merged and none are lost.
- **A new Mac** starts with New York so its window isn't empty. That city isn't synced until you do something
  with it there (pick it in search, pin it to the menu bar, turn on its notifications), and it makes way when
  your own cities arrive (`StarterCity`).
- **Never clobbers:** if the file exists but iCloud hasn't downloaded it yet, Skyline waits rather than
  writing only its own cities.
- **Cost:** no timers or file watchers. It writes ~2 s after a change and checks the file's date when the
  app becomes active, after wake and on each forecast refresh.
- Per-Mac on purpose: My Location, the selected city, window state, notification history and caches.
- Settings › Sync & updates shows when it last synced (or why it can't) and has Sync Now.

## Privacy, security and hardening (batch 7)

- **Known hosts only.** Every request (forecast, alerts, radar tiles, SPC) goes through one allowlist of
  HTTPS hosts (`KnownHosts`): Open-Meteo, api.weather.gov, Iowa Mesonet, SPC, RainViewer and NOAA MRMS
  precipitation type (AWS Open Data / NCEP). MRMS is a NOAA product; use of it is not an endorsement by NOAA. A redirect
  or a tampered NWS link to anywhere else fails with `disallowedHost` before anything is sent. Cookies are off.
- **Hardened runtime.** The app is signed with `--options runtime` and `Resources/Skyline.entitlements`
  (location only). The widget keeps its own sandbox entitlements.
- **Stored on this Mac only:** saved cities, the forecast cache and the accuracy history in
  `~/Library/Application Support/Skyline`. Settings › Privacy & Energy shows this, has *Reset Accuracy
  Data…*, the request count / rate and average CPU since launch, and the last widget error, if any.
- **Accepted risk (L29):** the widget snapshot in the shared app-group container is readable by other
  processes running as the same user. It holds only a city name and the current forecast, no
  coordinates history or account data. Security accepted this; no encryption is planned.
- **My Location:** results for an old fix are dropped once you move; after 30 s without a fix the
  sidebar says so instead of spinning forever.

## QA and measurement hooks (hidden launch arguments)

`scripts/app-checks.sh` runs the quit, hotkey and stress hooks against the installed app and prints one
PASS/FAIL line each (`scripts/app-checks.sh 60` for a 60 s stress run).

All are inert unless passed on the command line (`open -a Skyline --args -Hook value`, or the binary
directly); none is settable from the UI.

| Hook | Effect |
|---|---|
| `-SkylineOpenRadar YES` | Expand the radar at launch |
| `-SkylinePlayRadar YES` | Start radar playback at launch |
| `-SkylineStressTest <s>` / `-SkylineStressSeed <n>` / `-SkylineStressQuit YES` | In-process radar stress test; quit when done |
| `-SkylineQuitKeyTest YES` | Sends ⌘Q through Skyline's own menu, checks the window closed and the app stayed in the menu bar, reopens, logs `[quit-test] PASS/FAIL`, quits |
| `-SkylineSearchTypeTest YES` | Types "bos" into the city search field (in-process, at launch, after ⌘Q + reopen and after the dropdown), logs `[search-test] PASS/FAIL` to stdout and `~/Library/Logs/skyline-search-test.txt`, quits |
| `-SkylineShowDropdown <s>` | Opens the dropdown panel after N s and keeps it open; logs `[dropdown] window=N` for `screencapture -l N` |
| `-SkylineSyncFile <path>` | Sync through this file instead of iCloud Drive (two-Mac tests on one Mac) |
| `-SkylineHotkeyTest YES` | Calls the global-hotkey handler in-process, checks the dropdown opened, logs `[hotkey-test] PASS/FAIL`, quits |
| `SkylineWidget --selftest` (in the appex) | Prints the snapshot path, city, age and whether it runs sandboxed |
| `-SkylineScrollTest YES` | Scroll-position preservation check (`[scrolltest]`) |
| `-SkylineHitTest YES` | Map ignores scroll over the forecast column (`[hittest]`) |
| `-SkylineScrollToCard outlook\|notes\|models` | Scroll the forecast column to that card after ~3 s |
| `-SkylineMenuMaxHeight <pt>` | Cap the menu-bar dropdown height (overflow/scroll check) |
| `-SkylineOpenModule <name>` | Open a module detail at launch |
| `-SkylineCloseMainWindowAfter <s>` | Close the main window after N s (menu-bar-only measurement) |
| `-SkylineWindowSize WxH` | Main window size for measurements |
| `-SkylineSnapshotMenu <path>` | Render the menu-bar label to a PNG |
| `-SkylineNotifyPreview YES` | Print the notification plan (all kinds on); nothing is sent or remembered |
| `-SkylineSimulateOffline YES\|cold` | Network always fails: `YES` keeps the disk cache (stale banner), `cold` starts empty (error states) |
| `-SkylineNowcastScrub <min>` | Pre-select a point on the next-hour rain chart (screenshot) |
| `-SkylineDemoRain YES` / `-SkylineDemoAlert YES` / `-SkylineDemoAccuracy YES` | Synthetic rain, alert or accuracy data for screenshots |
| `-SkylineLogLayout YES` | Log detail-area width and layout switches |
| `-SkylineTileBudget <n>` / `-SkylineDecodedCacheMB <n>` | Radar memory experiments (tile budget per map, decoded-tile cache) |
| `-SkylinePrecipType NO` | Turn precipitation-type colours off and hide the toggle. Does not write the user's setting |


## Modules

Tapping the hourly or 10-day module, a day row, or a tile opens an in-window detail panel (Apple's
module expansion): a 10-day picker, a Swift Charts hourly chart for that metric, and a summary. The
Confidence module shows each source's high/low and its blend weight for the chosen day. Launch
arguments for QA screenshots: `-SkylineOpenRadar YES`, `-SkylineOpenModule <conditions|uv|wind|…>`.
Radar stress test (in-process, no synthetic input): `-SkylineOpenRadar YES -SkylineStressTest <seconds>
-SkylineStressQuit YES` expands/collapses, plays/pauses, scrubs, zooms and changes opacity, logging
`[stress]` progress and memory to stdout. Overscan hit-test: `-SkylineHitTest YES` (wide layout)
checks the map ignores scroll over the forecast column (`[hittest] … PASS|FAIL`). The radar opacity slider (card and expanded map) is saved
as `radarOpacity.v3` (default 80 %, adjustable 5–100 %; light echoes are already translucent in the colour ramp); the
radar is drawn with normal (source-over) compositing under MapKit's place names on the standard dark map, or the light one
(`radarMapStyle.v1`, default dark). The idle radar keeps only the shown frame in
memory; the whole loop is loaded when you press Play or scrub (Play during loading is queued: "starts at 100 %").
Failed radar tiles are retried after a back-off, after wake and when the network returns. With the main window closed,
its content (map, radar, background) is torn down and only the menu-bar location refreshes, every 30 min or more.
* CoreLocation uses one-shot `requestLocation()` at kilometre accuracy, not continuous updates.
