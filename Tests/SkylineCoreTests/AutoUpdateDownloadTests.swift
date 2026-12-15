import Foundation
import Testing
@testable import SkylineCore

/// A newer feed whose zip is still dataless must be requested, then becomes install-ready once
/// the bytes are current and the sha256 matches. A feed that is not newer never requests the zip.
struct AutoUpdateDownloadTests {
    private let running = 200
    private let sha = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    @Test func newerDatalessZipRequestsDownloadThenBecomesInstallReady() {
        let asked = FeedDownload.request(.init(
            versionReady: true, version: 202, sidecarReady: true, zipReady: false,
            running: running, badBuild: nil))
        #expect(asked.zip)
        #expect(!asked.versionFile)
        #expect(!asked.sidecar)
        #expect(asked.fileNames == [FeedWatch.zipName])
        #expect(asked.feedVersion == 202)
        #expect(AutoUpdateReason.downloadRequested.rawValue == "download_requested")
        #expect(AutoUpdateLog.stdoutLine(reason: .downloadRequested, build: 202)
            == "[autoupdate] reason=download_requested build=202")

        let ready = UpdateDecision.decide(.init(
            versionReady: true, sidecarReady: true, zipReady: true,
            version: 202, running: running, badBuild: nil, sidecarSHA: sha, zipSHA: sha))
        #expect(ready == .ready(202))

        let mismatch = UpdateDecision.decide(.init(
            versionReady: true, sidecarReady: true, zipReady: true,
            version: 202, running: running, badBuild: nil, sidecarSHA: sha, zipSHA: String(sha.reversed())))
        #expect(mismatch == .refused(.inconsistentFolder))
    }

    @Test func newerDatalessSidecarAndZipAreBothRequested() {
        let asked = FeedDownload.request(.init(
            versionReady: true, version: 202, sidecarReady: false, zipReady: false,
            running: running, badBuild: nil))
        #expect(asked.fileNames == [FeedWatch.sidecarName, FeedWatch.zipName])
        #expect(asked.feedVersion == 202)
    }

    @Test func feedNotNewerDoesNotDownloadTheZip() {
        let same = FeedDownload.request(.init(
            versionReady: true, version: running, sidecarReady: false, zipReady: false,
            running: running, badBuild: nil))
        #expect(same.isEmpty)
        #expect(!same.zip)
        #expect(!same.sidecar)
        #expect(same.feedVersion == running)
        #expect(UpdateDecision.decide(.init(
            versionReady: true, sidecarReady: true, zipReady: false,
            version: running, running: running, badBuild: nil, sidecarSHA: nil, zipSHA: nil)) == .current(running))

        let older = FeedDownload.request(.init(
            versionReady: true, version: running - 1, sidecarReady: false, zipReady: false,
            running: running, badBuild: nil))
        #expect(older.isEmpty)
        #expect(!older.zip)
    }

    @Test func unknownVersionDoesNotDownloadTheZip() {
        let asked = FeedDownload.request(.init(
            versionReady: false, version: nil, sidecarReady: false, zipReady: false,
            running: running, badBuild: nil))
        #expect(asked.versionFile)
        #expect(asked.sidecar)
        #expect(!asked.zip)
        #expect(asked.feedVersion == nil)
        #expect(asked.fileNames == [FeedWatch.versionName, FeedWatch.sidecarName])
    }

    @Test func badBuildDoesNotDownloadTheZip() {
        let asked = FeedDownload.request(.init(
            versionReady: true, version: 202, sidecarReady: false, zipReady: false,
            running: running, badBuild: 202))
        #expect(asked.isEmpty)
        #expect(!asked.zip)
        #expect(UpdateDecision.decide(.init(
            versionReady: true, sidecarReady: true, zipReady: true,
            version: 202, running: running, badBuild: 202, sidecarSHA: sha, zipSHA: sha)) == .refused(.badBuild))
    }

    @Test func alreadyCurrentZipIsNotRequestedAndManualWaitOutlastsTheAutomaticTimeout() {
        let asked = FeedDownload.request(.init(
            versionReady: true, version: 202, sidecarReady: true, zipReady: true,
            running: running, badBuild: nil))
        #expect(asked.isEmpty)
        #expect(AutoUpdateSchedule.manualDownloadTimeout > AutoUpdateSchedule.downloadTimeout)
        #expect(AutoUpdateSchedule.manualDownloadTimeout >= 10 * 60)
        let copy = ManualUpdateCopy.body(reason: .downloadRequested, build: 202)
        #expect(copy == "Downloading build 202…")
        #expect(copy != ManualUpdateCopy.syncing)
    }

    @Test func notCurrentRetryFiresOnTheBackoffScheduleAndManualRearmsOnlyThatReason() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var budget = AutoUpdateRetry.ReadinessBudget()
        var now = start
        var fires: [TimeInterval] = []
        for _ in 0..<6 {
            let (decision, next) = AutoUpdateRetry.decideReadiness(reason: .notCurrent, budget: budget, now: now)
            budget = next
            guard case .retry(let after) = decision else {
                Issue.record("not_current did not schedule a retry")
                return
            }
            #expect(after == AutoUpdateRetry.readinessDelay)
            now = now.addingTimeInterval(after)
            fires.append(now.timeIntervalSince(start))
        }
        #expect(fires == [300, 600, 900, 1200, 1500, 1800])
        #expect(AutoUpdateRetry.rearmAfterManual(.notCurrent))
        #expect(!AutoUpdateRetry.rearmAfterManual(.notNewer))
        #expect(!AutoUpdateRetry.rearmAfterManual(.downloadRequested))
        #expect(!AutoUpdateRetry.rearmAfterManual(.badBuild))
        #expect(!AutoUpdateRetry.rearmAfterManual(nil))
    }
}
