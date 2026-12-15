import Foundation
import Testing
@testable import SkylineCore

struct AutoUpdateFeedWatchTests {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    @Test func notCurrentStillRetriesAnHourAfterTheOldCutoff() {
        var budget = AutoUpdateRetry.ReadinessBudget()
        var cursor = now
        for _ in 0..<8 {
            let (decision, next) = AutoUpdateRetry.decideReadiness(reason: .notCurrent, budget: budget, now: cursor)
            budget = next
            guard case .retry(let after) = decision else {
                Issue.record("series ended")
                return
            }
            cursor = cursor.addingTimeInterval(after)
        }
        #expect(cursor.timeIntervalSince(now) > 30 * 60)
        #expect(cursor.timeIntervalSince(now) < AutoUpdateRetry.readinessBackoffCap * 2)
        let (later, _) = AutoUpdateRetry.decideReadiness(reason: .notCurrent, budget: budget, now: cursor)
        #expect(later != .none)
    }

    @Test func feedChangeChecksInsideTheForegroundMinimum() {
        let soon = now.addingTimeInterval(3 * 60)
        #expect(!AutoUpdateSchedule.shouldCheckOnForeground(lastCheck: now, now: soon, enabled: true))
        #expect(!AutoUpdateSchedule.shouldRun(trigger: .foreground, lastCheck: now, now: soon, enabled: true))
        #expect(AutoUpdateSchedule.shouldRun(trigger: .feedChanged, lastCheck: now, now: soon, enabled: true))
        #expect(!AutoUpdateSchedule.shouldRun(trigger: .feedChanged, lastCheck: now, now: soon, enabled: false))
        #expect(AutoUpdateLog.stdoutLine(reason: .feedChanged, build: 41) == "[autoupdate] reason=feed_changed build=41")
        #expect(AutoUpdateReason.feedChanged.rawValue == "feed_changed")
    }

    @Test func installGatesAreUnchangedForAFeedTriggeredCheck() {
        let triggers: [AutoUpdateSchedule.Trigger] = [
            .launch, .interval, .foreground, .readiness, .idleRetry, .feedChanged
        ]
        for trigger in triggers {
            #expect(!AutoUpdateSchedule.grantsInstallConsent(trigger))
        }
        let consent = AutoUpdateSchedule.grantsInstallConsent(.feedChanged)
        let gate = AutoUpdateGate(policy: .noVisibleWindow)
        #expect(gate.refusals(.init(windowVisible: true, manualConsent: consent)) == [.windowVisible])
        #expect(gate.refusals(.init(settingsVisible: true, manualConsent: consent)) == [.windowVisible])
        #expect(gate.refusals(.init(secondsSinceQuietMark: 119, manualConsent: consent)) == [.quietPeriod])
        #expect(gate.refusal(.init(windowVisible: true, secondsSinceQuietMark: 10, manualConsent: consent)) == .windowVisible)
        #expect(gate.refusal(.init(secondsSinceQuietMark: 120, manualConsent: consent)) == nil)
        #expect(gate.refusal(.init(radarPlaying: true, manualConsent: consent)) == .radarPlaying)
        #expect(gate.refusal(.init()) == nil)

        let notNewer = UpdateDecision.decide(.init(
            versionReady: true, sidecarReady: true, zipReady: true, version: 4, running: 4,
            badBuild: nil, sidecarSHA: "aa", zipSHA: "aa"))
        #expect(notNewer == .current(4))
        let mismatch = UpdateDecision.decide(.init(
            versionReady: true, sidecarReady: true, zipReady: true, version: 9, running: 4,
            badBuild: nil, sidecarSHA: "aa", zipSHA: "bb"))
        #expect(mismatch == .refused(.inconsistentFolder))

        let home = "/Users/brian"
        let allowed = AutoUpdateDestination.Input(
            bundleIdentifier: SkylineIdentity.shareBundleID, path: "/Applications/Skyline.app",
            isApp: true, isSymlink: false, parentWritable: true, isTranslocated: false, isReadOnly: false, home: home)
        #expect(AutoUpdateDestination.resolve(allowed) == .success("/Applications/Skyline.app"))
        var user = allowed
        user.path = home + "/Applications/Skyline.app"
        #expect(AutoUpdateDestination.resolve(user) == .success(user.path))
        var denied = allowed
        denied.path = "/tmp/Skyline.app"
        #expect(AutoUpdateDestination.resolve(denied) == .failure(.destNotAllowed))
    }

