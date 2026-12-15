import AppKit
import CryptoKit
import Darwin
import Foundation
import os
import SkylineCore

/// Start probe for every identity. Exit 0 iff this bundle's id is the id the binary was baked with.
/// No other work: the caller runs this before stores, defaults, or the network.
enum StartProbeRunner {
    static func exit() -> Never {
        let code = StartProbe.exitCode(bundleIdentifier: Bundle.main.bundleIdentifier,
                                       bakedID: SkylineIdentity.bundleID)
        Darwin.exit(code)
    }
}

enum UpdatePrep: Sendable {
    case ready(version: Int, zip: URL)
    case current(Int)
    case refused(AutoUpdateReason)
}

/// Health marker for every variant. Armed at launch so a quit 5 s after relaunch still writes it.
@MainActor
enum UpdateHealth {
    private static var armed = false
    private static var wrote = false

    static func arm() {
        guard !armed else { return }
        armed = true
        let build = Updater.installedBuild
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(AutoUpdateSchedule.healthDelay))
            write(build: build, elapsed: AutoUpdateSchedule.healthDelay, trigger: .delay)
        }
    }

    static func writeOnOrderlyTermination() {
        write(build: Updater.installedBuild, elapsed: 0, trigger: .orderlyQuit)
    }

    private static func write(build: Int, elapsed: TimeInterval, trigger: UpdateHealthWrite.Trigger) {
        guard UpdateHealthWrite.shouldWrite(armed: armed, alreadyWrote: wrote, elapsed: elapsed, trigger: trigger) else {
            return
        }
        wrote = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url = SkylineIdentity.cacheDirectory(identity: SkylineIdentity.bundleID, home: home)
            .appendingPathComponent("update-health")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = UpdateHealthMarker.text(build: build, writtenAt: Date())
        try? Data(text.utf8).write(to: url, options: .atomic)
        AutoUpdater.removePreviousBackupsIfHealthy()
        print(AutoUpdateLog.stdoutLine(reason: .ok, build: build))
        fflush(stdout)
    }
}

/// One auto-update engine for the main, share, and QA identities. The feed resolver is the only
/// variant-gated piece. Failures are a reason code; this file does not present alerts.
@MainActor
enum AutoUpdater {
    static let defaultsKey = "updates.automatic.v1"
    private static let log = Logger(subsystem: SkylineLog.subsystem, category: "autoupdate")
    private static let gate = AutoUpdateGate(policy: .noVisibleWindow)
    private static var store: WeatherStore?
    private static var loop: Task<Void, Never>?
    private static var observersInstalled = false
    private static var checking = false
    private static var lastCheck: Date?
    private static var lastErrorLine: String?
    private static var launchCheckDone = false
    private static var retryBudget = AutoUpdateRetry.Budget()
    private static var readinessBudget = AutoUpdateRetry.ReadinessBudget()
    private static var retryTask: Task<Void, Never>?
    private static var feedSignals: FeedSignals?
    private static var watchedFolder: URL?
    private static var feedSnapshot = FeedWatchSnapshot()
    private static var feedSeeded = false
    private static var feedPendingCheck = false
    private static var lastFeedCheck: Date?
    private static var feedFollowUp: Task<Void, Never>?
    private static var feedCheckQueued = false
    private static var feeding = false

    static func attach(_ store: WeatherStore) { self.store = store }

