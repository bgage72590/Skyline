import Foundation
import Testing
@testable import SkylineCore

/// What Skyline does around an update: what it asks the installer for, how it hands over, and what it says when an update
/// doesn't go in. The scripts' own side is in test-install-verified.sh and test-update-command.sh.
struct UpdaterReliabilityTests {
    private let identities = [SkylineIdentity.defaultBundleID, SkylineIdentity.shareBundleID, SkylineIdentity.qaBundleID]
    private let gate = AutoUpdateGate(policy: .noVisibleWindow)
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func command(_ kind: InstallCommand.Kind, installer: String = "/i", log: String = "/l/a.txt") -> InstallCommand.Invocation {
        InstallCommand.make(kind: kind, installer: installer, zip: "/z", expectBuild: 301, newerThan: 300, dest: "/d",
                            home: "/h", tmpdir: "/t", resultLog: log, appPID: 42)
    }

    private func launch(_ argument: String) -> SlimLaunchDecision {
        SlimLaunch.decide(eventClass: SlimLaunch.coreEventClass, eventID: SlimLaunch.openApplication, propData: nil,
                          launchKindArgument: argument, slimModeNo: false, showInDock: nil)
    }

    private func bash(_ arguments: [String], environment: [String: String]? = nil) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    private func withTemporaryFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skyline-updater-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    // MARK: Opening again

    @Test func oneAutomaticUpdateDoesNotStopTheNext() {
        let quiet = launch(SlimLaunchKind.update.rawValue)
        #expect(quiet.kind == .update)
        #expect(gate.allows(.init(windowVisible: quiet.opensWindow)))
        // How it used to open: with a window, which the next update waited for forever.
        #expect(gate.refusals(.init(windowVisible: launch("manual").opensWindow)) == [.windowVisible])
    }

