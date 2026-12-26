import AppKit
import Foundation
import Observation
import SkylineCore

/// In-memory "an update click is already in progress" flag the menus observe. The on-disk marker and
/// the installer's lock cover a second process; this covers a second click in this one.
@MainActor
@Observable
final class UpdateActivity {
    static let shared = UpdateActivity()

    enum Phase: Equatable {
        case idle
        case confirming
        case downloading(Int)
        case installing
    }

    var phase: Phase = .idle

    /// Why the last automatic update didn't go in. The dropdown and Settings show it, because an alert would stop the next one.
    var failure: String?

    /// How the last update check ended, the build it was about, and when the feed was last read. Settings turns
    /// these into a sentence (`AutoUpdateStatus`), and reads them here so the row changes when they do.
    var lastReason: AutoUpdateReason?
    var lastReasonBuild = 0
    var lastCheck: Date?

    var isPending: Bool { phase != .idle }

    /// What the update button says while a build is downloading or going in. Nil the rest of the time, so idle menu titles stay put.
    var busyTitle: String? {
        switch phase {
        case .idle, .confirming: return nil
        case .downloading(let build): return UpdateGate.downloadingTitle(build: build)
        case .installing: return UpdateGate.installingTitle
        }
    }

    private init() {}
}

/// Installed build number, and the logs this identity's updates leave when they fail.
/// New builds appear in the feed only after `./build-app.sh --publish` on the build Mac.
@MainActor
enum Updater {
    static var installedBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    /// After a failed manual Update Skyline… that closed Skyline, say why once it's open again.
    static func showUpdateResultIfNeeded() {
        guard let body = takeManualFailure() else { return }
        let alert = NSAlert()
        alert.messageText = "Couldn’t update Skyline"
        alert.informativeText = body
        NSApp.activate()
        alert.runModal()
    }

    /// What the newest manual failure log says. Removes them all.
    static func takeManualFailure() -> String? {
        let found = logs { InstallCommand.shownToUser($0, identity: SkylineIdentity.bundleID) }
        let body = found.compactMap { try? String(contentsOf: $0.url, encoding: .utf8) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        found.forEach { try? FileManager.default.removeItem(at: $0.url) }
        return body.map { FailedInstall.message(log: $0, installed: installedBuild) }
    }

    /// The last automatic update that didn't go in, unless this copy is already that build or a newer one.
    static func failedInstall() -> FailedInstall? {
        let identity = SkylineIdentity.bundleID
        for log in logs(where: { InstallCommand.isAutoLog($0, identity: identity) }) {
            guard let build = InstallCommand.autoLogBuild(log.url.lastPathComponent, identity: identity), build > installedBuild,
                  let text = try? String(contentsOf: log.url, encoding: .utf8) else { continue }
            return FailedInstall(build: build, date: log.date, message: FailedInstall.message(log: text, installed: installedBuild))
        }
        return nil
    }

    static func clearFailedInstalls() {
        logs { InstallCommand.isAutoLog($0, identity: SkylineIdentity.bundleID) }
            .forEach { try? FileManager.default.removeItem(at: $0.url) }
    }

    /// True while an automatic update's installer is still writing its log. An older leftover doesn't count.
    static func automaticInstallIsRunning() -> Bool {
        logs { InstallCommand.isUnfinishedAutoLog($0, identity: SkylineIdentity.bundleID) }
            .contains { Date().timeIntervalSince($0.date) < AutoUpdateSchedule.installerLimit }
    }

    /// Newest first. Each identity has its own prefixes, so share and QA don't touch another identity's logs.
    private static func logs(where isWanted: (String) -> Bool) -> [(url: URL, date: Date)] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { isWanted($0.lastPathComponent) }
            .map { file in
                let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return (url: file, date: date ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
    }
}