    static var isEnabled: Bool {
        if forcedOff { return false }
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: defaultsKey) != nil else { return true }
        return defaults.bool(forKey: defaultsKey)
    }

    /// Launch-argument only, and only for share and QA. A stored default with the same name does not count.
    /// Main has no feed override and no off switch other than the Settings toggle.
    static var forcedOff: Bool {
        #if SKYLINE_SHARE || SKYLINE_QA_IDENTITY
        let raw = LaunchArguments.string("SkylineAutoUpdate")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return raw == "no" || raw == "false" || raw == "0"
        #else
        return false
        #endif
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
            cancelPendingRetry()
            stopFeedWatch()
        }
    }

    static func startAfterLaunch() {
        UpdateHealth.arm()
        removeStaleStages()
        installObservers()
        guard isEnabled else {
            stopFeedWatch()
            logReason(.disabled, build: Updater.installedBuild)
            return
        }
        startFeedWatch()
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

    /// Full decision path: readiness, then the gate, then preflight, then the gate again.
    /// Quiet-period retries, not-current feed retries, and feed-change signals call this same
    /// function. They do not skip a gate, and none of them grants install consent.
    static func runAutomatic() async {
        guard !checking else { return }
        checking = true
        defer {
            checking = false
            launchCheckDone = true
        }
        // This check replaces a sleeping retry. A follow-up is armed only if still needed.
        cancelPendingRetry()
        ReleaseFeedIO.clearStaleMarker()
        guard isEnabled else {
            logReason(.disabled, build: Updater.installedBuild)
            return
        }
        guard destination(logFailure: true) != nil else { return }
        let prep = await prepare(wait: true)
        lastCheck = Date()
        switch prep {
        case .current:
            logReason(.notNewer, build: Updater.installedBuild)
            readinessBudget = .init()
        case .refused(let reason):
            logReason(reason, build: Updater.installedBuild)
            scheduleReadinessRetry(reason)
        case .ready(let version, let zip):
            readinessBudget = .init()
            let before = gate.refusals(currentState(consent: false))
            if !before.isEmpty {
                logReason(before[0], build: version)
                scheduleRetryIfIdle(before)
                return
            }
            let code = await runInstaller(kind: .preflight, zip: zip, expectBuild: version, wait: true)
            guard code == 0 else {
                logReason(.preflightFailed, build: version)
                return
            }
            let after = gate.refusals(currentState(consent: false))
            if !after.isEmpty {
                logReason(after[0], build: version)
                scheduleRetryIfIdle(after)
                return
            }
            UpdateActivity.shared.phase = .installing
            guard spawn(kind: .automatic, zip: zip, expectBuild: version) else { return }
            AppExit.perform(.quitCompletely)
        }
    }

    static func prepareManual() async -> UpdatePrep {
        cancelPendingRetry()
        readinessBudget = .init()
        ReleaseFeedIO.clearStaleMarker()
        guard destination(logFailure: true) != nil else { return .refused(.destNotAllowed) }
        return await prepare(wait: true)
    }

    /// After the user clicks Update. Window, dropdown, and the quiet period are consent.
    /// Radar, in-flight, lock, and a bad build still refuse. Returns the reason to show, or nil after spawn.
    static func commitManual(version: Int, zip: URL) async -> AutoUpdateReason? {
        cancelPendingRetry()
        readinessBudget = .init()
        let code = await runInstaller(kind: .preflight, zip: zip, expectBuild: version, wait: true)
        guard code == 0 else {
            logReason(.preflightFailed, build: version)
            return .preflightFailed
        }
        if let reason = gate.refusal(currentState(consent: true)) {
            logReason(reason, build: version)
            return reason
        }
        UpdateActivity.shared.phase = .installing
        guard spawn(kind: .manual, zip: zip, expectBuild: version) else {
            UpdateActivity.shared.phase = .idle
            return .preflightFailed
        }
        AppExit.perform(.quitCompletely)
        return nil
    }

    static func removePreviousBackupsIfHealthy() {
        sweep(removeBackups: true)
    }

    private static func scheduleRetryIfIdle(_ reasons: [AutoUpdateReason]) {
        let (decision, budget) = AutoUpdateRetry.decide(reasons: reasons, budget: retryBudget, now: Date())
        retryBudget = budget
        guard case .retry(let after) = decision else { return }
        armRetry(after: after)
    }

    /// Feed files still downloading. Same single retry slot as the idle backoff.
    private static func scheduleReadinessRetry(_ reason: AutoUpdateReason) {
        let (decision, budget) = AutoUpdateRetry.decideReadiness(reason: reason, budget: readinessBudget, now: Date())
        readinessBudget = budget
        guard case .retry(let after) = decision else { return }
        armRetry(after: after)
    }

    /// The sleeper clears `retryTask` before running so this check can cancel a different pending retry.
    private static func armRetry(after: TimeInterval) {
        retryTask?.cancel()
        retryTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(after))
            if Task.isCancelled { return }
            retryTask = nil
            await runAutomatic()
        }
    }

    private static func cancelPendingRetry() {
        retryTask?.cancel()
        retryTask = nil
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
            let url = parent.appendingPathComponent(name)
            let date = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date()
            return LaunchSweep.Item(name: name, ageSeconds: Date().timeIntervalSince(date),
                                    bundleVersion: bundleVersion(at: url))
        }
        let marker = removeBackups ? healthMarkerBuild() : nil
        let remove = LaunchSweep.namesToRemove(
            items: items, destinationExists: FileManager.default.fileExists(atPath: dest),
            markerBuild: marker, runningBuild: Updater.installedBuild)
        for name in remove {
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    private static func bundleVersion(at app: URL) -> Int? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let obj = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        if let text = obj["CFBundleVersion"] as? String { return Int(text) }
        if let number = obj["CFBundleVersion"] as? Int { return number }
        return nil
    }

    private static func healthMarkerBuild() -> Int? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url = SkylineIdentity.cacheDirectory(identity: SkylineIdentity.bundleID, home: home)
            .appendingPathComponent("update-health")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return UpdateHealthMarker.parse(text)?.build
    }

    private static func installObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { noteActivate() }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { noteWindowClose(note.object as? NSWindow) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { noteWake() }
        }
    }

    /// Wake starts the small feed files downloading and restarts the metadata query, which
    /// otherwise stays quiet across sleep. A version that is not current yet arms the backoff
    /// even when the 30-minute foreground gap suppresses a full check. The zip stays put until
    /// a check sees a newer version. Completion of the download is the feed signal, not this wake.
    private static func noteWake() {
        if feedSignals == nil { startFeedWatch() }
        kickVersionAndSidecarIfNeeded()
        feedSignals?.restartQuery()
        let now = Date()
        let foreground = AutoUpdateSchedule.shouldCheckOnForeground(lastCheck: lastCheck, now: now, enabled: isEnabled)
        if !foreground, versionOrSidecarMissing(), retryTask == nil, isEnabled {
            scheduleReadinessRetry(.notCurrent)
        }
        guard foreground else { return }
        Task { await runAutomatic() }
    }

    /// The launch activation does not start the quiet period, so a no-window launch can install.
    /// A later activation does, and is throttled to 30 minutes. The re-check is separate.
    private static func noteActivate() {
        guard launchCheckDone else { return }
        store?.noteUpdateInteraction()
        guard AutoUpdateSchedule.shouldCheckOnForeground(lastCheck: lastCheck, now: Date(), enabled: isEnabled) else { return }
        Task { await runAutomatic() }
    }

    private static func noteWindowClose(_ window: NSWindow?) {
        guard let window else { return }
        let title = window.title
        if title == "Settings" || title == "Preferences" { store?.noteUpdateInteraction() }
    }

    private static func prepare(wait: Bool) async -> UpdatePrep {
        guard let feed = releasesFolder(logFailure: true) else { return .refused(.releasesDirRefused) }
        let timeout = wait ? AutoUpdateSchedule.downloadTimeout : 0
        let running = Updater.installedBuild
        let home = FileManager.default.homeDirectoryForCurrentUser
        let identity = SkylineIdentity.bundleID
        return await Task.detached(priority: .utility) {
            let versionURL = feed.appendingPathComponent("Skyline.version")
            let shaURL = feed.appendingPathComponent("Skyline.sha256")
            let zip = feed.appendingPathComponent("Skyline.zip")
            ReleaseFeedIO.kick(versionURL)
            ReleaseFeedIO.kick(shaURL)
            guard await ReleaseFeedIO.waitReady(versionURL, timeout: timeout),
                  await ReleaseFeedIO.waitReady(shaURL, timeout: timeout) else {
                return .refused(.notCurrent)
            }
            guard let version = ReleaseFeedIO.readInt(versionURL) else { return .refused(.inconsistentFolder) }
            let bad = ReleaseFeedIO.readBadBuild(home: home, identity: identity)
            let versionReady = ReleaseFileReadiness.isReady(ReleaseFeedIO.snapshot(versionURL))
            let sidecarReady = ReleaseFileReadiness.isReady(ReleaseFeedIO.snapshot(shaURL))
            if version <= running {
                return UpdateDecision.decide(.init(
                    versionReady: versionReady, sidecarReady: sidecarReady, zipReady: false,
                    version: version, running: running, badBuild: bad, sidecarSHA: nil, zipSHA: nil))
                    .asPrep(zip: zip)
            }
            if let bad, version <= bad { return .refused(.badBuild) }
            ReleaseFeedIO.kick(zip)
            let zipReady = await ReleaseFeedIO.waitReady(zip, timeout: timeout)
            let sidecar = ReleaseFeedIO.readSHA(shaURL)
            let zipSHA = zipReady ? ReleaseFeedIO.sha256(zip) : nil
            return UpdateDecision.decide(.init(
                versionReady: versionReady, sidecarReady: sidecarReady, zipReady: zipReady,
                version: version, running: running, badBuild: bad, sidecarSHA: sidecar, zipSHA: zipSHA))
                .asPrep(zip: zip)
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
        switch AutoUpdateDestination.resolve(input, bakedID: SkylineIdentity.bundleID) {
        case .success(let path):
            return path
        case .failure(let reason):
            if logFailure { logReason(reason, build: Updater.installedBuild) }
            return nil
        }
    }

    private static func releasesFolder(logFailure: Bool) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let docs = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        let cloud = FileManager.default.fileExists(atPath: docs.path)
        guard let resolved = FeedResolver.resolve(home: home, arguments: CommandLine.arguments, cloudDocsPresent: cloud) else {
            if logFailure { logReason(.releasesDirRefused, build: Updater.installedBuild) }
            return nil
        }
        #if SKYLINE_SHARE || SKYLINE_QA_IDENTITY
        if ShareReleasesDirectory.validate(url: resolved.folder, fileExists: { FileManager.default.fileExists(atPath: $0) }) != nil {
            if logFailure { logReason(.releasesDirRefused, build: Updater.installedBuild) }
            return nil
        }
        #endif
        return resolved.folder
    }

    private static func currentState(consent: Bool) -> AutoUpdateGate.State {
        let quiet: TimeInterval?
        if let since = store?.updateQuietSince {
            quiet = Date().timeIntervalSince(since)
        } else {
            quiet = nil
        }
        let windows = visibleChrome()
        return AutoUpdateGate.State(
            radarPlaying: store?.radar.isPlaying == true,
            scrubbing: store?.radar.isScrubbingRadar == true || store?.isScrubbing == true,
            windowVisible: store?.isMainWindowVisible == true || windows.main,
            dropdownOpen: MenuExtraGate.dropdownOpen(
                .init(flag: store?.menuExtraOpen == true,
                      openedAt: store?.menuExtraOpenedAt,
                      hotkeyPanelOpen: GlobalHotkey.isPanelOpen,
                      panel: store?.menuExtraPanelPresence() ?? .unknown),
                now: Date()),
            updateInFlight: UpdateActivity.shared.isPending,
            markerPresent: ReleaseFeedIO.markerPresent(),
            lockPresent: ReleaseFeedIO.lockExists(),
            settingsVisible: windows.settings,
            alertOrSheetVisible: windows.alert,
            secondsSinceQuietMark: quiet,
            manualConsent: consent)
    }

    private static func visibleChrome() -> (main: Bool, settings: Bool, alert: Bool) {
        var main = false
        var settings = false
        var alert = NSApp.modalWindow != nil
        for window in NSApp.windows {
            if window.attachedSheet != nil { alert = true }
            guard window.isVisible else { continue }
            let title = window.title
            let id = window.identifier?.rawValue ?? ""
            if id == SceneID.main || id.hasPrefix("main-") || (title == "Skyline" && AppExit.isAppWindow(window)) {
                main = true
            }
            if title == "Settings" || title == "Preferences" { settings = true }
        }
        return (main, settings, alert)
    }

    @discardableResult
    private static func spawn(kind: InstallCommand.Kind, zip: URL, expectBuild: Int) -> Bool {
        guard let invocation = invocation(kind: kind, zip: zip, expectBuild: expectBuild) else { return false }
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
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    private static func runInstaller(kind: InstallCommand.Kind, zip: URL, expectBuild: Int, wait: Bool) async -> Int32 {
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

    private static func invocation(kind: InstallCommand.Kind, zip: URL, expectBuild: Int) -> InstallCommand.Invocation? {
        guard let dest = destination(logFailure: false),
              let installer = Bundle.main.path(forResource: "install-verified", ofType: "sh") else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let identity = SkylineIdentity.bundleID
        let prefix = kind == .automatic
            ? InstallCommand.autoLogPrefix(identity: identity)
            : InstallCommand.manualLogPrefix(identity: identity)
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/\(prefix)\(UUID().uuidString).txt")
        return InstallCommand.make(
            kind: kind, installer: installer, zip: zip.path, expectBuild: expectBuild,
            newerThan: Updater.installedBuild, dest: dest, home: home, tmpdir: tmp, resultLog: logURL.path)
    }

    private static func logReason(_ reason: AutoUpdateReason, build: Int) {
        lastErrorLine = "Last update check: \(reason.rawValue)."
        logLine(reason, build: build)
    }

    /// Trigger lines use the same text as a result, without replacing the Settings status.
    private static func logTrigger(_ reason: AutoUpdateReason, build: Int) {
        logLine(reason, build: build)
    }

    private static func logLine(_ reason: AutoUpdateReason, build: Int) {
        log.error("autoupdate reason=\(reason.rawValue, privacy: .public) build=\(build, privacy: .public)")
        print(AutoUpdateLog.stdoutLine(reason: reason, build: build))
        fflush(stdout)
    }

    private static func startFeedWatch() {
        guard feedSignals == nil, let folder = releasesFolder(logFailure: false) else { return }
        watchedFolder = folder
        let signals = FeedSignals(folder: folder) { noteFeedActivity() }
        signals.start()
        feedSignals = signals
    }

    private static func stopFeedWatch() {
        feedSignals?.stop()
        feedSignals = nil
        feedFollowUp?.cancel()
        feedFollowUp = nil
        feedSnapshot = FeedWatchSnapshot()
        feedSeeded = false
        feedPendingCheck = false
        feedCheckQueued = false
        watchedFolder = nil
    }

    /// Metadata query and the file presenter both land here. The stat is the source of truth;
    /// a repeat with the same snapshot does not check.
    private static func noteFeedActivity() {
        if feeding { return }
        feeding = true
        defer { feeding = false }
        let decision = FeedWatch.decide(.init(
            previous: feedSnapshot,
            current: currentFeedSnapshot(),
            seeded: feedSeeded,
            pendingCheck: feedPendingCheck,
            enabled: isEnabled,
            checkInFlight: checking || feedCheckQueued,
            lastFeedCheck: lastFeedCheck,
            now: Date(),
            retryArmed: retryTask != nil))
        feedSnapshot = decision.snapshot
        feedSeeded = decision.seeded
        feedPendingCheck = decision.pendingCheck
        switch decision.kind {
        case .ignore:
            break
        case .requestDownload(let armRetry):
            kickVersionAndSidecarIfNeeded()
            if armRetry, launchCheckDone { scheduleReadinessRetry(.notCurrent) }
        case .check:
            beginFeedCheck()
        case .checkLater(let at):
            armFeedFollowUp(at: at)
        }
    }

    private static func beginFeedCheck() {
        let now = Date()
        guard AutoUpdateSchedule.shouldRun(trigger: .feedChanged, lastCheck: lastCheck, now: now, enabled: isEnabled) else {
            return
        }
        if checking || feedCheckQueued {
            feedPendingCheck = true
            armFeedFollowUp(at: now.addingTimeInterval(FeedWatch.minimumGap))
            return
        }
        feedCheckQueued = true
        lastFeedCheck = now
        feedPendingCheck = false
        feedFollowUp?.cancel()
        feedFollowUp = nil
        logTrigger(.feedChanged, build: Updater.installedBuild)
        Task { @MainActor in
            if checking {
                feedPendingCheck = true
                feedCheckQueued = false
                armFeedFollowUp(at: Date().addingTimeInterval(FeedWatch.minimumGap))
                return
            }
            await runAutomatic()
            feedCheckQueued = false
            if feedPendingCheck { noteFeedActivity() }
        }
    }

    private static func armFeedFollowUp(at date: Date) {
        feedFollowUp?.cancel()
        let delay = max(0, date.timeIntervalSinceNow)
        feedFollowUp = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            feedFollowUp = nil
            noteFeedActivity()
        }
    }

    private static func kickVersionAndSidecarIfNeeded() {
        guard let folder = watchedFolder else { return }
        for name in [FeedWatch.versionName, FeedWatch.sidecarName] {
            let url = folder.appendingPathComponent(name)
            if !ReleaseFeedIO.isReady(url) { ReleaseFeedIO.kick(url) }
        }
    }

    private static func versionOrSidecarMissing() -> Bool {
        guard let folder = watchedFolder else { return false }
        for name in [FeedWatch.versionName, FeedWatch.sidecarName] {
            if !ReleaseFeedIO.isReady(folder.appendingPathComponent(name)) { return true }
        }
        return false
    }

    private static func currentFeedSnapshot() -> FeedWatchSnapshot {
        guard let folder = watchedFolder else { return FeedWatchSnapshot() }
        return FeedWatchSnapshot(files: FeedWatch.fileNames.map { feedFileState(folder: folder, name: $0) })
    }

    private static func feedFileState(folder: URL, name: String) -> FeedFileState {
        let url = folder.appendingPathComponent(name)
        var base = ReleaseFeedIO.snapshot(url)
        if !base.exists {
            let placeholder = folder.appendingPathComponent("." + name + ".icloud")
            if FileManager.default.fileExists(atPath: placeholder.path) {
                base = UbiquitousSnapshot(
                    exists: true, isRegularFile: false, size: 0, isUbiquitous: true, downloadStatus: "notDownloaded")
            }
        }
        let modified = base.exists
            ? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            : nil
        return FeedFileState(
            name: name, exists: base.exists, isRegularFile: base.isRegularFile, size: base.size,
            isUbiquitous: base.isUbiquitous, downloadStatus: base.downloadStatus, contentModifiedAt: modified)
    }
}

private extension UpdateDecision.Outcome {
    func asPrep(zip: URL) -> UpdatePrep {
        switch self {
        case .current(let build): return .current(build)
        case .notCurrent: return .refused(.notCurrent)
        case .refused(let reason): return .refused(reason)
        case .ready(let version): return .ready(version: version, zip: zip)
        }
    }
}

enum ReleaseFeedIO {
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

    static func readBadBuild(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                             identity: String = SkylineIdentity.bundleID) -> Int? {
        let url = SkylineIdentity.cacheDirectory(identity: identity, home: home)
            .appendingPathComponent("update-bad-build")
        return readInt(url)
    }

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
        let name = InstallCommand.lockName(identity: SkylineIdentity.bundleID)
        let url = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path)
    }
}
