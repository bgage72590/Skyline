import Foundation
import Testing
@testable import SkylineCore

struct AutoUpdateD2Tests {
    @Test func startProbeMatchesTheBakedIdentity() {
        let ids = [
            SkylineIdentity.defaultBundleID,
            SkylineIdentity.shareBundleID,
            SkylineIdentity.qaBundleID
        ]
        for baked in ids {
            #expect(StartProbe.exitCode(bundleIdentifier: baked, bakedID: baked) == 0)
            for other in ids where other != baked {
                #expect(StartProbe.exitCode(bundleIdentifier: other, bakedID: baked) == 1)
            }
            #expect(StartProbe.exitCode(bundleIdentifier: nil, bakedID: baked) == 1)
        }
    }

    @Test func decisionTableRequiresReadinessAndAStrictlyNewerBuild() {
        func input(versionReady: Bool = true, sidecarReady: Bool = true, zipReady: Bool = true,
                   version: Int? = 5, running: Int = 4, bad: Int? = nil,
                   sidecar: String? = "aa", zip: String? = "aa") -> UpdateDecision.Input {
            UpdateDecision.Input(versionReady: versionReady, sidecarReady: sidecarReady, zipReady: zipReady,
                                 version: version, running: running, badBuild: bad, sidecarSHA: sidecar, zipSHA: zip)
        }
        #expect(UpdateDecision.decide(input(versionReady: false)) == .notCurrent)
        #expect(UpdateDecision.decide(input(sidecarReady: false)) == .notCurrent)
        #expect(UpdateDecision.decide(input(version: 4, running: 4)) == .current(4))
        #expect(UpdateDecision.decide(input(version: 3, running: 4)) == .current(4))
        #expect(UpdateDecision.decide(input(version: 5, bad: 5)) == .refused(.badBuild))
        #expect(UpdateDecision.decide(input(version: 5, bad: 6)) == .refused(.badBuild))
        #expect(UpdateDecision.decide(input(version: 7, bad: 5)) == .ready(7))
        #expect(UpdateDecision.decide(input(zipReady: false, version: 5)) == .notCurrent)
        #expect(UpdateDecision.decide(input(sidecar: nil)) == .refused(.inconsistentFolder))
        #expect(UpdateDecision.decide(input(sidecar: "aa", zip: "bb")) == .refused(.inconsistentFolder))
        #expect(UpdateDecision.decide(input(version: nil)) == .refused(.inconsistentFolder))
        #expect(UpdateDecision.decide(input()) == .ready(5))
    }

    @Test func gateRefusesQuietWindowsAndRetriesOnlyThoseReasons() {
        let gate = AutoUpdateGate(policy: .noVisibleWindow)
        #expect(gate.refusal(.init()) == nil)
        #expect(gate.refusals(.init(windowVisible: true)) == [.windowVisible])
        #expect(gate.refusals(.init(settingsVisible: true)) == [.windowVisible])
        #expect(gate.refusals(.init(alertOrSheetVisible: true)) == [.windowVisible])
        #expect(gate.refusals(.init(dropdownOpen: true)) == [.dropdownOpen])
        #expect(gate.refusals(.init(secondsSinceQuietMark: 119)) == [.quietPeriod])
        #expect(gate.refusal(.init(secondsSinceQuietMark: 120)) == nil)
        #expect(gate.refusal(.init(windowVisible: true, manualConsent: true)) == nil)
        #expect(gate.refusal(.init(dropdownOpen: true, secondsSinceQuietMark: 1, manualConsent: true)) == nil)
        #expect(gate.refusal(.init(radarPlaying: true, manualConsent: true)) == .radarPlaying)
        #expect(gate.refusal(.init(scrubbing: true, manualConsent: true)) == .scrubbing)
        #expect(gate.refusal(.init(updateInFlight: true, manualConsent: true)) == .inFlight)
        // The click itself is pending while its dialog is open. That can't be what stops it.
        #expect(!AutoUpdateGate.isInFlight(isPending: true, isInstalling: false, manualConsent: true))
        #expect(AutoUpdateGate.isInFlight(isPending: true, isInstalling: true, manualConsent: true))
        #expect(AutoUpdateGate.isInFlight(isPending: true, isInstalling: false, manualConsent: false))
        #expect(gate.refusal(.init(lockPresent: true, manualConsent: true)) == .inFlight)

        let blocked = gate.refusals(.init(radarPlaying: true, windowVisible: true))
        #expect(blocked == [.radarPlaying, .windowVisible])
        #expect(!AutoUpdateGate.defersUntilIdle(blocked))
        let idle = gate.refusals(.init(windowVisible: true, dropdownOpen: true, secondsSinceQuietMark: 10))
        #expect(AutoUpdateGate.defersUntilIdle(idle))

        var budget = AutoUpdateRetry.Budget()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let (first, next) = AutoUpdateRetry.decide(reasons: idle, budget: budget, now: now)
        #expect(first == .retry(after: AutoUpdateRetry.delay))
        budget = next
        let (radar, unchanged) = AutoUpdateRetry.decide(reasons: [.radarPlaying], budget: budget, now: now)
        #expect(radar == .none)
        #expect(unchanged == budget)
        // A window that opens between re-checks is refused again and consumes another slot.
        let (again, _) = AutoUpdateRetry.decide(reasons: [.windowVisible], budget: budget, now: now.addingTimeInterval(300))
        #expect(again == .retry(after: AutoUpdateRetry.delay))
    }

