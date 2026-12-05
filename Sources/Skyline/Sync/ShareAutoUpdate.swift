#if SKYLINE_SHARE
import AppKit
import CryptoKit
import Darwin
import Foundation
import os
import SkylineCore

/// Share-only start probe (C1). Runs before any UI, network, defaults write, or data-directory access.
enum ShareStartProbe {
    static func passes(bundleIdentifier: String?, infoLoaded: Bool) -> Bool {
        SkylineIdentity.isShareBuild
            && SkylineIdentity.bundleID == SkylineIdentity.shareBundleID
            && bundleIdentifier == SkylineIdentity.shareBundleID
            && infoLoaded
    }

    static func exit() -> Never {
        let infoLoaded = Bundle.main.infoDictionary?["CFBundleIdentifier"] != nil
        let ok = passes(bundleIdentifier: Bundle.main.bundleIdentifier, infoLoaded: infoLoaded)
        Darwin.exit(ok ? 0 : 1)
    }
}

enum ShareUpdatePrep: Sendable {
    case ready(version: Int, zip: URL)
    case current(Int)
    case refused(AutoUpdateReason)
}

/// Writes `Caches/<share id>/update-health` after the run loop has been up, and on an orderly quit.
@MainActor
enum ShareHealth {
    private static var armed = false
    private static var wrote = false

    static func arm() {
        guard !armed else { return }
        armed = true
        let build = Updater.installedBuild
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(AutoUpdateSchedule.healthDelay))
            write(build: build)
        }
    }

    static func writeOnOrderlyTermination() {
        guard armed else { return }
        write(build: Updater.installedBuild)
    }

    private static func write(build: Int) {
        guard !wrote else { return }
        wrote = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url = SkylineIdentity.cacheDirectory(identity: SkylineIdentity.bundleID, home: home)
            .appendingPathComponent("update-health")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = UpdateHealthMarker.text(build: build, writtenAt: Date())
        try? Data(text.utf8).write(to: url, options: .atomic)
        ShareAutoUpdate.removePreviousBackupsIfHealthy()
        print("[share-update] reason=\(AutoUpdateReason.ok.rawValue) build=\(build)")
        fflush(stdout)
    }
}

/// Share auto-update engine. Failures are a reason code on os_log and stdout.
@MainActor
enum ShareAutoUpdate {
    static let defaultsKey = "updates.automatic.v1"
    static var suppressAtQuit = false
    private static let log = Logger(subsystem: SkylineLog.subsystem, category: "share-update")
    private static let gate = AutoUpdateGate(policy: .noVisibleWindow)
    private static var store: WeatherStore?
    private static var loop: Task<Void, Never>?
    private static var observersInstalled = false
    private static var checking = false
    private static var lastCheck: Date?
    private static var lastErrorLine: String?

    static func attach(_ store: WeatherStore) { self.store = store }

