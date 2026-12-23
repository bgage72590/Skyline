import Foundation
import Testing
@testable import SkylineCore

struct ShareVariantTests {
    private let home = URL(fileURLWithPath: "/Users/brian", isDirectory: true)

    @Test func defaultIdentityAndDirectoriesMatchToday() {
        #expect(SkylineIdentity.bundleID == "com.briangage.Skyline")
        #expect(SkylineIdentity.isShareBuild == false)
        let base = URL(fileURLWithPath: "/Support", isDirectory: true)
        let caches = URL(fileURLWithPath: "/Caches", isDirectory: true)
        #expect(SkylineIdentity.verificationDirectory(identity: SkylineIdentity.defaultBundleID, base: base).path
            == "/Support/com.briangage.Skyline/verification")
        #expect(SkylineIdentity.benchmarkDirectory(identity: SkylineIdentity.defaultBundleID, base: base).path
            == "/Support/com.briangage.Skyline/verification/benchmark")
        #expect(SkylineIdentity.forecastHistoryDirectory(identity: SkylineIdentity.defaultBundleID, base: base).path
            == "/Support/com.briangage.Skyline")
        #expect(SkylineIdentity.responsesDirectory(identity: SkylineIdentity.defaultBundleID, base: caches).path
            == "/Caches/com.briangage.Skyline/responses")
        #expect(SkylineIdentity.radarTilesDirectory(identity: SkylineIdentity.defaultBundleID, base: caches).path
            == "/Caches/com.briangage.Skyline/radar-tiles")
        #expect(SkylineIdentity.updateMarkerURL(identity: SkylineIdentity.defaultBundleID, home: home).path
            == "/Users/brian/Library/Caches/com.briangage.Skyline/update-in-progress")
        #expect(WidgetSnapshot.relativeDirectory == "Library/Application Support/com.briangage.Skyline/Widget")
        #expect(SkylineIdentity.overrideSuite(for: SkylineIdentity.defaultBundleID) == "com.briangage.Skyline.synctest")
        #expect(SyncEnvironment.overrideSuite == "com.briangage.Skyline.synctest")
    }

    @Test func defaultResolveAndFeedAreUnchanged() {
        let on = SyncEnvironment.resolve(bundleIdentifier: "com.briangage.Skyline", arguments: [],
                                         home: home, iCloudAvailable: true)
        #expect(on?.fileURL?.path == "/Users/brian/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")
        #expect(on?.stateURL.path.hasSuffix("/Application Support/com.briangage.Skyline/sync-state.json") == true)
        #expect(on?.deletionsURL.path.hasSuffix("/deletions.json") == true)
        let off = SyncEnvironment.resolve(bundleIdentifier: "com.briangage.Skyline", arguments: [],
                                          home: home, iCloudAvailable: false)
        #expect(off?.fileURL == nil)
        #expect(SyncEnvironment.resolve(bundleIdentifier: "com.other.App", arguments: [],
                                        home: home, iCloudAvailable: true) == nil)
        let feed = ReleaseFeed.paths(identity: SkylineIdentity.defaultBundleID, home: home)
        #expect(feed?.zip.path == "/Users/brian/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.zip")
        #expect(feed?.version.path == "/Users/brian/Library/Mobile Documents/com~apple~CloudDocs/Skyline/Skyline.version")
        #expect(!SyncDocument.syncedSettingKeys.contains("updates.automatic.v1"))
    }

    @Test func shareResolveIgnoresSyncFileAndLeavesCanaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sync = root.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json")
        let accuracy = sync.deletingLastPathComponent().appendingPathComponent("accuracy.json")
        try FileManager.default.createDirectory(at: sync.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("sync-canary".utf8).write(to: sync)
        try Data("accuracy-canary".utf8).write(to: accuracy)
        let resolved = SyncEnvironment.resolve(
            bundleIdentifier: SkylineIdentity.shareBundleID,
            arguments: [SyncEnvironment.overrideArgument, sync.path],
            home: root, iCloudAvailable: true)
        #expect(resolved?.fileURL == nil)
        #expect(resolved?.stateURL.path.contains("com.briangage.Skyline.share") == true)
        #expect(try Data(contentsOf: sync) == Data("sync-canary".utf8))
        #expect(try Data(contentsOf: accuracy) == Data("accuracy-canary".utf8))
        let feed = ReleaseFeed.paths(identity: SkylineIdentity.shareBundleID, home: root)
        #expect(feed?.folder.lastPathComponent == "Skyline-Releases")
        #expect(ShareReleasesDirectory.validate(url: sync.deletingLastPathComponent(), fileExists: { _ in false }) == .basenameSkyline)
        #expect(ShareReleasesDirectory.validate(url: feed!.folder, fileExists: { $0.hasSuffix("sync.json") }) == .containsSync)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func destinationTable() {
        func input(id: String, path: String, symlink: Bool = false, writable: Bool = true,
                   translocated: Bool = false, readOnly: Bool = false) -> AutoUpdateDestination.Input {
            AutoUpdateDestination.Input(bundleIdentifier: id, path: path, isApp: path.hasSuffix(".app"),
                                        isSymlink: symlink, parentWritable: writable, isTranslocated: translocated,
                                        isReadOnly: readOnly, home: "/Users/brian")
        }
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID, path: "/Applications/Skyline.app"))
            == .success("/Applications/Skyline.app"))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID, path: "/Users/brian/Applications/Skyline.app"))
            == .success("/Users/brian/Applications/Skyline.app"))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.defaultBundleID, path: "/Applications/Skyline.app"))
            == .failure(.notShareIdentity))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID,
                                                   path: "/private/var/folders/x/AppTranslocation/d/Skyline.app"))
            == .failure(.translocated))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID, path: "/Applications/Skyline.app", symlink: true))
            == .failure(.symlink))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID, path: "/Applications/Skyline.app", writable: false))
            == .failure(.parentNotWritable))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID,
                                                   path: "/Users/brian/src/build-shared/Skyline.app"))
            == .failure(.destNotAllowed))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID, path: "/tmp/Skyline.app"))
            == .failure(.destNotAllowed))
        #expect(AutoUpdateDestination.resolve(input(id: SkylineIdentity.shareBundleID, path: "/Applications/Skyline.app", readOnly: true))
            == .failure(.readOnly))
    }

    @Test func downloadAndReleaseSetTable() {
        let current = UbiquitousSnapshot(exists: true, isRegularFile: true, size: 10, isUbiquitous: true, downloadStatus: "current")
        #expect(ReleaseFileReadiness.isReady(current))
        #expect(!ReleaseFileReadiness.isReady(UbiquitousSnapshot(exists: true, isRegularFile: true, size: 10, isUbiquitous: true, downloadStatus: "downloaded")))
        #expect(!ReleaseFileReadiness.isReady(UbiquitousSnapshot(exists: true, isRegularFile: true, size: 10, isUbiquitous: true, downloadStatus: "notDownloaded")))
        #expect(!ReleaseFileReadiness.isReady(UbiquitousSnapshot(exists: true, isRegularFile: true, size: 0, isUbiquitous: false, downloadStatus: nil)))
        #expect(!ReleaseFileReadiness.isReady(UbiquitousSnapshot(exists: false, isRegularFile: false, size: 0, isUbiquitous: false, downloadStatus: nil)))
        #expect(ReleaseFileReadiness.isReady(UbiquitousSnapshot(exists: true, isRegularFile: true, size: 4, isUbiquitous: false, downloadStatus: nil)))
        #expect(ReleaseSet.refusal(version: 10, running: 9, badBuild: nil, sidecarSHA: "aa", zipSHA: "AA") == nil)
        #expect(ReleaseSet.refusal(version: 10, running: 10, badBuild: nil, sidecarSHA: "aa", zipSHA: "aa") == .notNewer)
        #expect(ReleaseSet.refusal(version: 8, running: 9, badBuild: nil, sidecarSHA: "aa", zipSHA: "bb") == .notNewer)
        #expect(ReleaseSet.refusal(version: 10, running: 9, badBuild: 10, sidecarSHA: "aa", zipSHA: "aa") == .badBuild)
        #expect(ReleaseSet.refusal(version: 10, running: 9, badBuild: nil, sidecarSHA: "aa", zipSHA: "bb") == .inconsistentFolder)
    }

    @Test func gateTableCoversBothPoliciesAndAtQuit() {
        let strict = AutoUpdateGate(policy: .noVisibleWindow)
        let radar = AutoUpdateGate(policy: .radarOnly)
        #expect(strict.refusal(.init()) == nil)
        #expect(strict.refusal(.init(radarPlaying: true)) == .radarPlaying)
        #expect(strict.refusal(.init(scrubbing: true)) == .scrubbing)
        #expect(strict.refusal(.init(windowVisible: true)) == .windowVisible)
        #expect(radar.refusal(.init(windowVisible: true)) == nil)
        #expect(radar.refusal(.init(radarPlaying: true)) == .radarPlaying)
        #expect(strict.refusal(.init(dropdownOpen: true)) == .dropdownOpen)
        let now = Date(timeIntervalSince1970: 1_000)
        let open = MenuExtraGate.Snapshot(flag: true, openedAt: now, hotkeyPanelOpen: false)
        #expect(MenuExtraGate.dropdownOpen(open, now: now))
        #expect(strict.refusal(.init(dropdownOpen: MenuExtraGate.dropdownOpen(open, now: now))) == .dropdownOpen)
        let past = now.addingTimeInterval(-(MenuExtraGate.safetyTimeout + 1))
        let reading = MenuExtraGate.Snapshot(flag: true, openedAt: past, hotkeyPanelOpen: false, panel: .visible)
        #expect(MenuExtraGate.dropdownOpen(reading, now: now))
        #expect(strict.refusal(.init(dropdownOpen: MenuExtraGate.dropdownOpen(reading, now: now))) == .dropdownOpen)
        #expect(MenuExtraGate.staleness(reading, now: now) == .rearm)
        let hidden = MenuExtraGate.Snapshot(flag: true, openedAt: past, hotkeyPanelOpen: false, panel: .hidden)
        #expect(!MenuExtraGate.dropdownOpen(hidden, now: now))
        #expect(strict.refusal(.init(dropdownOpen: MenuExtraGate.dropdownOpen(hidden, now: now))) == nil)
        #expect(MenuExtraGate.staleness(hidden, now: now) == .clear)
        let unconfirmed = MenuExtraGate.Snapshot(flag: true, openedAt: past, hotkeyPanelOpen: false, panel: .unknown)
        #expect(MenuExtraGate.dropdownOpen(unconfirmed, now: now))
        #expect(MenuExtraGate.staleness(unconfirmed, now: now) == .rearm)
        let freshHidden = MenuExtraGate.Snapshot(flag: true, openedAt: now, hotkeyPanelOpen: false, panel: .hidden)
        #expect(!MenuExtraGate.dropdownOpen(freshHidden, now: now))
        let fresh = MenuExtraGate.Snapshot(flag: true, openedAt: now.addingTimeInterval(-(MenuExtraGate.safetyTimeout - 1)), hotkeyPanelOpen: false)
        #expect(MenuExtraGate.dropdownOpen(fresh, now: now))
        #expect(MenuExtraGate.staleness(fresh, now: now) == .rearm)
        let hotkey = MenuExtraGate.Snapshot(flag: false, openedAt: nil, hotkeyPanelOpen: true)
        #expect(MenuExtraGate.dropdownOpen(hotkey, now: now))
        let unknown = MenuExtraGate.Snapshot(flag: true, openedAt: nil, hotkeyPanelOpen: false)
        #expect(MenuExtraGate.dropdownOpen(unknown, now: now))
        for event in [MenuExtraGate.PanelEvent.didResignKey, .willClose, .occluded, .disappeared] {
            let cleared = MenuExtraGate.reduce(open, event, now: now.addingTimeInterval(1))
            #expect(!cleared.flag)
            #expect(cleared.openedAt == nil)
            #expect(!MenuExtraGate.dropdownOpen(cleared, now: now.addingTimeInterval(1)))
        }
        let again = MenuExtraGate.reduce(unconfirmed, .becameKey, now: now)
        #expect(again.flag)
        #expect(again.openedAt == now)
        #expect(MenuExtraGate.dropdownOpen(again, now: now))
        #expect(strict.refusal(.init(updateInFlight: true)) == .inFlight)
        #expect(strict.refusal(.init(markerPresent: true)) == .inFlight)
        #expect(strict.refusal(.init(lockPresent: true)) == .inFlight)
        #expect(strict.refusal(.init(windowVisible: true, atQuit: true, userInitiatedQuit: true)) == .windowVisible)
        #expect(strict.refusal(.init(atQuit: true, userInitiatedQuit: false)) == nil)
        #expect(strict.refusal(.init(radarPlaying: true, atQuit: true, userInitiatedQuit: true)) == .radarPlaying)
        #expect(TerminationPolicy.effects(userInitiatedQuit: true) == [.writeHealthMarker])
        #expect(TerminationPolicy.effects(userInitiatedQuit: false) == [.writeHealthMarker])
        #expect(QuitPolicy.isUserInitiatedTermination(.menuBarQuit))
        #expect(QuitPolicy.isUserInitiatedTermination(.quitCompletely))
        #expect(!QuitPolicy.isUserInitiatedTermination(.commandQ))
        #expect(!QuitPolicy.isUserInitiatedTermination(.closeButton))
        #expect(!QuitPolicy.isUserInitiatedTermination(.dockOrSystem))
    }

    @Test func scheduleAndHealthAndSweep() {
        #expect(AutoUpdateSchedule.enabled(stored: nil))
        #expect(!AutoUpdateSchedule.enabled(stored: false))
        #expect(AutoUpdateSchedule.interval == 4 * 60 * 60)
        let t0 = Date(timeIntervalSince1970: 1_000)
        #expect(AutoUpdateSchedule.shouldCheck(lastCheck: nil, now: t0, enabled: true))
        #expect(!AutoUpdateSchedule.shouldCheck(lastCheck: t0, now: t0.addingTimeInterval(100), enabled: true))
        #expect(AutoUpdateSchedule.shouldCheck(lastCheck: t0, now: t0.addingTimeInterval(AutoUpdateSchedule.interval), enabled: true))
        #expect(!AutoUpdateSchedule.shouldCheck(lastCheck: nil, now: t0, enabled: false))

        let swapped = Date(timeIntervalSince1970: 500)
        let marker = UpdateHealthMarker(build: 12, writtenAt: Date(timeIntervalSince1970: 500))
        #expect(UpdateHealthMarker.accept(marker: marker, installedBuild: 12, swappedAt: swapped))
        #expect(!UpdateHealthMarker.accept(marker: marker, installedBuild: 11, swappedAt: swapped))
        #expect(!UpdateHealthMarker.accept(marker: UpdateHealthMarker(build: 12, writtenAt: Date(timeIntervalSince1970: 499)),
                                           installedBuild: 12, swappedAt: swapped))
        #expect(UpdateHealthMarker.shouldRollBack(marker: nil, installedBuild: 12, swappedAt: swapped, timedOut: true))
        #expect(!UpdateHealthMarker.shouldRollBack(marker: marker, installedBuild: 12, swappedAt: swapped, timedOut: true))
        #expect(!UpdateHealthMarker.shouldReopenOldApp(orderlyQuit: true))
        #expect(UpdateHealthMarker.shouldReopenOldApp(orderlyQuit: false))
        let parsed = UpdateHealthMarker.parse(UpdateHealthMarker.text(build: 12, writtenAt: swapped))
        #expect(parsed?.build == 12)

        let items = [
            LaunchSweep.Item(name: ".Skyline.app.new.1", ageSeconds: 90_000),
            LaunchSweep.Item(name: ".Skyline.app.new.2", ageSeconds: 10),
            LaunchSweep.Item(name: ".Skyline.app.previous.1", ageSeconds: 90_000, bundleVersion: 11)
        ]
        #expect(LaunchSweep.namesToRemove(items: items, destinationExists: true, markerBuild: nil, runningBuild: 12)
            == [".Skyline.app.new.1"])
        #expect(LaunchSweep.namesToRemove(items: items, destinationExists: false, markerBuild: 12, runningBuild: 12)
            == [".Skyline.app.new.1"])
        #expect(LaunchSweep.namesToRemove(items: items, destinationExists: true, markerBuild: 12, runningBuild: 12)
            == [".Skyline.app.new.1", ".Skyline.app.previous.1"])
    }

    @Test func shareInstallCommandIsScrubbedAndDefaultCommandStays() {
        let made = ShareInstallCommand.make(
            kind: .preflight, installer: "/App/install-verified.sh", zip: "/Feed/Skyline.zip",
            expectBuild: 201, newerThan: 200, dest: "/Applications/Skyline.app",
            home: "/Users/brian", tmpdir: "/tmp", resultLog: "/Logs/skyline-share-update-1.txt")
        #expect(made.installerArguments.contains("--preflight"))
        #expect(made.installerArguments.contains("--expect-build"))
        #expect(made.installerArguments.contains("--newer-than"))
        #expect(!made.opensByName)
        #expect(!made.shell.contains("open -a"))
        #expect(made.environment.keys.sorted() == ["HOME", "PATH", "SKYLINE_INSTALL_DEST", "TMPDIR"])
        #expect(made.environment["PATH"] == ShareInstallCommand.fixedPATH)
        #expect(made.environment["SKYLINE_INSTALL_DEST"] == "/Applications/Skyline.app")
        let automatic = ShareInstallCommand.make(
            kind: .automatic, installer: "/i", zip: "/z", expectBuild: 2, newerThan: 1,
            dest: "/d", home: "/h", tmpdir: "/t", resultLog: "/l/skyline-share-autoupdate-q.txt")
        #expect(!automatic.installerArguments.contains("--no-relaunch"))
        #expect(automatic.shell.contains("mv -f '/l/skyline-share-autoupdate-q.txt.partial' '/l/skyline-share-autoupdate-q.txt'"))
        let manual = ShareInstallCommand.make(
            kind: .manual, installer: "/i", zip: "/z", expectBuild: 2, newerThan: 1,
            dest: "/d", home: "/h", tmpdir: "/t", resultLog: "/l/skyline-share-update-m.txt")
        #expect(manual.shell.contains("mv -f"))
        #expect(ShareInstallCommand.isShareFailureLogName("skyline-share-update-m.txt"))
        #expect(!ShareInstallCommand.isShareFailureLogName("skyline-update-m.txt"))
        #expect(!ShareInstallCommand.isShareFailureLogName("skyline-share-update-m.txt.partial"))
        #expect(!ShareInstallCommand.isShareFailureLogName("skyline-share-autoupdate-m.txt"))
        #expect(InstallCommand.shownToUser("skyline-update-m.txt", identity: SkylineIdentity.defaultBundleID))
        #expect(!InstallCommand.shownToUser("skyline-share-update-m.txt", identity: SkylineIdentity.defaultBundleID))
        #expect(ShareInstallCommand.lockName == "skyline-share-install.lock")
        #expect(ShareInstallCommand.logPrefix == "skyline-share-update-")
        for kind in [ShareInstallCommand.Kind.automatic, .manual, .preflight] {
            let shell = ShareInstallCommand.make(
                kind: kind, installer: "/i", zip: "/z", expectBuild: 2, newerThan: 1,
                dest: "/d", home: "/h", tmpdir: "/t", resultLog: "/l/skyline-share-update-x.txt").shell
            #expect(!shell.contains("open "))
            #expect(!shell.contains("open -a"))
            #expect(!shell.contains("--no-relaunch"))
        }
        #expect(!manual.installerArguments.contains("--no-relaunch"))
        #expect(!made.installerArguments.contains("--no-relaunch"))
    }

    @Test func shareLaunchDoesNotReadBrianUpdateLogs() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("Sources/Skyline/App/SkylineApp.swift"), encoding: .utf8)
        let lines = app.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let calls = lines.indices.filter { lines[$0].contains("showUpdateResultIfNeeded()") }
        #expect(calls.count == 1)
        let idx = try #require(calls.first)
        #expect(!lines[idx - 1].contains("#if"))
        #expect(InstallCommand.shownToUser("skyline-update-1.txt", identity: SkylineIdentity.defaultBundleID))
        #expect(!InstallCommand.shownToUser("skyline-share-update-1.txt", identity: SkylineIdentity.defaultBundleID))
        #expect(!InstallCommand.shownToUser("skyline-autoupdate-1.txt", identity: SkylineIdentity.defaultBundleID))
        #expect(InstallCommand.shownToUser("skyline-share-update-1.txt", identity: SkylineIdentity.shareBundleID))
        #expect(!InstallCommand.shownToUser("skyline-share-autoupdate-1.txt", identity: SkylineIdentity.shareBundleID))
        #expect(!InstallCommand.shownToUser("skyline-update-1.txt", identity: SkylineIdentity.shareBundleID))
    }

    @Test func attributionCopyIsPinned() throws {
        #expect(DataSourceCopy.copyright.contains(DataSourceCopy.metNorwayCopyright))
        #expect(DataSourceCopy.settingsSentence.contains("MET Norway is a display fallback when Open-Meteo is down"))
        #expect(!DataSourceCopy.settingsSentence.contains("measurement only"))
        #expect(!DataSourceCopy.settingsSentence.contains("do not change the displayed forecast"))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = try String(contentsOf: root.appendingPathComponent("Resources/Info.plist"), encoding: .utf8)
        #expect(plist.contains(DataSourceCopy.metNorwayCopyright))
        let settings = try String(contentsOf: root.appendingPathComponent("Sources/Skyline/Views/SettingsView.swift"), encoding: .utf8)
        #expect(settings.contains("DataSourceCopy.settingsSentence"))
        #expect(!settings.contains("measurement only"))
    }

    @Test func secondLoadDoesNotRewriteBenchmarkFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let frozen = Date(timeIntervalSince1970: 1_800_000_000)
        try write([MetarObservationRecord(loc: "nyc", stationID: "KNYC", time: frozen, temperatureC: 1, windKmh: nil, wet: false)],
                  name: "metars.jsonl", dir: dir)
        let first = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { frozen })
        _ = await first.metarCount(for: "nyc")
        let before = try snapshot(dir)
        let second = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { frozen })
        _ = await second.metarCount(for: "nyc")
        let after = try snapshot(dir)
        for name in before.keys {
            #expect(before[name]?.sha == after[name]?.sha, "sha \(name)")
            #expect(before[name]?.mtime == after[name]?.mtime, "mtime \(name)")
        }
        for required in ["training.jsonl", "met-pending.jsonl", "global.json", "metars.jsonl"] {
            #expect(before[required] != nil)
        }
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func agedRowsAreRewrittenSmaller() async throws {
        let dir = try freshDir()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let aged = now.addingTimeInterval(-50 * 86400)
        let rows = [
            MetarObservationRecord(loc: "nyc", stationID: "KNYC", time: aged, temperatureC: 1, windKmh: nil, wet: false),
            MetarObservationRecord(loc: "nyc", stationID: "KNYC", time: now, temperatureC: 2, windKmh: nil, wet: false)
        ]
        try write(rows, name: "metars.jsonl", dir: dir)
        let before = try Data(contentsOf: dir.appendingPathComponent("metars.jsonl")).count
        let store = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { now })
        #expect(await store.metarCount(for: "nyc") == 1)
        let after = try Data(contentsOf: dir.appendingPathComponent("metars.jsonl")).count
        #expect(after < before)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func inMemoryPruneMatchesRetentionCapAndDST() async throws {
        let dir = try freshDir()
        // Issued before the DST-fix ship date, and `now` stays inside the 45-day retention window
        // so the age filter keeps the rows and the DST scrub is what removes the duplicate day.
        let issued = ForecastSampler.dstFixShipDate.addingTimeInterval(-10 * 86400)
        let now = issued.addingTimeInterval(20 * 86400)
        var metars: [MetarObservationRecord] = (0..<4_001).map { i in
            MetarObservationRecord(loc: "nyc", stationID: "KNYC",
                                   time: now.addingTimeInterval(TimeInterval(-i)),
                                   temperatureC: Double(i), windKmh: nil, wet: false)
        }
        metars.append(MetarObservationRecord(loc: "nyc", stationID: "KNYC",
                                             time: now.addingTimeInterval(-60 * 86400),
                                             temperatureC: 0, windKmh: nil, wet: false))
        let day0 = issued
        let day1 = issued.addingTimeInterval(86400)
        let issues = [
            DailyForecastIssue(loc: "nyc", issued: issued, localDay: day0, timeZoneIdentifier: "UTC", highs: ["blend": 1], lows: ["blend": 0]),
            DailyForecastIssue(loc: "nyc", issued: issued, localDay: day1, timeZoneIdentifier: "UTC", highs: ["blend": 2], lows: ["blend": 0]),
            DailyForecastIssue(loc: "nyc", issued: issued, localDay: day1, timeZoneIdentifier: "UTC", highs: ["blend": 3], lows: ["blend": 0])
        ]
        let training = [
            TrainingRow(loc: "nyc", localDay: day0, target: .dailyHigh, sumE: 1, n: 1),
            TrainingRow(loc: "nyc", localDay: day1, target: .dailyHigh, sumE: 1, n: 1)
        ]
        try write(metars, name: "metars.jsonl", dir: dir)
        try write(issues, name: "daily-issues.jsonl", dir: dir)
        try write(training, name: "training.jsonl", dir: dir)
        let store = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { now })
        #expect(await store.metarCount(for: "nyc") == 4_000)
        let keptIssues = await store.dailyIssues(for: "nyc")
        let expected = ForecastSampler.scrubDSTSkewedDailyIssues(issues).kept
        #expect(keptIssues.count == expected.count)
        #expect(keptIssues.count == 1)
        let rows = await store.trainingRows(for: "nyc", target: .dailyHigh)
        #expect(rows.count == 1)
        #expect(rows.first?.localDay == day0)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func sizeCeilingStillTrimsHourly() async throws {
        let dir = try freshDir()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pair = BenchmarkHourlyPair(loc: "nyc", issued: now, valid: now, kind: .skyline, forecastC: 1, observedC: 1)
        let encoded = try jsonLine(pair)
        var blob = Data(encoded)
        blob.append(Data(repeating: 0x0A, count: 11 * 1024 * 1024))
        try blob.write(to: dir.appendingPathComponent("hourly.jsonl"))
        let before = blob.count
        let store = BenchmarkStore(directory: dir, client: MockHTTPClient(), now: { now })
        let remaining = await store.hourlyPairs(for: "nyc")
        let after = try Data(contentsOf: dir.appendingPathComponent("hourly.jsonl")).count
        #expect(remaining.count < 1 || after < before)
        #expect(after < before)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func gatingScriptPasses() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = root.appendingPathComponent("scripts/check-share-gating.sh")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(process.terminationStatus == 0, "gating failed:\n\(output)")
    }
}