    @Test func retryCounterResetsAtLocalMidnightAndStopsAtTwelve() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let evening = Date(timeIntervalSince1970: 1_700_000_000)
        var budget = AutoUpdateRetry.Budget()
        for _ in 0..<AutoUpdateRetry.dailyCap {
            let (decision, next) = AutoUpdateRetry.decide(reasons: [.quietPeriod], budget: budget, now: evening, calendar: calendar)
            #expect(decision == .retry(after: AutoUpdateRetry.delay))
            budget = next
        }
        let (capped, stored) = AutoUpdateRetry.decide(reasons: [.quietPeriod], budget: budget, now: evening, calendar: calendar)
        #expect(capped == .none)
        #expect(stored.count == AutoUpdateRetry.dailyCap)
        let morning = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: evening))!
        let (reset, after) = AutoUpdateRetry.decide(reasons: [.windowVisible], budget: stored, now: morning, calendar: calendar)
        #expect(reset == .retry(after: AutoUpdateRetry.delay))
        #expect(after.count == 1)
        #expect(after.day == calendar.startOfDay(for: morning))
    }

    @Test func notCurrentKeepsRetryingPastThirtyMinutesWithBackoff() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var budget = AutoUpdateRetry.ReadinessBudget()
        var now = start
        var delays: [TimeInterval] = []
        for _ in 0..<12 {
            let (decision, next) = AutoUpdateRetry.decideReadiness(reason: .notCurrent, budget: budget, now: now)
            budget = next
            guard case .retry(let after) = decision else {
                Issue.record("not_current stopped retrying")
                return
            }
            #expect(budget.started == start)
            delays.append(after)
            now = now.addingTimeInterval(after)
        }
        let fast = Int(AutoUpdateRetry.readinessFastWindow / AutoUpdateRetry.readinessDelay)
        #expect(delays.prefix(fast).allSatisfy { $0 == AutoUpdateRetry.readinessDelay })
        #expect(delays[fast] == AutoUpdateRetry.readinessDelay * 2)
        #expect(delays[fast + 1] == AutoUpdateRetry.readinessDelay * 4)
        #expect(delays[fast + 2] == AutoUpdateRetry.readinessDelay * 8)
        #expect(delays[fast + 3] == AutoUpdateRetry.readinessBackoffCap)
        #expect(delays[fast + 4] == AutoUpdateRetry.readinessBackoffCap)
        // The old series stopped at 30 minutes. The next decision is still a retry, on a longer gap.
        let atLimit = start.addingTimeInterval(AutoUpdateRetry.readinessFastWindow)
        #expect(now > atLimit)
        let (still, held) = AutoUpdateRetry.decideReadiness(reason: .notCurrent, budget: budget, now: atLimit)
        #expect(still == .retry(after: AutoUpdateRetry.readinessBackoffCap))
        #expect(held.started == start)
        #expect(held.attempts == budget.attempts + 1)
        // A wake in the slow phase does not reopen the 5-minute cadence.
        let wake = start.addingTimeInterval(AutoUpdateSchedule.foregroundMinimum + AutoUpdateRetry.readinessFastWindow)
        let (duringWake, same) = AutoUpdateRetry.decideReadiness(reason: .notCurrent, budget: budget, now: wake)
        guard case .retry(let wakeDelay) = duringWake else {
            Issue.record("wake ended the not_current series")
            return
        }
        #expect(wakeDelay == AutoUpdateRetry.readinessBackoffCap)
        #expect(wakeDelay > AutoUpdateRetry.readinessDelay)
        #expect(same.started == start)
        let (_, mid) = AutoUpdateRetry.decideReadiness(reason: .notCurrent, budget: .init(), now: start)
        let (cleared, empty) = AutoUpdateRetry.decideReadiness(reason: .notNewer, budget: mid, now: start.addingTimeInterval(600))
        #expect(cleared == .none)
        #expect(empty.started == nil)
        #expect(empty.attempts == 0)
        for reason in [AutoUpdateReason.badBuild, .inconsistentFolder, .disabled, .ok, .feedChanged, .downloadRequested] {
            let (decision, next) = AutoUpdateRetry.decideReadiness(reason: reason, budget: mid, now: start)
            #expect(decision == .none)
            #expect(next.started == nil)
            #expect(next.attempts == 0)
        }
    }

    @Test func manualCopyNamesTheHandInstallForEveryRefusal() {
        let build = 41
        #expect(ManualUpdateCopy.body(reason: .notCurrent, build: build) == ManualUpdateCopy.syncing)
        #expect(ManualUpdateCopy.body(reason: .timedOut, build: build) == "Try again in a few minutes once iCloud finishes syncing.")
        #expect(ManualUpdateCopy.body(reason: .notNewer, build: build) == "This Mac already has the latest build (41).")
        #expect(ManualUpdateCopy.body(reason: .inconsistentFolder, build: build) == ManualUpdateCopy.couldNotVerify)
        #expect(ManualUpdateCopy.body(reason: .probeFailed, build: build) == ManualUpdateCopy.couldNotVerify)
        #expect(ManualUpdateCopy.couldNotVerify == "Nothing changed. Get the latest Install Skyline.command from the releases folder and run it, or try again later.")
        let bad = ManualUpdateCopy.body(reason: .badBuild, build: build)
        #expect(bad.contains("Build 41 failed its check on this Mac"))
        #expect(bad.contains("Install Skyline.command"))
        for reason in AutoUpdateReason.allCases {
            #expect(!ManualUpdateCopy.body(reason: reason, build: build).isEmpty)
        }
    }

    @Test func foregroundChecksShareOneSlotAndHealthWritesOnAnEarlyQuit() {
        let t0 = Date(timeIntervalSince1970: 5_000)
        let soon = t0.addingTimeInterval(10 * 60)
        let later = t0.addingTimeInterval(AutoUpdateSchedule.foregroundMinimum)
        #expect(AutoUpdateSchedule.foregroundCheckCount(lastCheck: nil, events: [t0, soon]) == 1)
        #expect(AutoUpdateSchedule.foregroundCheckCount(lastCheck: t0, events: [soon, later]) == 1)
        #expect(AutoUpdateSchedule.shouldCheck(lastCheck: t0, now: later, enabled: true) == false)
        #expect(UpdateHealthWrite.shouldWrite(armed: true, alreadyWrote: false, elapsed: 5, trigger: .orderlyQuit))
        #expect(!UpdateHealthWrite.shouldWrite(armed: true, alreadyWrote: false, elapsed: 5, trigger: .delay))
        #expect(UpdateHealthWrite.shouldWrite(armed: true, alreadyWrote: false, elapsed: 20, trigger: .delay))
        #expect(!UpdateHealthWrite.shouldWrite(armed: false, alreadyWrote: false, elapsed: 5, trigger: .orderlyQuit))
        #expect(!UpdateHealthWrite.shouldWrite(armed: true, alreadyWrote: true, elapsed: 5, trigger: .orderlyQuit))
        #expect(!TerminationPolicy.effects(userInitiatedQuit: true).contains(.spawnInstaller))
    }

    @Test func launchSweepKeepsTheOnlyCopyAndANewerBackup() {
        let backup = LaunchSweep.Item(name: ".Skyline.app.previous.9", ageSeconds: 10, bundleVersion: 9)
        let same = LaunchSweep.Item(name: ".Skyline.app.previous.12", ageSeconds: 10, bundleVersion: 12)
        let unknown = LaunchSweep.Item(name: ".Skyline.app.previous.x", ageSeconds: 10, bundleVersion: nil)
        let stage = LaunchSweep.Item(name: ".Skyline.app.new.1", ageSeconds: LaunchSweep.staleStageAge)
        #expect(LaunchSweep.namesToRemove(items: [backup], destinationExists: false, markerBuild: 12, runningBuild: 12).isEmpty)
        #expect(LaunchSweep.namesToRemove(items: [backup], destinationExists: true, markerBuild: 11, runningBuild: 12).isEmpty)
        #expect(LaunchSweep.namesToRemove(items: [backup, same, unknown], destinationExists: true, markerBuild: 12, runningBuild: 12)
            == [".Skyline.app.previous.9"])
        #expect(LaunchSweep.namesToRemove(items: [stage], destinationExists: true, markerBuild: 12, runningBuild: 12)
            == [".Skyline.app.new.1"])
    }

    @Test func autoLogsAreNeverTheManualLog() {
        let identities = [SkylineIdentity.defaultBundleID, SkylineIdentity.shareBundleID, SkylineIdentity.qaBundleID]
        for identity in identities {
            let auto = InstallCommand.autoLogPrefix(identity: identity) + "token.txt"
            let manual = InstallCommand.manualLogPrefix(identity: identity) + "token.txt"
            #expect(InstallCommand.isAutoLog(auto, identity: identity))
            #expect(!InstallCommand.shownToUser(auto, identity: identity))
            #expect(InstallCommand.shownToUser(manual, identity: identity))
            #expect(!auto.hasPrefix(InstallCommand.manualLogPrefix(identity: identity)))
            let shell = InstallCommand.make(
                kind: .automatic, installer: "/i", zip: "/z", expectBuild: 3, newerThan: 2,
                dest: "/d", home: "/h", tmpdir: "/t", resultLog: "/l/" + auto).shell
            #expect(shell.contains("--expect-build"))
            #expect(shell.contains("--newer-than"))
            #expect(!shell.contains("open -a"))
            #expect(!shell.contains("--no-relaunch"))
        }
        #expect(InstallCommand.lockName(identity: SkylineIdentity.qaBundleID) == "skyline-qa-install.lock")
        #expect(InstallCommand.manualLogPrefix(identity: SkylineIdentity.qaBundleID) == "skyline-qa-update-")
        #expect(InstallCommand.autoLogPrefix(identity: SkylineIdentity.qaBundleID) == "skyline-qa-autoupdate-")
    }

    @Test func qaIdentityDoesNotSyncAndDoesNotUseBriansDirectories() {
        let home = URL(fileURLWithPath: "/Users/qa", isDirectory: true)
        let env = SyncEnvironment.resolve(
            bundleIdentifier: SkylineIdentity.qaBundleID,
            arguments: ["-SkylineSyncFile", "/Users/brian/Library/Mobile Documents/com~apple~CloudDocs/Skyline/sync.json"],
            home: home, iCloudAvailable: true)
        let resolved = try! #require(env)
        #expect(resolved.fileURL == nil)
        #expect(!AccuracySyncSwitch.enabled(identity: SkylineIdentity.qaBundleID))
        #expect(AccuracySyncSwitch.enabled(identity: SkylineIdentity.defaultBundleID))
        #expect(AccuracySyncSwitch.enabled(identity: SkylineIdentity.shareBundleID))
        for url in [resolved.stateURL, resolved.deletionsURL] {
            #expect(url.pathComponents.contains(SkylineIdentity.qaBundleID))
            #expect(!url.pathComponents.contains(SkylineIdentity.defaultBundleID))
            #expect(!url.pathComponents.contains(SkylineIdentity.shareBundleID))
        }
        let folder = ReleaseFeed.qaReleasesDirectory(home: home)
        #expect(folder.lastPathComponent == "SkylineQA-Releases")
        #expect(!folder.pathComponents.contains(SkylineIdentity.defaultBundleID))
        #expect(ReleaseFeed.paths(identity: SkylineIdentity.qaBundleID, home: home) == nil)
    }

    @Test func mainFeedIgnoresTheShareOverride() {
        let home = URL(fileURLWithPath: "/Users/brian", isDirectory: true)
        let resolved = FeedResolver.resolve(
            home: home,
            arguments: ["-SkylineReleasesDir", "/tmp/not-the-feed"],
            cloudDocsPresent: true)
        #expect(resolved?.marker == "[main-feed] resolver")
        #expect(resolved?.folder.lastPathComponent == "Skyline")
        #expect(FeedResolver.resolve(home: home, arguments: [], cloudDocsPresent: false) == nil)
        let share = ReleaseFeed.paths(identity: SkylineIdentity.shareBundleID, home: home)
        #expect(share?.folder.lastPathComponent == "Skyline-Releases")
    }

    @Test func toggleKeyIsNotASyncedPreference() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let keys = try String(contentsOf: root.appendingPathComponent("Sources/Skyline/Stores/WeatherStore.swift"), encoding: .utf8)
        let sync = try String(contentsOf: root.appendingPathComponent("Sources/SkylineCore/Sync/SyncDocument.swift"), encoding: .utf8)
        #expect(!keys.contains("updates.automatic"))
        #expect(!sync.contains("updates.automatic"))
        #expect(AutoUpdateSchedule.enabled(stored: nil))
        #expect(!AutoUpdateSchedule.enabled(stored: false))
    }

    @Test func gatingProbeAndFeedScripts() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try run(root.appendingPathComponent("scripts/check-share-gating.sh"))
        try run(root.appendingPathComponent("scripts/check-skyline-app-init.sh"))
        try run(root.appendingPathComponent("scripts/check-feed-resolvers.sh"))
        try run(root.appendingPathComponent("scripts/test-bake-installer.sh"))
    }

    private func run(_ script: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(process.terminationStatus == 0, "\(script.lastPathComponent) failed:\n\(text)")
    }
}