    static var isEnabled: Bool {
        if forcedOff { return false }
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: defaultsKey) != nil else { return true }
        return defaults.bool(forKey: defaultsKey)
    }

    /// Launch-argument only. A stored default with the same name does not count.
    static var forcedOff: Bool {
        let raw = LaunchArguments.string("SkylineAutoUpdate")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return raw == "no" || raw == "false" || raw == "0"
    }

    static var statusLine: String {
        if let lastErrorLine { return lastErrorLine }
        if let lastCheck {
            return "Last checked \(lastCheck.formatted(date: .abbreviated, time: .shortened))."
        }
        return isEnabled ? "Automatic updates are on." : "Automatic updates are off."
    }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: defaultsKey)
        if on {
            startAfterLaunch()
        } else {
            loop?.cancel()
            loop = nil
        }
    }

    static func startAfterLaunch() {
        ShareHealth.arm()
        removeStaleStages()
        installWakeObservers()
        guard isEnabled else {
            logReason(.disabled, build: Updater.installedBuild)
            return
        }
        guard loop == nil else { return }
        loop = Task { @MainActor in
            await Task.yield()
            await runAutomatic()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(AutoUpdateSchedule.interval))
                if Task.isCancelled { return }
                await runAutomatic()
            }
        }
    }

    static func beginAtQuitInstall() {
        guard !checking, !suppressAtQuit, isEnabled else { return }
        let state = currentState(atQuit: true, userInitiated: true)
        if let reason = gate.refusal(state) {
            logReason(reason, build: Updater.installedBuild)
            return
        }
        guard let feed = releasesFolder(logFailure: true) else { return }
        let versionURL = feed.appendingPathComponent("Skyline.version")
        let shaURL = feed.appendingPathComponent("Skyline.sha256")
        let zip = feed.appendingPathComponent("Skyline.zip")
        guard ShareFeedIO.isReady(versionURL), ShareFeedIO.isReady(shaURL), ShareFeedIO.isReady(zip) else {
            logReason(.notCurrent, build: Updater.installedBuild)
            return
        }
        guard let version = ShareFeedIO.readInt(versionURL), version > Updater.installedBuild else { return }
        if let bad = ShareFeedIO.readBadBuild(), version <= bad {
            logReason(.badBuild, build: version)
            return
        }
        spawn(kind: .atQuit, zip: zip, expectBuild: version)
    }

    static func runAutomatic() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        ShareFeedIO.clearStaleMarker()
        guard isEnabled else {
            logReason(.disabled, build: Updater.installedBuild)
            return
        }
        guard destination(logFailure: true) != nil else { return }
        switch await prepare(wait: true) {
        case .current:
            lastCheck = Date()
            logReason(.notNewer, build: Updater.installedBuild)
        case .refused(let reason):
            lastCheck = Date()
            logReason(reason, build: Updater.installedBuild)
        case .ready(let version, let zip):
            lastCheck = Date()
            let code = await runInstaller(kind: .preflight, zip: zip, expectBuild: version, wait: true)
            guard code == 0 else {
                logReason(.preflightFailed, build: version)
                return
            }
            if let reason = gate.refusal(currentState(atQuit: false, userInitiated: false)) {
                logReason(reason, build: version)
                return
            }
            suppressAtQuit = true
            UpdateActivity.shared.phase = .installing
            spawn(kind: .automatic, zip: zip, expectBuild: version)
            AppExit.perform(.quitCompletely)
        }
    }

    /// Manual path: materialize the feed, then let the caller show an alert. No alert in this function.
    static func prepareManual() async -> ShareUpdatePrep {
        ShareFeedIO.clearStaleMarker()
        guard destination(logFailure: true) != nil else { return .refused(.destNotAllowed) }
        return await prepare(wait: true)
    }

    static func commitManual(version: Int, zip: URL) async {
        let code = await runInstaller(kind: .preflight, zip: zip, expectBuild: version, wait: true)
        guard code == 0 else {
            logReason(.preflightFailed, build: version)
            return
        }
        if let reason = gate.refusal(currentState(atQuit: false, userInitiated: false)) {
            logReason(reason, build: version)
            return
        }
        suppressAtQuit = true
        UpdateActivity.shared.phase = .installing
        spawn(kind: .manual, zip: zip, expectBuild: version)
        AppExit.perform(.quitCompletely)
    }

    static func removePreviousBackupsIfHealthy() {
        sweep(removeBackups: true)
    }

    private static func removeStaleStages() {
        sweep(removeBackups: false)
    }

    private static func sweep(removeBackups: Bool) {
        guard let dest = destination(logFailure: false) else { return }
        let parent = URL(fileURLWithPath: dest).deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        let items: [LaunchSweep.Item] = names.compactMap { name in
            guard name.contains(".Skyline.app.previous.") || name.contains(".Skyline.app.new.") else { return nil }
            let path = parent.appendingPathComponent(name).path
            let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? Date()
            return LaunchSweep.Item(name: name, ageSeconds: Date().timeIntervalSince(date))
        }
        let remove = LaunchSweep.namesToRemove(
            items: items,
            destinationExists: FileManager.default.fileExists(atPath: dest),
            healthMatchesRunningBuild: removeBackups)
        for name in remove {
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    private static func installWakeObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { noteForeground() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { noteForeground() }
        }
    }

    private static func noteForeground() {
        guard AutoUpdateSchedule.shouldCheck(lastCheck: lastCheck, now: Date(), enabled: isEnabled) else { return }
        Task { await runAutomatic() }
    }

    private static func prepare(wait: Bool) async -> ShareUpdatePrep {
        guard let feed = releasesFolder(logFailure: true) else { return .refused(.releasesDirRefused) }
        let timeout = wait ? AutoUpdateSchedule.downloadTimeout : 0
        let running = Updater.installedBuild
        let home = FileManager.default.homeDirectoryForCurrentUser
        return await Task.detached(priority: .utility) {
            let versionURL = feed.appendingPathComponent("Skyline.version")
            let shaURL = feed.appendingPathComponent("Skyline.sha256")
            let zip = feed.appendingPathComponent("Skyline.zip")
            ShareFeedIO.kick(versionURL)
            ShareFeedIO.kick(shaURL)
            guard await ShareFeedIO.waitReady(versionURL, timeout: timeout),
                  await ShareFeedIO.waitReady(shaURL, timeout: timeout) else {
                return .refused(.notCurrent)
            }
            guard let version = ShareFeedIO.readInt(versionURL) else { return .refused(.inconsistentFolder) }
            if version <= running { return .current(running) }
            if let bad = ShareFeedIO.readBadBuild(home: home), version <= bad { return .refused(.badBuild) }
            ShareFeedIO.kick(zip)
            guard await ShareFeedIO.waitReady(zip, timeout: timeout) else { return .refused(.notCurrent) }
            guard let sidecar = ShareFeedIO.readSHA(shaURL), let zipSHA = ShareFeedIO.sha256(zip),
                  ReleaseSet.refusal(version: version, running: running, badBuild: ShareFeedIO.readBadBuild(home: home),
                                     sidecarSHA: sidecar, zipSHA: zipSHA) == nil else {
                return .refused(.inconsistentFolder)
            }
            return .ready(version: version, zip: zip)
        }.value
    }

    @discardableResult
    private static func destination(logFailure: Bool) -> String? {
        let bundle = Bundle.main
        let raw = bundle.bundleURL
        let resolved = raw.resolvingSymlinksInPath()
        let parent = resolved.deletingLastPathComponent()
        let writable = FileManager.default.isWritableFile(atPath: parent.path)
        let values = try? parent.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        let link = (try? raw.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
        let input = AutoUpdateDestination.Input(
            bundleIdentifier: bundle.bundleIdentifier ?? "",
            path: resolved.path,
            isApp: resolved.pathExtension == "app",
            isSymlink: link,
            parentWritable: writable,
            isTranslocated: resolved.path.contains("AppTranslocation"),
            isReadOnly: values?.volumeIsReadOnly == true,
            home: FileManager.default.homeDirectoryForCurrentUser.path)
        switch AutoUpdateDestination.resolve(input) {
        case .success(let path):
            return path
        case .failure(let reason):
            if logFailure { logReason(reason, build: Updater.installedBuild) }
            return nil
        }
    }

    private static func releasesFolder(logFailure: Bool) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url: URL
        if let override = LaunchArguments.string("SkylineReleasesDir") {
            url = URL(fileURLWithPath: override, isDirectory: true)
        } else if let paths = ReleaseFeed.paths(identity: SkylineIdentity.shareBundleID, home: home) {
            url = paths.folder
        } else {
            if logFailure { logReason(.releasesDirRefused, build: Updater.installedBuild) }
            return nil
        }
        if ShareReleasesDirectory.validate(url: url, fileExists: { FileManager.default.fileExists(atPath: $0) }) != nil {
            if logFailure { logReason(.releasesDirRefused, build: Updater.installedBuild) }
            return nil
        }
        return url
    }

    private static func currentState(atQuit: Bool, userInitiated: Bool) -> AutoUpdateGate.State {
        AutoUpdateGate.State(
            radarPlaying: store?.radar.isPlaying == true,
            scrubbing: store?.radar.isScrubbingRadar == true || store?.isScrubbing == true,
            windowVisible: store?.isMainWindowVisible == true,
            dropdownOpen: MenuExtraGate.dropdownOpen(
                .init(flag: store?.menuExtraOpen == true,
                      openedAt: store?.menuExtraOpenedAt,
                      hotkeyPanelOpen: GlobalHotkey.isPanelOpen,
                      panel: store?.menuExtraPanelPresence() ?? .unknown),
                now: Date()),
            updateInFlight: UpdateActivity.shared.isPending,
            markerPresent: ShareFeedIO.markerPresent(),
            lockPresent: ShareFeedIO.lockExists(),
            atQuit: atQuit,
            userInitiatedQuit: userInitiated)
    }

    private static func spawn(kind: ShareInstallCommand.Kind, zip: URL, expectBuild: Int) {
        guard let invocation = invocation(kind: kind, zip: zip, expectBuild: expectBuild) else { return }
        let marker = SkylineIdentity.updateMarkerURL(identity: SkylineIdentity.bundleID,
                                                    home: FileManager.default.homeDirectoryForCurrentUser)
        try? FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("\(ProcessInfo.processInfo.processIdentifier)\n".utf8).write(to: marker, options: .atomic)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", invocation.shell]
        process.environment = invocation.environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private static func runInstaller(kind: ShareInstallCommand.Kind, zip: URL, expectBuild: Int, wait: Bool) async -> Int32 {
        guard let invocation = invocation(kind: kind, zip: zip, expectBuild: expectBuild) else { return 1 }
        return await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = invocation.installerArguments
            process.environment = invocation.environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do { try process.run() } catch { return 1 }
            if wait {
                process.waitUntilExit()
                return process.terminationStatus
            }
            return 0
        }.value
    }

    private static func invocation(kind: ShareInstallCommand.Kind, zip: URL, expectBuild: Int) -> ShareInstallCommand.Invocation? {
        guard let dest = destination(logFailure: false),
              let installer = Bundle.main.path(forResource: "install-verified", ofType: "sh") else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/\(ShareInstallCommand.logPrefix)\(UUID().uuidString).txt")
        return ShareInstallCommand.make(
            kind: kind, installer: installer, zip: zip.path, expectBuild: expectBuild,
            newerThan: Updater.installedBuild, dest: dest, home: home, tmpdir: tmp, resultLog: logURL.path)
    }

    private static func logReason(_ reason: AutoUpdateReason, build: Int) {
        lastErrorLine = "Last update check: \(reason.rawValue)."
        log.error("share-update reason=\(reason.rawValue, privacy: .public) build=\(build, privacy: .public)")
        print("[share-update] reason=\(reason.rawValue) build=\(build)")
        fflush(stdout)
    }
}