private struct FileSnap {
    var sha: String
    var mtime: TimeInterval
}

private func freshDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func fileSHA256(_ data: Data) throws -> String {
    let process = Process()
    let command = FileManager.default.isExecutableFile(atPath: "/usr/bin/sha256sum") ? "sha256sum" : "shasum"
    let args = command == "shasum" ? ["-a", "256"] : []
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [command] + args
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = Pipe()
    try process.run()
    input.fileHandleForWriting.write(data)
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return String(text.split(whereSeparator: { $0 == " " || $0.isNewline }).first ?? "")
}

private func snapshot(_ dir: URL) throws -> [String: FileSnap] {
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    var out: [String: FileSnap] = [:]
    for name in names {
        let url = dir.appendingPathComponent(name)
        let data = try Data(contentsOf: url)
        let sha = try fileSHA256(data)
        let mtime = (try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        out[name] = FileSnap(sha: sha, mtime: mtime)
    }
    return out
}

private func write<T: Encodable>(_ items: [T], name: String, dir: URL) throws {
    var data = Data()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    for item in items {
        data.append(try encoder.encode(item))
        data.append(0x0A)
    }
    try data.write(to: dir.appendingPathComponent(name))
}

private func jsonLine<T: Encodable>(_ item: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    var data = try encoder.encode(item)
    data.append(0x0A)
    return data
}