    @Test func onlyAnAutomaticUpdateOpensQuietly() {
        #expect(command(.automatic).installerArguments
            == ["/i", "--app-pid", "42", "--result-log", "/l/a.txt", "--quiet-relaunch", "--expect-build", "301", "--newer-than", "300", "/z"])
        #expect(command(.manual).installerArguments
            == ["/i", "--app-pid", "42", "--result-log", "/l/a.txt", "--expect-build", "301", "--newer-than", "300", "/z"])
        #expect(command(.preflight).installerArguments
            == ["/i", "--preflight", "--expect-build", "301", "--newer-than", "300", "/z"])
    }

    /// The app and the installer share these names, and nothing else would notice if one side changed.
    @Test func theInstallerKnowsWhatTheAppPasses() throws {
        let script = try String(contentsOf: root.appendingPathComponent("scripts/install-verified.sh"), encoding: .utf8)
        for kind in [InstallCommand.Kind.automatic, .manual, .preflight] {
            for option in command(kind).installerArguments where option.hasPrefix("--") {
                #expect(script.contains("\n    \(option)) "), "the installer doesn't take \(option)")
            }
        }
        #expect(script.contains("--args -SkylineLaunchKind \(SlimLaunchKind.update.rawValue) "))
        for file in [InstallHandoff.ready, InstallHandoff.Answer.go.rawValue, InstallHandoff.Answer.wait.rawValue] {
            #expect(script.contains("\"$LOCK/\(file)\""))
        }
        for identity in identities {
            #expect(script.contains("LOCK_BASENAME=\"\(InstallCommand.lockName(identity: identity))\""))
        }
        let app = try String(contentsOf: root.appendingPathComponent("Sources/Skyline/App/SkylineApp.swift"), encoding: .utf8)
        #expect(app.contains("afterAutomaticUpdate: AutoUpdater.reopenedByAutomaticUpdate()"))
        // An alert about the last update must not hold back the marker that the installer is waiting for.
        let arm = try #require(app.range(of: "UpdateHealth.arm()"))
        let alert = try #require(app.range(of: "Updater.showUpdateResultIfNeeded()"))
        #expect(arm.lowerBound < alert.lowerBound)
    }

    // MARK: Handing over

    @Test func skylineQuitsOnlyForAnInstallerThatIsStillWaiting() throws {
        try withTemporaryFolder { lock in
            let ready = lock.appendingPathComponent(InstallHandoff.ready)
            func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: lock.appendingPathComponent(name).path) }

            #expect(!InstallHandoff.isReady(lock: lock, pid: 42))
            #expect(!InstallHandoff.answer(.go, lock: lock))

            try Data().write(to: ready) // the installer has only just created it
            #expect(!InstallHandoff.isReady(lock: lock, pid: 42))
            try Data("42\n".utf8).write(to: ready)
            #expect(InstallHandoff.isReady(lock: lock, pid: 42))
            #expect(!InstallHandoff.isReady(lock: lock, pid: 4))

            #expect(InstallHandoff.answer(.go, lock: lock))
            #expect(exists("go") && !exists("ready"))
            #expect(!InstallHandoff.answer(.go, lock: lock), "one question gets one answer")

            // The installer gave up first.
            try Data("42\n".utf8).write(to: ready)
            try FileManager.default.moveItem(at: ready, to: lock.appendingPathComponent("withdrawn"))
            #expect(!InstallHandoff.answer(.wait, lock: lock))
            #expect(!exists("wait"))
        }
    }

    @Test func anUpdateIsNotItsOwnReasonToWait() {
        let ours = AutoUpdateGate.State(updateInFlight: true, markerPresent: true, lockPresent: true)
        #expect(gate.refusals(ours) == [.inFlight])
        #expect(gate.reasonsToStayOpen(ours) == [])
        // Somebody opened Skyline while the new copy was being checked.
        let inUse = AutoUpdateGate.State(windowVisible: true, updateInFlight: true, lockPresent: true, secondsSinceQuietMark: 5)
        #expect(gate.reasonsToStayOpen(inUse) == [.windowVisible, .quietPeriod])
    }

    /// Runs the real wrapper with a stand-in for the installer.
    @Test func aFailedUpdateLeavesItsReasonAndNothingElseDoes() throws {
        try withTemporaryFolder { folder in
            let installer = folder.appendingPathComponent("installer.sh")
            let log = folder.appendingPathComponent("Brian's log.txt")
            let partial = URL(fileURLWithPath: log.path + ".partial")
            func run(_ kind: InstallCommand.Kind, _ script: String, leaves reason: String?) throws {
                try Data(script.utf8).write(to: installer)
                let made = command(kind, installer: installer.path, log: log.path)
                _ = try bash(["-c", made.shell], environment: made.environment)
                let left = try? String(contentsOf: log, encoding: .utf8)
                #expect(left == reason, "\(kind): \(script)")
                #expect(!FileManager.default.fileExists(atPath: partial.path), "\(kind): \(script)")
                try? FileManager.default.removeItem(at: log)
            }
            for kind in [InstallCommand.Kind.automatic, .manual] {
                try run(kind, "echo noise >&2; exit 0", leaves: nil)
                try run(kind, "echo why >&2; exit 1", leaves: "why\n")
                // The installer put the log in place itself, and Skyline has opened again and read it.
                try run(kind, "echo why >&2; mv '\(folder.path)/Brian'\\''s log.txt.partial' '\(folder.path)/read'; exit 1", leaves: nil)
            }
            // Waiting for a Skyline in use isn't a failure, unless somebody asked for the update.
            try run(.automatic, "echo why >&2; exit 5", leaves: nil)
            try run(.manual, "echo why >&2; exit 5", leaves: "why\n")
        }
    }

    // MARK: Saying why

    @Test func automaticLogsNameTheirBuildAndNeverGetAnAlert() {
        for identity in identities {
            let name = InstallCommand.autoLogFileName(build: 301, token: "A1-B2", identity: identity)
            #expect(InstallCommand.isAutoLog(name, identity: identity))
            #expect(!InstallCommand.shownToUser(name, identity: identity))
            #expect(InstallCommand.autoLogBuild(name, identity: identity) == 301)
            #expect(InstallCommand.isUnfinishedAutoLog(name + ".partial", identity: identity))
            #expect(!InstallCommand.isUnfinishedAutoLog(name, identity: identity))
            #expect(!InstallCommand.isUnfinishedAutoLog(
                InstallCommand.manualLogFileName(token: "A1", identity: identity) + ".partial", identity: identity))
            for other in identities where other != identity {
                #expect(InstallCommand.autoLogBuild(name, identity: other) == nil)
                #expect(!InstallCommand.isUnfinishedAutoLog(name + ".partial", identity: other))
            }
        }
        // What builds up to 300 call theirs while they install 301.
        #expect(InstallCommand.isUnfinishedAutoLog("skyline-autoupdate-A1.txt.partial", identity: SkylineIdentity.defaultBundleID))
        #expect(InstallCommand.autoLogBuild("skyline-autoupdate-A1.txt", identity: SkylineIdentity.defaultBundleID) == nil)
    }

    @Test func aFailedBuildIsNotTriedAgainRightAway() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let failed = FailedInstall(build: 301, date: now, message: "")
        #expect(failed.holdsOff(version: 301, now: now.addingTimeInterval(60)))
        #expect(!failed.holdsOff(version: 302, now: now.addingTimeInterval(60)))
        #expect(!failed.holdsOff(version: 301, now: now.addingTimeInterval(AutoUpdateSchedule.interval)))
        // A clock that was wrong when it failed can't hold a build off for good.
        #expect(!failed.holdsOff(version: 301, now: now.addingTimeInterval(-AutoUpdateSchedule.interval)))
    }

    @Test func theInstallersReasonReadsAsASentence() {
        #expect(FailedInstall.message(log: "REFUSING: the new copy didn't start on this Mac (start probe failed); nothing changed.\n", installed: 300)
            == "Skyline is still on build 300.\nThe new copy didn't start on this Mac (start probe failed); nothing changed.")
        let unsigned = "REFUSING TO INSTALL: Skyline.app is not signed by the expected certificate.\n  allowed leaf SHA-1: 54F9\n  found: Signature=adhoc\nAsk Brian to publish Skyline again.\n"
        #expect(FailedInstall.message(log: unsigned, installed: 300)
            == "Skyline is still on build 300.\nSkyline.app is not signed by the expected certificate.\nAsk Brian to publish Skyline again.")
        let unopened = "The application cannot be opened.\n"
        #expect(FailedInstall.message(log: unopened + unopened + unopened + "Install failed (macOS couldn't open the new copy); previous version restored.\n", installed: 300)
            == "Skyline is still on build 300.\nThe application cannot be opened.\nInstall failed (macOS couldn't open the new copy); previous version restored.")
        #expect(FailedInstall.message(log: "\n", installed: 300)
            == "Skyline is still on build 300.\nThe installer stopped without saying why.")
    }

    @Test func aCopyOnDiskThatIsAlreadyNewerIsNotSuspicious() {
        #expect(InstallCommand.preflightRefusal(exitCode: 3) == .notNewer)
        #expect(InstallCommand.preflightRefusal(exitCode: 1) == .preflightFailed)
        #expect(InstallCommand.preflightRefusal(exitCode: 2) == .preflightFailed)
    }

    // MARK: Advice

    @Test func nobodyIsSentToTheInstallerInTheReleasesFolder() {
        for identity in identities {
            for reason in AutoUpdateReason.allCases {
                let body = ManualUpdateCopy.body(reason: reason, build: 301, identity: identity)
                for sentence in body.components(separatedBy: ". ") where sentence.contains("Install Skyline.command") {
                    #expect(sentence.contains("don't open anything in the releases folder"), "\(reason): \(sentence)")
                }
            }
        }
    }

    @Test func aSuspiciousUpdateComesWithASafeWayForward() {
        for identity in identities {
            for reason in [AutoUpdateReason.inconsistentFolder, .probeFailed, .preflightFailed] {
                let body = ManualUpdateCopy.body(reason: reason, build: 301, identity: identity)
                #expect(body.contains("don't open anything in the releases folder, including Install Skyline.command"))
                // Only the build Mac has Update Skyline.command, and people with the share copy don't have that Mac.
                #expect(body.contains("Ask Brian to publish Skyline again.") == SkylineIdentity.isShare(identity))
                #expect(body.contains("Use Update Skyline.command on the build Mac.") == !SkylineIdentity.isShare(identity))
            }
        }
    }

    // MARK: Update Skyline.command

    @Test func updateCommandHarness() throws {
        let result = try bash([root.appendingPathComponent("scripts/test-update-command.sh").path])
        #expect(result.status == 0, "update command harness failed:\n\(result.output)")
        #expect(result.output.contains("UPDATE COMMAND PASS"))
    }
}