    @Test func readyTransitionTriggersOneCheckAndProgressTicksDoNot() {
        var seeded = false
        var pending = false
        var previous = FeedWatchSnapshot()
        var retryArmed = false
        var checks = 0
        let version = file(FeedWatch.versionName, status: "notDownloaded", size: 0, modified: nil)
        let sidecar = file(FeedWatch.sidecarName, status: "notDownloaded", size: 0, modified: nil)
        var zip = file(FeedWatch.zipName, status: "notDownloaded", size: 0, modified: nil)

        let first = step([version, sidecar, zip], seeded: &seeded, pending: &pending, previous: &previous,
                         retryArmed: &retryArmed, checks: &checks)
        #expect(first == .requestDownload(armRetry: true))
        #expect(seeded)

        var versionLanding = version
        versionLanding.downloadStatus = "downloaded"
        versionLanding.size = 2
        let metadata = step([versionLanding, sidecar, zip], seeded: &seeded, pending: &pending, previous: &previous,
                            retryArmed: &retryArmed, checks: &checks)
        #expect(metadata == .requestDownload(armRetry: false))

        zip.size = 2_000_000
        zip.downloadStatus = "downloaded"
        let tick = step([versionLanding, sidecar, zip], seeded: &seeded, pending: &pending, previous: &previous,
                        retryArmed: &retryArmed, checks: &checks)
        #expect(tick == .ignore)

        zip.size = 4_000_000
        let again = step([versionLanding, sidecar, zip], seeded: &seeded, pending: &pending, previous: &previous,
                         retryArmed: &retryArmed, checks: &checks)
        #expect(again == .ignore)
        #expect(checks == 0)

        let currentVersion = file(FeedWatch.versionName, modified: now)
        let currentSidecar = file(FeedWatch.sidecarName, modified: now)
        let currentZip = file(FeedWatch.zipName, size: 8_000_000, modified: now)
        let ready = step([currentVersion, currentSidecar, currentZip], seeded: &seeded, pending: &pending,
                         previous: &previous, retryArmed: &retryArmed, checks: &checks)
        #expect(ready == .check)
        #expect(checks == 1)

        let duplicate = step([currentVersion, currentSidecar, currentZip], seeded: &seeded, pending: &pending,
                             previous: &previous, retryArmed: &retryArmed, checks: &checks)
        #expect(duplicate == .ignore)
        #expect(checks == 1)
    }

    @Test func zipEvictionDoesNotDownloadAndAVersionBumpDoes() {
        let version = file(FeedWatch.versionName, modified: now)
        let sidecar = file(FeedWatch.sidecarName, modified: now)
        let zip = file(FeedWatch.zipName, size: 8_000_000, modified: now)
        var seeded = false
        var pending = false
        var previous = FeedWatchSnapshot()
        var retryArmed = false
        var checks = 0
        let seed = step([version, sidecar, zip], seeded: &seeded, pending: &pending, previous: &previous,
                        retryArmed: &retryArmed, checks: &checks)
        #expect(seed == .ignore)

        var evicted = zip
        evicted.downloadStatus = "notDownloaded"
        evicted.size = 0
        let left = step([version, sidecar, evicted], seeded: &seeded, pending: &pending, previous: &previous,
                        retryArmed: &retryArmed, checks: &checks)
        #expect(left == .ignore)
        #expect(checks == 0)

        var bumped = version
        bumped.contentModifiedAt = now.addingTimeInterval(60)
        bumped.size = 3
        let changed = step([bumped, sidecar, evicted], seeded: &seeded, pending: &pending, previous: &previous,
                           retryArmed: &retryArmed, checks: &checks)
        #expect(changed == .check)
        #expect(checks == 1)
    }

    @Test func inFlightFeedChangeWaitsAndThenChecksOnce() {
        let files = readySet(modified: now)
        var seeded = false
        var pending = false
        var previous = FeedWatchSnapshot()
        var retryArmed = false
        var checks = 0
        _ = step(files, seeded: &seeded, pending: &pending, previous: &previous, retryArmed: &retryArmed, checks: &checks)

        var bumped = files
        bumped[0].contentModifiedAt = now.addingTimeInterval(5)
        let deferred = step(bumped, seeded: &seeded, pending: &pending, previous: &previous,
                            retryArmed: &retryArmed, checks: &checks, inFlight: true, lastFeedCheck: now)
        #expect(deferred == .checkLater(at: now.addingTimeInterval(FeedWatch.minimumGap)))
        #expect(pending)
        #expect(checks == 0)

        let stillWaiting = step(bumped, seeded: &seeded, pending: &pending, previous: &previous,
                                retryArmed: &retryArmed, checks: &checks, inFlight: true,
                                at: now.addingTimeInterval(FeedWatch.minimumGap), lastFeedCheck: now)
        #expect(stillWaiting == .checkLater(at: now.addingTimeInterval(FeedWatch.minimumGap * 2)))

        let follow = step(bumped, seeded: &seeded, pending: &pending, previous: &previous,
                          retryArmed: &retryArmed, checks: &checks,
                          at: now.addingTimeInterval(FeedWatch.minimumGap), lastFeedCheck: now)
        #expect(follow == .check)
        #expect(!pending)
        #expect(checks == 1)
    }

