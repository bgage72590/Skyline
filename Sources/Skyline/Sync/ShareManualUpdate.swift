#if SKYLINE_SHARE
import AppKit
import Foundation
import SkylineCore

/// Manual "Update Skyline…" for the share build. Alerts live here, not in the auto-update engine.
@MainActor
enum ShareManualUpdate {
    static func check() {
        Task { @MainActor in
            switch await ShareAutoUpdate.prepareManual() {
            case .current(let build):
                alert(title: "Skyline is up to date",
                      body: "This Mac has build \(build). Updates come from iCloud Drive/Skyline-Releases.")
            case .refused(let reason):
                alert(title: "Couldn’t update Skyline",
                      body: "Nothing changed (\(reason.rawValue)). Updates come from iCloud Drive/Skyline-Releases.")
            case .ready(let version, let zip):
                let have = Updater.installedBuild
                let prompt = NSAlert()
                prompt.messageText = "Update Skyline to build \(version)?"
                prompt.informativeText = "This Mac has build \(have). The new app is checked against Skyline-Releases, then installed. Cities stay on this Mac."
                prompt.addButton(withTitle: "Update")
                prompt.addButton(withTitle: "Cancel")
                guard prompt.runModal() == .alertFirstButtonReturn else { return }
                await ShareAutoUpdate.commitManual(version: version, zip: zip)
            }
        }
    }

    /// A failed manual update leaves a share-prefixed log. Auto-update logs are removed by the wrapper.
    static func showResultIfNeeded() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let logs = files.filter { ShareInstallCommand.isShareFailureLogName($0.lastPathComponent) }
        guard !logs.isEmpty else { return }
        let body = logs.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        logs.forEach { try? FileManager.default.removeItem(at: $0) }
        guard let body else { return }
        alert(title: "Couldn’t update Skyline", body: body)
    }

    private static func alert(title: String, body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        NSApp.activate()
        alert.runModal()
    }
}
#endif