enum ShareFeedIO {
    static func kick(_ url: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    static func snapshot(_ url: URL) -> UbiquitousSnapshot {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .fileSizeKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey
        ]
        guard FileManager.default.fileExists(atPath: url.path) else {
            return UbiquitousSnapshot(exists: false, isRegularFile: false, size: 0, isUbiquitous: false, downloadStatus: nil)
        }
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return UbiquitousSnapshot(exists: true, isRegularFile: false, size: 0, isUbiquitous: false, downloadStatus: nil)
        }
        let status: String?
        if let downloading = values.ubiquitousItemDownloadingStatus {
            switch downloading {
            case .current: status = "current"
            case .downloaded: status = "downloaded"
            case .notDownloaded: status = "notDownloaded"
            default: status = "other"
            }
        } else {
            status = nil
        }
        return UbiquitousSnapshot(
            exists: true,
            isRegularFile: values.isRegularFile == true,
            size: Int64(values.fileSize ?? 0),
            isUbiquitous: values.isUbiquitousItem == true,
            downloadStatus: status)
    }

    static func isReady(_ url: URL) -> Bool { ReleaseFileReadiness.isReady(snapshot(url)) }

    static func waitReady(_ url: URL, timeout: TimeInterval) async -> Bool {
        if isReady(url) { return true }
        if timeout <= 0 { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isReady(url) { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return isReady(url)
    }

    static func readInt(_ url: URL) -> Int? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func readSHA(_ url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isWhitespace).first.map(String.init)
    }

    static func sha256(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func readBadBuild(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int? {
        let url = SkylineIdentity.cacheDirectory(identity: SkylineIdentity.bundleID, home: home)
            .appendingPathComponent("update-bad-build")
        return readInt(url)
    }

    /// A marker whose process is gone is not an in-flight update.
    static func markerPresent() -> Bool {
        let url = SkylineIdentity.updateMarkerURL(
            identity: SkylineIdentity.bundleID, home: FileManager.default.homeDirectoryForCurrentUser)
        guard let pid = readPID(url) else { return false }
        return processAlive(pid)
    }

    static func clearStaleMarker() {
        let url = SkylineIdentity.updateMarkerURL(
            identity: SkylineIdentity.bundleID, home: FileManager.default.homeDirectoryForCurrentUser)
        guard let pid = readPID(url) else { return }
        let ours = pid == ProcessInfo.processInfo.processIdentifier
        if !processAlive(pid) || ours {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func readPID(_ url: URL) -> Int32? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return Int32(line.trimmingCharacters(in: .whitespaces))
    }

    private static func processAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0
    }

    static func lockExists() -> Bool {
        let base = ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp"
        let url = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(ShareInstallCommand.lockName)
        return FileManager.default.fileExists(atPath: url.path)
    }
}
#endif