    @Test func disabledFeedIgnoresAReadyTransition() {
        let decision = FeedWatch.decide(.init(
            previous: FeedWatchSnapshot(),
            current: FeedWatchSnapshot(files: readySet(modified: now)),
            seeded: true, pendingCheck: false, enabled: false, checkInFlight: false,
            lastFeedCheck: nil, now: now, retryArmed: false))
        #expect(decision.kind == .ignore)
        #expect(!decision.pendingCheck)
    }

    @Test func localFileEditTriggersACheck() {
        let version = file(FeedWatch.versionName, ubiquitous: false, status: nil, modified: now)
        let sidecar = file(FeedWatch.sidecarName, ubiquitous: false, status: nil, modified: now)
        let zip = file(FeedWatch.zipName, ubiquitous: false, status: nil, size: 100, modified: now)
        var seeded = false
        var pending = false
        var previous = FeedWatchSnapshot()
        var retryArmed = false
        var checks = 0
        #expect(step([version, sidecar, zip], seeded: &seeded, pending: &pending, previous: &previous,
                     retryArmed: &retryArmed, checks: &checks) == .ignore)
        var edited = version
        edited.contentModifiedAt = now.addingTimeInterval(1)
        #expect(step([edited, sidecar, zip], seeded: &seeded, pending: &pending, previous: &previous,
                     retryArmed: &retryArmed, checks: &checks) == .check)
    }

    @Test func placeholderNamesAreFeedEventsAndOtherFilesAreNot() {
        #expect(FeedWatch.isFeedEventName("Skyline.zip"))
        #expect(FeedWatch.isFeedEventName("Skyline.version"))
        #expect(FeedWatch.isFeedEventName("Skyline.sha256"))
        #expect(FeedWatch.isFeedEventName(".Skyline.zip.icloud"))
        #expect(FeedWatch.isFeedEventName(".Skyline.version.icloud"))
        #expect(!FeedWatch.isFeedEventName("sync.json"))
        #expect(!FeedWatch.isFeedEventName("accuracy.json"))
        #expect(!FeedWatch.isFeedEventName(".DS_Store"))
        #expect(!FeedWatch.isFeedEventName("Skyline.zip.icloud"))
        #expect(FeedWatch.monitoredNames().contains(".Skyline.sha256.icloud"))
    }

    @Test func minimumGapHoldsASecondReadyEvent() {
        let files = readySet(modified: now)
        var seeded = false
        var pending = false
        var previous = FeedWatchSnapshot()
        var retryArmed = false
        var checks = 0
        _ = step(files, seeded: &seeded, pending: &pending, previous: &previous, retryArmed: &retryArmed, checks: &checks)
        var bumped = files
        bumped[0].size += 1
        let held = step(bumped, seeded: &seeded, pending: &pending, previous: &previous,
                        retryArmed: &retryArmed, checks: &checks,
                        at: now.addingTimeInterval(5), lastFeedCheck: now)
        #expect(held == .checkLater(at: now.addingTimeInterval(FeedWatch.minimumGap)))
        let later = step(bumped, seeded: &seeded, pending: &pending, previous: &previous,
                         retryArmed: &retryArmed, checks: &checks,
                         at: now.addingTimeInterval(FeedWatch.minimumGap), lastFeedCheck: now)
        #expect(later == .check)
    }

    private func step(_ files: [FeedFileState], seeded: inout Bool, pending: inout Bool,
                      previous: inout FeedWatchSnapshot, retryArmed: inout Bool, checks: inout Int,
                      inFlight: Bool = false, at: Date? = nil, lastFeedCheck: Date? = nil) -> FeedWatch.Kind {
        let decision = FeedWatch.decide(.init(
            previous: previous,
            current: FeedWatchSnapshot(files: files),
            seeded: seeded,
            pendingCheck: pending,
            enabled: true,
            checkInFlight: inFlight,
            lastFeedCheck: lastFeedCheck,
            now: at ?? now,
            retryArmed: retryArmed))
        previous = decision.snapshot
        seeded = decision.seeded
        pending = decision.pendingCheck
        if case .check = decision.kind { checks += 1 }
        if case .requestDownload(true) = decision.kind { retryArmed = true }
        return decision.kind
    }

    private func readySet(modified: Date) -> [FeedFileState] {
        [
            file(FeedWatch.versionName, modified: modified),
            file(FeedWatch.sidecarName, modified: modified),
            file(FeedWatch.zipName, size: 8_000_000, modified: modified)
        ]
    }

    private func file(_ name: String, ubiquitous: Bool = true, status: String? = "current",
                      size: Int64 = 2, modified: Date?) -> FeedFileState {
        FeedFileState(
            name: name, exists: true, isRegularFile: size > 0, size: size, isUbiquitous: ubiquitous,
            downloadStatus: status, contentModifiedAt: modified)
    }
}
