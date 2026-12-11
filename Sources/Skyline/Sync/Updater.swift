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

    var isPending: Bool { phase != .idle }

    /// Set while iCloud is still materializing the zip. Nil the rest of the time, so idle menu titles stay put.
    var downloadingTitle: String? {
        if case .downloading(let build) = phase {
            return UpdateGate.downloadingTitle(build: build)
        }
        return nil
    }

    private init() {}
}

/// Installed build number, and the manual-update failure log for this identity.
/// Automatic logs use a different prefix and are never shown.
/// New builds appear in the feed only after `./build-app.sh --publish` on the build Mac.
@MainActor
enum Updater {
    static var installedBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    /// After a failed manual Update Skyline… the installer leaves a log; show the newest one and remove them.
    /// Share and QA read only their own prefix, so they do not touch another identity's logs.
    static func showUpdateResultIfNeeded() {
        let identity = SkylineIdentity.bundleID
        let logs = failureLogURLs(identity: identity)
        guard !logs.isEmpty else { return }
        let body = logs.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        logs.forEach { try? FileManager.default.removeItem(at: $0) }
        guard let body else { return }
        let alert = NSAlert()
        alert.messageText = "Couldn’t update Skyline"
        alert.informativeText = body
        NSApp.activate()
        alert.runModal()
    }

    private static func failureLogURLs(identity: String) -> [URL] {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        let logs = files.filter { InstallCommand.shownToUser($0.lastPathComponent, identity: identity) }
        return logs.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
    }
}
