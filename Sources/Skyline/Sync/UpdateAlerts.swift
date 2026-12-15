import AppKit
import Foundation
import SkylineCore

/// Manual "Update Skyline…" for every identity. Alerts live here, not in the auto-update engine.
/// A build recorded as bad is not offered again. Install Skyline.command is the hand reinstall:
/// that downloaded script does not read update-bad-build.
@MainActor
enum UpdateAlerts {
    static func check() {
        guard !UpdateActivity.shared.isPending else { return }
        UpdateActivity.shared.phase = .confirming
        Task { @MainActor in
            var rearm = false
            defer { AutoUpdater.noteManualEnded(rearmNotCurrent: rearm) }
            switch await AutoUpdater.prepareManual() {
            case .current(let build):
                alert(title: "Skyline is up to date", body: ManualUpdateCopy.notNewer(build: build))
            case .refused(let reason):
                rearm = AutoUpdateRetry.rearmAfterManual(reason)
                let build = reason == .badBuild ? (ReleaseFeedIO.readBadBuild() ?? Updater.installedBuild) : Updater.installedBuild
                alert(title: "Couldn’t update Skyline", body: ManualUpdateCopy.body(reason: reason, build: build))
            case .ready(let version, let zip):
                let have = Updater.installedBuild
                let prompt = NSAlert()
                prompt.messageText = "Update Skyline to build \(version)?"
                prompt.informativeText = "This Mac has build \(have). Skyline checks the new app, then installs it. Cities stay on this Mac."
                prompt.addButton(withTitle: "Update")
                prompt.addButton(withTitle: "Cancel")
                guard prompt.runModal() == .alertFirstButtonReturn else { return }
                if let reason = await AutoUpdater.commitManual(version: version, zip: zip) {
                    alert(title: "Couldn’t update Skyline", body: ManualUpdateCopy.body(reason: reason, build: version))
                }
            }
        }
    }

    private static func alert(title: String, body: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        NSApp.activate()
        alert.runModal()
    }
}
