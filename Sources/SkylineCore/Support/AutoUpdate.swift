import Foundation

/// Why a share auto-update stopped. Fixed strings only; paths are never interpolated into these codes.
public enum AutoUpdateReason: String, Equatable, Sendable, Error, CaseIterable {
    case destNotAllowed = "dest_not_allowed"
    case notShareIdentity = "not_share_identity"
    case notApp = "not_app"
    case symlink = "symlink"
    case parentNotWritable = "parent_not_writable"
    case translocated = "translocated"
    case readOnly = "read_only"
    case radarPlaying = "radar_playing"
    case scrubbing = "scrubbing"
    case windowVisible = "window_visible"
    case dropdownOpen = "dropdown_open"
    case quietPeriod = "quiet_period"
    case inFlight = "in_flight"
    case preflightFailed = "preflight_failed"
    /// The installer stopped before the new copy was in place.
    case installFailed = "install_failed"
    case notNewer = "not_newer"
    case badBuild = "bad_build"
    case inconsistentFolder = "inconsistent_folder"
    case notCurrent = "not_current"
    case timedOut = "timed_out"
    case disabled = "disabled"
    case releasesDirRefused = "releases_dir_refused"
    case probeFailed = "probe_failed"
    case ok = "ok"
    /// The feed folder changed or a download became current. This starts a check; it is not a failure.
    case feedChanged = "feed_changed"
    /// A newer feed's zip or sidecar was not local, so Skyline asked iCloud to download it.
    /// This starts a fetch; it is not a failure and it does not by itself install.
    case downloadRequested = "download_requested"
}

/// Stdout line the auto-updater prints. The os.Logger line is the same text without the brackets.
public enum AutoUpdateLog {
    public static func stdoutLine(reason: AutoUpdateReason, build: Int) -> String {
        "[autoupdate] reason=\(reason.rawValue) build=\(build)"
    }
}

/// Where the running share bundle may replace itself. No override: the caller passes the resolved bundle URL.
public enum AutoUpdateDestination {
    public struct Input: Equatable, Sendable {
        public var bundleIdentifier: String
        public var path: String
        public var isApp: Bool
        public var isSymlink: Bool
        public var parentWritable: Bool
        public var isTranslocated: Bool
        public var isReadOnly: Bool
        public var home: String

        public init(bundleIdentifier: String, path: String, isApp: Bool, isSymlink: Bool,
                    parentWritable: Bool, isTranslocated: Bool, isReadOnly: Bool, home: String) {
            self.bundleIdentifier = bundleIdentifier
            self.path = path
            self.isApp = isApp
            self.isSymlink = isSymlink
            self.parentWritable = parentWritable
            self.isTranslocated = isTranslocated
            self.isReadOnly = isReadOnly
            self.home = home
        }
    }

    /// `bakedID` is this binary's identity. The default keeps the share table used by existing tests;
    /// the app passes `SkylineIdentity.bundleID`.
    public static func resolve(_ input: Input, bakedID: String = SkylineIdentity.shareBundleID) -> Result<String, AutoUpdateReason> {
        guard input.bundleIdentifier == bakedID else {
            return .failure(.notShareIdentity)
        }
        guard input.isApp || input.path.hasSuffix(".app") else { return .failure(.notApp) }
        guard !input.isSymlink else { return .failure(.symlink) }
        guard input.parentWritable else { return .failure(.parentNotWritable) }
        if input.isTranslocated || input.path.contains("AppTranslocation") {
            return .failure(.translocated)
        }
        guard !input.isReadOnly else { return .failure(.readOnly) }
        if input.path.contains("/build-shared/") { return .failure(.destNotAllowed) }
        let home = input.home.hasSuffix("/") ? String(input.home.dropLast()) : input.home
        let userApps = home + "/Applications/"
        let ok = input.path.hasPrefix("/Applications/") || input.path.hasPrefix(userApps)
        guard ok else { return .failure(.destNotAllowed) }
        return .success(input.path)
    }
}

/// The menu-extra dropdown flag. SwiftUI's `onDisappear` does not always run when the panel
/// closes, so window events clear it. The `safetyTimeout` may clear a stuck flag only when the
/// panel is confirmed hidden or gone; a panel that is still visible keeps deferring the install.
public enum MenuExtraGate {
    public static let safetyTimeout: TimeInterval = 30

    /// What the menu-extra window is doing right now. `unknown` is not confirmation.
    public enum PanelPresence: Equatable, Sendable {
        /// `isVisible` and `occlusionState` contains `.visible`.
        case visible
        /// Not visible, occlusion lacks `.visible`, or the window is gone.
        case hidden
        case unknown
    }

    public struct Snapshot: Equatable, Sendable {
        public var flag: Bool
        public var openedAt: Date?
        public var hotkeyPanelOpen: Bool
        public var panel: PanelPresence

        public init(flag: Bool, openedAt: Date?, hotkeyPanelOpen: Bool, panel: PanelPresence = .unknown) {
            self.flag = flag
            self.openedAt = openedAt
            self.hotkeyPanelOpen = hotkeyPanelOpen
            self.panel = panel
        }
    }

    /// What the staleness timer does with a flag that has reached `safetyTimeout`.
    public enum Staleness: Equatable, Sendable {
        /// Panel is visible, or visibility is unconfirmed. Keep the flag and look again.
        case rearm
        /// Panel is confirmed hidden or gone. The flag may be cleared.
        case clear
    }

    public enum PanelEvent: Equatable, Sendable {
        case appeared
        case becameKey
        case disappeared
        case didResignKey
        case willClose
        case occluded
    }

    public static func reduce(_ snapshot: Snapshot, _ event: PanelEvent, now: Date) -> Snapshot {
        var next = snapshot
        switch event {
        case .appeared, .becameKey:
            next.flag = true
            next.openedAt = now
        case .disappeared, .didResignKey, .willClose, .occluded:
            next.flag = false
            next.openedAt = nil
        }
        return next
    }

    /// Hotkey-panel visibility is authoritative. A confirmed-visible menu-extra panel stays open past
    /// `safetyTimeout`. A confirmed-hidden panel does not defer, even if the flag is still set.
    /// An unconfirmed flag is not cleared by age alone.
    public static func dropdownOpen(_ snapshot: Snapshot, now _: Date) -> Bool {
        if snapshot.hotkeyPanelOpen { return true }
        if snapshot.panel == .visible { return true }
        if snapshot.panel == .hidden { return false }
        // Unconfirmed visibility stays deferred at any age, including past `safetyTimeout`.
        return snapshot.flag
    }

    /// Age alone never clears. Only a panel confirmed hidden or gone, after `safetyTimeout`, does.
    public static func staleness(_ snapshot: Snapshot, now: Date) -> Staleness {
        guard snapshot.flag, let openedAt = snapshot.openedAt else { return .clear }
        guard now.timeIntervalSince(openedAt) >= safetyTimeout else { return .rearm }
        return snapshot.panel == .hidden ? .clear : .rearm
    }
}

/// When an automatic install may quit the app. B5's default is `noVisibleWindow`; `radarOnly` is the fallback.
public struct AutoUpdateGate: Equatable, Sendable {
    public enum Policy: Equatable, Sendable {
        case noVisibleWindow
        case radarOnly
    }

    public struct State: Equatable, Sendable {
        public var radarPlaying: Bool
        public var scrubbing: Bool
        public var windowVisible: Bool
        public var dropdownOpen: Bool
        public var updateInFlight: Bool
        public var markerPresent: Bool
        public var lockPresent: Bool
        public var atQuit: Bool
        public var userInitiatedQuit: Bool
        public var settingsVisible: Bool
        public var alertOrSheetVisible: Bool
        /// Seconds since the last window, dropdown, or Settings close, or a later app activation.
        /// Nil means that quiet mark has not been set.
        public var secondsSinceQuietMark: TimeInterval?
        /// The user clicked Update. Window, dropdown, and the quiet period do not apply.
        public var manualConsent: Bool

        public init(radarPlaying: Bool = false, scrubbing: Bool = false, windowVisible: Bool = false,
                    dropdownOpen: Bool = false, updateInFlight: Bool = false, markerPresent: Bool = false,
                    lockPresent: Bool = false, atQuit: Bool = false, userInitiatedQuit: Bool = false,
                    settingsVisible: Bool = false, alertOrSheetVisible: Bool = false,
                    secondsSinceQuietMark: TimeInterval? = nil, manualConsent: Bool = false) {
            self.radarPlaying = radarPlaying
            self.scrubbing = scrubbing
            self.windowVisible = windowVisible
            self.dropdownOpen = dropdownOpen
            self.updateInFlight = updateInFlight
            self.markerPresent = markerPresent
            self.lockPresent = lockPresent
            self.atQuit = atQuit
            self.userInitiatedQuit = userInitiatedQuit
            self.settingsVisible = settingsVisible
            self.alertOrSheetVisible = alertOrSheetVisible
            self.secondsSinceQuietMark = secondsSinceQuietMark
            self.manualConsent = manualConsent
        }
    }

    public static let quietPeriod: TimeInterval = 120

    public var policy: Policy

    public init(policy: Policy) { self.policy = policy }

    public func allows(_ state: State) -> Bool { refusal(state) == nil }

    public func refusal(_ state: State) -> AutoUpdateReason? { refusals(state).first }

    /// What still keeps Skyline open once an automatic update is ready to go in. That update is the one in flight.
    public func reasonsToStayOpen(_ state: State) -> [AutoUpdateReason] { refusals(state).filter { $0 != .inFlight } }

    /// Every reason the gate is refusing. A quiet-period retry is allowed only when each one is a
    /// visible window, the dropdown, or the 120 s quiet period.
    public func refusals(_ state: State) -> [AutoUpdateReason] {
        var reasons: [AutoUpdateReason] = []
        if state.radarPlaying { reasons.append(.radarPlaying) }
        if state.scrubbing { reasons.append(.scrubbing) }
        if state.dropdownOpen && !state.manualConsent { reasons.append(.dropdownOpen) }
        if state.updateInFlight || state.markerPresent || state.lockPresent { reasons.append(.inFlight) }
        // At-quit installs are gone: `atQuit` does not bypass a visible window.
        if policy == .noVisibleWindow && !state.manualConsent {
            if state.windowVisible || state.settingsVisible || state.alertOrSheetVisible {
                reasons.append(.windowVisible)
            }
            if let elapsed = state.secondsSinceQuietMark, elapsed < Self.quietPeriod {
                reasons.append(.quietPeriod)
            }
        }
        return reasons
    }

    /// Whether another update is under way. A click on "Update Skyline…" marks itself as pending until its dialog
    /// closes, so on its own behalf only an install that has started counts. Before this, the click refused itself.
    public static func isInFlight(isPending: Bool, isInstalling: Bool, manualConsent: Bool) -> Bool {
        manualConsent ? isInstalling : isPending
    }

    public static func defersUntilIdle(_ reasons: [AutoUpdateReason]) -> Bool {
        !reasons.isEmpty && reasons.allSatisfy {
            $0 == .windowVisible || $0 == .dropdownOpen || $0 == .quietPeriod
        }
    }
}

/// iCloud (or local) file readiness. The status string is injected so this compiles without Darwin resource keys.
public struct UbiquitousSnapshot: Equatable, Sendable {
    public var exists: Bool
    public var isRegularFile: Bool
    public var size: Int64
    public var isUbiquitous: Bool
    /// `"current"`, `"downloaded"`, `"notDownloaded"`, or nil when the file is not ubiquitous.
    public var downloadStatus: String?

    public init(exists: Bool, isRegularFile: Bool, size: Int64, isUbiquitous: Bool, downloadStatus: String?) {
        self.exists = exists
        self.isRegularFile = isRegularFile
        self.size = size
        self.isUbiquitous = isUbiquitous
        self.downloadStatus = downloadStatus
    }
}

public enum ReleaseFileReadiness {
    public static func isReady(_ snapshot: UbiquitousSnapshot) -> Bool {
        guard snapshot.exists, snapshot.isRegularFile, snapshot.size > 0 else { return false }
        if snapshot.isUbiquitous {
            return snapshot.downloadStatus == "current"
        }
        return true
    }
}

/// Version file, sidecar, and zip considered together. The signature check stays in the installer.
public enum ReleaseSet {
    public static func refusal(version: Int, running: Int, badBuild: Int?, sidecarSHA: String, zipSHA: String) -> AutoUpdateReason? {
        if version <= running { return .notNewer }
        if let badBuild, version <= badBuild { return .badBuild }
        if sidecarSHA.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            != zipSHA.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return .inconsistentFolder
        }
        return nil
    }
}

public enum AutoUpdateSchedule {
    public static let interval: TimeInterval = 4 * 60 * 60
    /// Wake and activate checks. The 4 h loop uses `interval`. A quiet-period re-check does not.
    public static let foregroundMinimum: TimeInterval = 30 * 60
    public static let healthDelay: TimeInterval = 20
    public static let installerHealthWait: TimeInterval = 90
    public static let downloadTimeout: TimeInterval = 120
    /// Manual Check for Updates waits out a dataless zip instead of telling the user to try later.
    /// The automatic check still uses `downloadTimeout` and lets the feed watch finish the rest.
    public static let manualDownloadTimeout: TimeInterval = 15 * 60
    /// Longer than any install takes. After this Skyline stops waiting for its installer.
    public static let installerLimit: TimeInterval = 15 * 60

    /// Absent stored value means on. The defaults key itself lives only in the share app target.
    public static func enabled(stored: Bool?) -> Bool { stored ?? true }

    public static func shouldCheck(lastCheck: Date?, now: Date, enabled: Bool) -> Bool {
        guard enabled else { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
    }

    public static func shouldCheckOnForeground(lastCheck: Date?, now: Date, enabled: Bool) -> Bool {
        guard enabled else { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= foregroundMinimum
    }

    /// How many of `events` actually run a check when each accepted event becomes the last check.
    public static func foregroundCheckCount(lastCheck: Date?, events: [Date], enabled: Bool = true) -> Int {
        var last = lastCheck
        var count = 0
        for now in events {
            if shouldCheckOnForeground(lastCheck: last, now: now, enabled: enabled) {
                count += 1
                last = now
            }
        }
        return count
    }

    public enum Trigger: Equatable, Sendable {
        case launch
        case interval
        case foreground
        case readiness
        case idleRetry
        case feedChanged
    }

    /// A feed change is not held to `foregroundMinimum`. Wake and activate still are.
    /// Nothing here grants install consent; the window and quiet-period gates stay in `AutoUpdateGate`.
    public static func shouldRun(trigger: Trigger, lastCheck: Date?, now: Date, enabled: Bool) -> Bool {
        guard enabled else { return false }
        switch trigger {
        case .foreground:
            return shouldCheckOnForeground(lastCheck: lastCheck, now: now, enabled: true)
        case .launch, .interval, .readiness, .idleRetry, .feedChanged:
            return true
        }
    }

    /// Automatic triggers never count as the user clicking Update.
    public static func grantsInstallConsent(_ trigger: Trigger) -> Bool {
        switch trigger {
        case .launch, .interval, .foreground, .readiness, .idleRetry, .feedChanged:
            return false
        }
    }
}

/// Health marker written by the new share app and read by the installer that swapped it in.
public struct UpdateHealthMarker: Equatable, Sendable {
    public var build: Int
    public var writtenAt: Date

    public init(build: Int, writtenAt: Date) {
        self.build = build
        self.writtenAt = writtenAt
    }

    public static func text(build: Int, writtenAt: Date) -> String {
        "build=\(build)\nwrittenAt=\(writtenAt.timeIntervalSince1970)\n"
    }

    public static func parse(_ text: String) -> UpdateHealthMarker? {
        var build: Int?
        var written: Double?
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            if parts[0] == "build" { build = Int(parts[1]) }
            if parts[0] == "writtenAt" { written = Double(parts[1]) }
        }
        guard let build, let written else { return nil }
        return UpdateHealthMarker(build: build, writtenAt: Date(timeIntervalSince1970: written))
    }

    /// A marker counts only when it names the installed build and was written after the swap.
    public static func accept(marker: UpdateHealthMarker?, installedBuild: Int, swappedAt: Date) -> Bool {
        guard let marker else { return false }
        return marker.build == installedBuild && marker.writtenAt >= swappedAt
    }

    public static func shouldRollBack(marker: UpdateHealthMarker?, installedBuild: Int, swappedAt: Date,
                                      timedOut: Bool) -> Bool {
        if accept(marker: marker, installedBuild: installedBuild, swappedAt: swappedAt) { return false }
        return timedOut
    }

    /// Reopen the previous app after a crash rollback. An orderly quit is not a crash.
    public static func shouldReopenOldApp(orderlyQuit: Bool) -> Bool { !orderlyQuit }
}

/// Hidden sibling directories the launch sweep may remove. Never deletes the only copy.
public enum LaunchSweep {
    public struct Item: Equatable, Sendable {
        public var name: String
        public var ageSeconds: TimeInterval
        /// CFBundleVersion of a `.previous.` backup. Nil means the sweep cannot prove it is older.
        public var bundleVersion: Int?
        public init(name: String, ageSeconds: TimeInterval, bundleVersion: Int? = nil) {
            self.name = name
            self.ageSeconds = ageSeconds
            self.bundleVersion = bundleVersion
        }
    }

    public static let staleStageAge: TimeInterval = 24 * 60 * 60

    /// A backup is removed only when the health marker names the running build, that build is
    /// strictly newer than the backup, and DEST still exists.
    public static func namesToRemove(items: [Item], destinationExists: Bool, markerBuild: Int?,
                                     runningBuild: Int) -> [String] {
        var out: [String] = []
        for item in items where item.name.contains(".Skyline.app.new.") && item.ageSeconds >= staleStageAge {
            out.append(item.name)
        }
        let healthy = destinationExists && markerBuild == runningBuild
        if healthy {
            for item in items where item.name.contains(".Skyline.app.previous.") {
                if let version = item.bundleVersion, runningBuild > version {
                    out.append(item.name)
                }
            }
        }
        return out
    }
}

/// Installer invocation for every identity. A failed run keeps its log: `showUpdateResultIfNeeded` shows a manual one,
/// and an automatic one becomes the note in the dropdown and Settings (`FailedInstall`).
public enum InstallCommand {
    public static let fixedPATH = "/usr/bin:/bin:/usr/sbin:/sbin"

    public enum Kind: Equatable, Sendable {
        case preflight
        case automatic
        case manual
    }

    public struct Invocation: Equatable, Sendable {
        public var installerArguments: [String]
        public var environment: [String: String]
        public var shell: String
        public var opensByName: Bool
    }

    public static func autoLogPrefix(identity: String) -> String {
        if identity == SkylineIdentity.shareBundleID { return "skyline-share-autoupdate-" }
        if identity == SkylineIdentity.qaBundleID { return "skyline-qa-autoupdate-" }
        return "skyline-autoupdate-"
    }

    public static func manualLogPrefix(identity: String) -> String {
        if identity == SkylineIdentity.shareBundleID { return "skyline-share-update-" }
        if identity == SkylineIdentity.qaBundleID { return "skyline-qa-update-" }
        return "skyline-update-"
    }

    public static func lockName(identity: String) -> String {
        if identity == SkylineIdentity.shareBundleID { return "skyline-share-install.lock" }
        if identity == SkylineIdentity.qaBundleID { return "skyline-qa-install.lock" }
        return "skyline-install.lock"
    }

    public static func environment(home: String, tmpdir: String, dest: String) -> [String: String] {
        [
            "PATH": fixedPATH,
            "HOME": home,
            "TMPDIR": tmpdir,
            "SKYLINE_INSTALL_DEST": dest
        ]
    }

    /// `appPID` is the Skyline that stays open until the new copy is ready (`InstallHandoff`).
    public static func make(kind: Kind, installer: String, zip: String, expectBuild: Int, newerThan: Int,
                            dest: String, home: String, tmpdir: String, resultLog: String,
                            appPID: Int32 = ProcessInfo.processInfo.processIdentifier) -> Invocation {
        var args = [installer]
        switch kind {
        case .preflight: args += ["--preflight"]
        case .automatic: args += ["--app-pid", String(appPID), "--result-log", resultLog, "--quiet-relaunch"]
        case .manual: args += ["--app-pid", String(appPID), "--result-log", resultLog]
        }
        args += ["--expect-build", String(expectBuild), "--newer-than", String(newerThan), zip]
        let env = environment(home: home, tmpdir: tmpdir, dest: dest)
        let quotedLog = shellQuote(resultLog)
        let quotedPartial = shellQuote(resultLog + ".partial")
        let joined = args.map(shellQuote).joined(separator: " ")
        // When Skyline is opened again after a failure, the installer has moved the log already.
        let keep = "mv -f \(quotedPartial) \(quotedLog)"
        // An automatic update that only has to wait (exit 5) isn't a failure to report.
        let failure = kind == .automatic ? "if [ $? -eq 5 ]; then rm -f \(quotedPartial); else \(keep); fi" : keep
        let shell = """
            rm -f \(quotedPartial)
            if /bin/bash \(joined) > \(quotedPartial) 2>&1; then
              rm -f \(quotedPartial) \(quotedLog)
            else
              \(failure)
            fi
            """
        return Invocation(installerArguments: args, environment: env, shell: shell, opensByName: false)
    }

    /// Why a preflight didn't pass. The installer exits 3 when the copy on disk is already newer, and nothing is wrong then.
    public static func preflightRefusal(exitCode: Int32) -> AutoUpdateReason {
        exitCode == 3 ? .notNewer : .preflightFailed
    }

    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func manualLogFileName(token: String, identity: String) -> String {
        manualLogPrefix(identity: identity) + token + ".txt"
    }

    /// The build is in the name so a copy opened after a failure knows which build it was.
    public static func autoLogFileName(build: Int, token: String, identity: String) -> String {
        autoLogPrefix(identity: identity) + "build\(build)-" + token + ".txt"
    }

    public static func autoLogBuild(_ name: String, identity: String) -> Int? {
        guard isAutoLog(name, identity: identity) else { return nil }
        let rest = name.dropFirst(autoLogPrefix(identity: identity).count)
        guard rest.hasPrefix("build") else { return nil }
        return Int(rest.dropFirst("build".count).prefix { $0 != "-" })
    }

    public static func isManualFailureLog(_ name: String, identity: String) -> Bool {
        if name.hasSuffix(".partial") { return false }
        if identity == SkylineIdentity.defaultBundleID && name == "skyline-update-result.txt" { return true }
        let prefix = manualLogPrefix(identity: identity)
        return name.hasPrefix(prefix) && name.hasSuffix(".txt")
    }

    public static func isAutoLog(_ name: String, identity: String) -> Bool {
        if name.hasSuffix(".partial") { return false }
        let prefix = autoLogPrefix(identity: identity)
        return name.hasPrefix(prefix) && name.hasSuffix(".txt")
    }

    /// The log of an automatic update that hasn't finished.
    public static func isUnfinishedAutoLog(_ name: String, identity: String) -> Bool {
        name.hasSuffix(".partial") && isAutoLog(String(name.dropLast(".partial".count)), identity: identity)
    }

    /// True only for a manual failure log. An automatic one never gets an alert, which would stop the next update.
    public static func shownToUser(_ name: String, identity: String) -> Bool {
        isManualFailureLog(name, identity: identity)
    }
}

/// Share-identity view of `InstallCommand`. Manual logs stay `skyline-share-update-`.
public enum ShareInstallCommand {
    public static let logPrefix = InstallCommand.manualLogPrefix(identity: SkylineIdentity.shareBundleID)
    public static let lockName = InstallCommand.lockName(identity: SkylineIdentity.shareBundleID)
    public static let fixedPATH = InstallCommand.fixedPATH
    public typealias Kind = InstallCommand.Kind
    public typealias Invocation = InstallCommand.Invocation

    public static func environment(home: String, tmpdir: String, dest: String) -> [String: String] {
        InstallCommand.environment(home: home, tmpdir: tmpdir, dest: dest)
    }

    public static func make(kind: Kind, installer: String, zip: String, expectBuild: Int, newerThan: Int,
                            dest: String, home: String, tmpdir: String, resultLog: String) -> Invocation {
        InstallCommand.make(kind: kind, installer: installer, zip: zip, expectBuild: expectBuild,
                            newerThan: newerThan, dest: dest, home: home, tmpdir: tmpdir, resultLog: resultLog)
    }

    public static func shellQuote(_ s: String) -> String { InstallCommand.shellQuote(s) }

    public static func isShareFailureLogName(_ name: String) -> Bool {
        InstallCommand.isManualFailureLog(name, identity: SkylineIdentity.shareBundleID)
    }
}

public enum UpdateDecision {
    public enum Outcome: Equatable, Sendable {
        case current(Int)
        case notCurrent
        case refused(AutoUpdateReason)
        case ready(Int)
    }

    public struct Input: Equatable, Sendable {
        public var versionReady: Bool
        public var sidecarReady: Bool
        public var zipReady: Bool
        public var version: Int?
        public var running: Int
        public var badBuild: Int?
        public var sidecarSHA: String?
        public var zipSHA: String?

        public init(versionReady: Bool, sidecarReady: Bool, zipReady: Bool, version: Int?, running: Int,
                    badBuild: Int?, sidecarSHA: String?, zipSHA: String?) {
            self.versionReady = versionReady
            self.sidecarReady = sidecarReady
            self.zipReady = zipReady
            self.version = version
            self.running = running
            self.badBuild = badBuild
            self.sidecarSHA = sidecarSHA
            self.zipSHA = zipSHA
        }
    }

    /// Version and sidecar must be ready before a decision. A zip must be ready before preflight.
    public static func decide(_ input: Input) -> Outcome {
        if !input.versionReady || !input.sidecarReady { return .notCurrent }
        guard let version = input.version else { return .refused(.inconsistentFolder) }
        if version <= input.running { return .current(input.running) }
        if let bad = input.badBuild, version <= bad { return .refused(.badBuild) }
        if !input.zipReady { return .notCurrent }
        guard let sidecar = input.sidecarSHA, let zipSHA = input.zipSHA else {
            return .refused(.inconsistentFolder)
        }
        if let reason = ReleaseSet.refusal(version: version, running: input.running, badBuild: input.badBuild,
                                           sidecarSHA: sidecar, zipSHA: zipSHA) {
            if reason == .notNewer { return .current(input.running) }
            return .refused(reason)
        }
        return .ready(version)
    }
}

/// Which feed files to ask iCloud for. The zip is requested only when `Skyline.version` is
/// already local and names a build strictly newer than the one installed (and not a recorded
/// bad build). A not-newer feed never downloads the zip. The install decision stays in
/// `UpdateDecision`: a download request is not install consent, and sha256 still has to match.
public enum FeedDownload {
    public struct Input: Equatable, Sendable {
        public var versionReady: Bool
        public var version: Int?
        public var sidecarReady: Bool
        public var zipReady: Bool
        public var running: Int
        public var badBuild: Int?

        public init(versionReady: Bool, version: Int?, sidecarReady: Bool, zipReady: Bool,
                    running: Int, badBuild: Int?) {
            self.versionReady = versionReady
            self.version = version
            self.sidecarReady = sidecarReady
            self.zipReady = zipReady
            self.running = running
            self.badBuild = badBuild
        }
    }

    public struct Request: Equatable, Sendable {
        /// `Skyline.version` is not current yet, so the build number is still unknown.
        public var versionFile: Bool
        public var sidecar: Bool
        public var zip: Bool
        /// Parsed build when the version file is current. Set for a not-newer feed too, so the
        /// caller can return `not_newer` without fetching the zip.
        public var feedVersion: Int?

        public init(versionFile: Bool = false, sidecar: Bool = false, zip: Bool = false, feedVersion: Int? = nil) {
            self.versionFile = versionFile
            self.sidecar = sidecar
            self.zip = zip
            self.feedVersion = feedVersion
        }

        public var isEmpty: Bool { !versionFile && !sidecar && !zip }

        /// Stable order: version, sidecar, zip. Empty when nothing should be fetched.
        public var fileNames: [String] {
            var names: [String] = []
            if versionFile { names.append(FeedWatch.versionName) }
            if sidecar { names.append(FeedWatch.sidecarName) }
            if zip { names.append(FeedWatch.zipName) }
            return names
        }
    }

    public static func request(_ input: Input) -> Request {
        let parsed = input.versionReady ? input.version : nil
        let updates: Bool
        if let version = parsed, version > input.running {
            if let bad = input.badBuild, version <= bad {
                updates = false
            } else {
                updates = true
            }
        } else {
            updates = false
        }
        // The sidecar is fetched with a newer zip, and also while the version file itself is
        // still downloading, so the check can verify as soon as that small file arrives.
        // A readable not-newer version does not fetch the sidecar or the zip.
        let sidecar = !input.sidecarReady && (updates || !input.versionReady)
        let zip = updates && !input.zipReady
        return Request(versionFile: !input.versionReady, sidecar: sidecar, zip: zip, feedVersion: parsed)
    }
}

/// What a refused update says. None of it may send anyone to Install Skyline.command: that file comes from the same folder
/// as the update that was refused, so whoever changed one could have changed the other.
public enum ManualUpdateCopy {
    public static let syncing = "Try again in a few minutes once iCloud finishes syncing."
    static let wrongPlace = "Nothing changed. Skyline can only update itself from an Applications folder that this account can change. Move Skyline there, open it, then try again."
    static let noReleasesFolder = "Nothing changed. Skyline can't find its releases folder. Check that iCloud Drive is on, then try again."
    static let installFailed = "Nothing changed. The installer stopped before it was done. Try again in a few minutes."

    public static func couldNotVerify(identity: String) -> String {
        "Nothing changed, because the new version didn't pass Skyline's checks. iCloud may still be syncing, so try again in a few minutes. If this keeps happening, don't open anything in the releases folder, including Install Skyline.command. Someone may have changed it. "
            + (SkylineIdentity.isShare(identity)
                ? "Ask Brian to publish Skyline again."
                : "Use Update Skyline.command on the build Mac. It builds Skyline from GitHub and can publish it again.")
    }

    public static func notNewer(build: Int) -> String {
        "This Mac already has the latest build (\(build))."
    }

    public static func badBuild(build: Int) -> String {
        "Build \(build) failed its check on this Mac, so it won't be installed again. The next build will install as usual."
    }

    public static func body(reason: AutoUpdateReason, build: Int, identity: String = SkylineIdentity.bundleID) -> String {
        switch reason {
        case .notCurrent, .timedOut:
            return syncing
        case .notNewer:
            return notNewer(build: build)
        case .badBuild:
            return badBuild(build: build)
        case .downloadRequested:
            return "Downloading build \(build)…"
        case .inconsistentFolder, .probeFailed, .preflightFailed:
            return couldNotVerify(identity: identity)
        case .installFailed:
            return installFailed
        case .radarPlaying, .scrubbing:
            return "Pause the radar, then try Update Skyline… again."
        case .inFlight:
            return "Wait for the update already running on this Mac to finish, then try again."
        case .disabled:
            return "Turn automatic updates on in Settings, then try again."
        case .windowVisible, .dropdownOpen, .quietPeriod:
            return "Close Skyline's windows and try again in a couple of minutes."
        case .destNotAllowed, .notShareIdentity, .notApp, .symlink, .parentNotWritable, .translocated, .readOnly:
            return wrongPlace
        case .releasesDirRefused:
            return noReleasesFolder
        case .ok, .feedChanged:
            return syncing
        }
    }
}

/// In-memory retries. Nothing here is written to disk.
/// `decide` is the quiet-period cap (resets on the local day).
/// `decideReadiness` keeps backing off while the feed is not downloaded yet.
/// It does not stop at 30 minutes: a wake often needs longer than that for iCloud,
/// and the feed watcher is what makes the completion prompt. This series is the
/// safety net when that signal is missed. A result other than `.notCurrent` ends it.
public enum AutoUpdateRetry {
    public static let delay: TimeInterval = 5 * 60
    public static let dailyCap = 12
    /// Spacing while the episode is still inside `readinessFastWindow`. Independent of `delay`.
    public static let readinessDelay: TimeInterval = 5 * 60
    /// The first half hour stays on `readinessDelay`. After that the gap grows.
    public static let readinessFastWindow: TimeInterval = 30 * 60
    /// Ceiling so a feed that never becomes current costs one check an hour, not a spin.
    public static let readinessBackoffCap: TimeInterval = 60 * 60

    public struct Budget: Equatable, Sendable {
        public var count: Int
        public var day: Date?
        public init(count: Int = 0, day: Date? = nil) {
            self.count = count
            self.day = day
        }
    }

    /// Anchor of the current not-current episode, plus how many retries it has scheduled.
    /// `started` stays put so a wake in the slow phase does not reopen the 5-minute cadence.
    public struct ReadinessBudget: Equatable, Sendable {
        public var started: Date?
        public var attempts: Int
        public init(started: Date? = nil, attempts: Int = 0) {
            self.started = started
            self.attempts = attempts
        }
    }

    public enum Decision: Equatable, Sendable {
        case retry(after: TimeInterval)
        case none
    }

    public static func decide(reasons: [AutoUpdateReason], budget: Budget, now: Date,
                              calendar: Calendar = .current) -> (Decision, Budget) {
        guard AutoUpdateGate.defersUntilIdle(reasons) else { return (.none, budget) }
        let start = calendar.startOfDay(for: now)
        var count = budget.day == start ? budget.count : 0
        guard count < dailyCap else { return (.none, Budget(count: count, day: start)) }
        count += 1
        return (.retry(after: delay), Budget(count: count, day: start))
    }

    /// 5 minutes for the first half hour (attempts that land inside `readinessFastWindow`),
    /// then 10, 20, 40, and `readinessBackoffCap`. Attempt 0 is the first retry.
    public static func readinessBackoff(attempt: Int) -> TimeInterval {
        let fast = Int(readinessFastWindow / readinessDelay)
        if attempt < fast { return readinessDelay }
        switch attempt - fast {
        case 0: return readinessDelay * 2
        case 1: return readinessDelay * 4
        case 2: return readinessDelay * 8
        default: return readinessBackoffCap
        }
    }

    /// `.notCurrent` always schedules another try. Any other reason ends the episode.
    public static func decideReadiness(reason: AutoUpdateReason, budget: ReadinessBudget,
                                       now: Date) -> (Decision, ReadinessBudget) {
        guard reason == .notCurrent else { return (.none, ReadinessBudget()) }
        let started = budget.started ?? now
        let delay = readinessBackoff(attempt: budget.attempts)
        return (.retry(after: delay), ReadinessBudget(started: started, attempts: budget.attempts + 1))
    }

    /// A manual check cancels the sleeper so it cannot install during the dialog.
    /// Ending on `.notCurrent` has to arm that sleeper again. Any other result leaves it
    /// disarmed: the zip is local, the feed is not newer, or the reason is not a download wait.
    public static func rearmAfterManual(_ reason: AutoUpdateReason?) -> Bool {
        reason == .notCurrent
    }
}

/// When a feed-folder signal should start a check. Callers pass a fresh stat of the three
/// feed files. Zip eviction alone does not download: `FeedDownload` reads the version and
/// requests the zip only when that version is newer. Progress ticks while a file is
/// still not current are ignored so a long download cannot spin the checker.
public enum FeedWatch {
    public static let versionName = "Skyline.version"
    public static let sidecarName = "Skyline.sha256"
    public static let zipName = "Skyline.zip"
    public static let fileNames = [versionName, sidecarName, zipName]
    /// Metadata-query batching. A download's attribute chatter collapses into one stat.
    public static let coalesce: TimeInterval = 2
    /// A second feed-triggered check waits out a burst. The first ready transition does not,
    /// so a download that just finished is not held for this long. The gap also keeps a
    /// chattering file from using up the daily idle-retry cap while a window is open.
    public static let minimumGap: TimeInterval = 60

    public struct Input: Equatable, Sendable {
        public var previous: FeedWatchSnapshot
        public var current: FeedWatchSnapshot
        public var seeded: Bool
        public var pendingCheck: Bool
        public var enabled: Bool
        public var checkInFlight: Bool
        public var lastFeedCheck: Date?
        public var now: Date
        public var retryArmed: Bool

        public init(previous: FeedWatchSnapshot, current: FeedWatchSnapshot, seeded: Bool, pendingCheck: Bool,
                    enabled: Bool, checkInFlight: Bool, lastFeedCheck: Date?, now: Date, retryArmed: Bool) {
            self.previous = previous
            self.current = current
            self.seeded = seeded
            self.pendingCheck = pendingCheck
            self.enabled = enabled
            self.checkInFlight = checkInFlight
            self.lastFeedCheck = lastFeedCheck
            self.now = now
            self.retryArmed = retryArmed
        }
    }

    public enum Kind: Equatable, Sendable {
        /// Run the normal automatic check. Install consent stays off.
        case check
        /// One check is already running, or the last one was inside `minimumGap`.
        case checkLater(at: Date)
        /// Version or sidecar is not current. Start those downloads. Arm the slow retry only if none is armed.
        case requestDownload(armRetry: Bool)
        case ignore
    }

    public struct Decision: Equatable, Sendable {
        public var kind: Kind
        public var snapshot: FeedWatchSnapshot
        public var seeded: Bool
        public var pendingCheck: Bool

        public init(kind: Kind, snapshot: FeedWatchSnapshot, seeded: Bool, pendingCheck: Bool) {
            self.kind = kind
            self.snapshot = snapshot
            self.seeded = seeded
            self.pendingCheck = pendingCheck
        }
    }

    /// Real names plus the dataless iCloud placeholders (`.Skyline.zip.icloud`).
    public static func monitoredNames() -> [String] {
        fileNames.flatMap { [$0, ".\($0).icloud"] }
    }

    public static func isFeedEventName(_ name: String) -> Bool {
        if fileNames.contains(name) { return true }
        let suffix = ".icloud"
        guard name.hasPrefix("."), name.hasSuffix(suffix), name.count > suffix.count + 1 else { return false }
        let inner = String(name.dropFirst().dropLast(suffix.count))
        return fileNames.contains(inner)
    }

    public static func decide(_ input: Input) -> Decision {
        let current = input.current
        guard input.enabled else {
            return Decision(kind: .ignore, snapshot: current, seeded: input.seeded, pendingCheck: false)
        }
        if !input.seeded {
            let kind: Kind = metadataIncomplete(current)
                ? .requestDownload(armRetry: !input.retryArmed) : .ignore
            return Decision(kind: kind, snapshot: current, seeded: true, pendingCheck: false)
        }
        if input.pendingCheck {
            return finishPending(input, snapshot: current)
        }
        switch change(from: input.previous, to: current) {
        case .none:
            return Decision(kind: .ignore, snapshot: current, seeded: true, pendingCheck: false)
        case .needsDownload:
            return Decision(kind: .requestDownload(armRetry: !input.retryArmed), snapshot: current,
                            seeded: true, pendingCheck: false)
        case .shouldCheck:
            if input.checkInFlight || withinGap(input) {
                return Decision(kind: .checkLater(at: laterDate(input)), snapshot: current,
                                seeded: true, pendingCheck: true)
            }
            return Decision(kind: .check, snapshot: current, seeded: true, pendingCheck: false)
        }
    }

    private enum Change {
        case none
        case needsDownload
        case shouldCheck
    }

    /// Version and sidecar must be readable before a decision. A missing file counts.
    private static func metadataIncomplete(_ snapshot: FeedWatchSnapshot) -> Bool {
        for name in [versionName, sidecarName] {
            if snapshot.file(name)?.ready != true { return true }
        }
        return false
    }

    private static func change(from previous: FeedWatchSnapshot, to current: FeedWatchSnapshot) -> Change {
        var needsMetadata = false
        for name in fileNames {
            let old = previous.file(name)
            let new = current.file(name)
            let wasReady = old?.ready == true
            let nowReady = new?.ready == true
            if !wasReady && nowReady { return .shouldCheck }
            if wasReady && nowReady && contentChanged(old, new) { return .shouldCheck }
            // Evicting the zip is not itself a download. FeedDownload requests it only
            // after the version file names a newer build.
            if name == zipName { continue }
            if let new, new.exists, !nowReady, newlyNotReady(old, new) {
                needsMetadata = true
            }
        }
        return needsMetadata ? .needsDownload : .none
    }

    private static func newlyNotReady(_ old: FeedFileState?, _ new: FeedFileState) -> Bool {
        guard let old, old.exists else { return true }
        if old.ready { return true }
        return old.downloadStatus != new.downloadStatus
    }

    private static func contentChanged(_ old: FeedFileState?, _ new: FeedFileState?) -> Bool {
        guard let old, let new else { return false }
        if old.size != new.size { return true }
        return old.contentModifiedAt != new.contentModifiedAt
    }

    private static func withinGap(_ input: Input) -> Bool {
        guard let last = input.lastFeedCheck else { return false }
        return input.now.timeIntervalSince(last) < minimumGap
    }

    private static func laterDate(_ input: Input) -> Date {
        if input.checkInFlight {
            return input.now.addingTimeInterval(minimumGap)
        }
        let last = input.lastFeedCheck ?? input.now
        return last.addingTimeInterval(minimumGap)
    }

    private static func finishPending(_ input: Input, snapshot: FeedWatchSnapshot) -> Decision {
        if input.checkInFlight {
            return Decision(kind: .checkLater(at: input.now.addingTimeInterval(minimumGap)),
                            snapshot: snapshot, seeded: true, pendingCheck: true)
        }
        if withinGap(input) {
            return Decision(kind: .checkLater(at: laterDate(input)), snapshot: snapshot,
                            seeded: true, pendingCheck: true)
        }
        if snapshot.files.contains(where: \.ready) {
            return Decision(kind: .check, snapshot: snapshot, seeded: true, pendingCheck: false)
        }
        if metadataIncomplete(snapshot) {
            return Decision(kind: .requestDownload(armRetry: !input.retryArmed), snapshot: snapshot,
                            seeded: true, pendingCheck: false)
        }
        return Decision(kind: .ignore, snapshot: snapshot, seeded: true, pendingCheck: false)
    }
}

public struct FeedFileState: Equatable, Sendable {
    public var name: String
    public var exists: Bool
    public var isRegularFile: Bool
    public var size: Int64
    public var isUbiquitous: Bool
    public var downloadStatus: String?
    /// Compared only after the file is already current, so a same-size version bump still checks.
    public var contentModifiedAt: Date?

    public init(name: String, exists: Bool, isRegularFile: Bool, size: Int64, isUbiquitous: Bool,
                downloadStatus: String?, contentModifiedAt: Date?) {
        self.name = name
        self.exists = exists
        self.isRegularFile = isRegularFile
        self.size = size
        self.isUbiquitous = isUbiquitous
        self.downloadStatus = downloadStatus
        self.contentModifiedAt = contentModifiedAt
    }

    public var ready: Bool {
        ReleaseFileReadiness.isReady(UbiquitousSnapshot(
            exists: exists, isRegularFile: isRegularFile, size: size,
            isUbiquitous: isUbiquitous, downloadStatus: downloadStatus))
    }
}

public struct FeedWatchSnapshot: Equatable, Sendable {
    public var files: [FeedFileState]

    public init(files: [FeedFileState] = []) {
        self.files = files
    }

    public func file(_ name: String) -> FeedFileState? {
        files.first { $0.name == name }
    }
}

public enum UpdateHealthWrite {
    public enum Trigger: Equatable, Sendable {
        case delay
        case orderlyQuit
    }

    /// Armed at launch. The 20 s delay and an orderly quit both write; the first one wins.
    /// A quit at 5 s is before the delay and still writes.
    public static func shouldWrite(armed: Bool, alreadyWrote: Bool, elapsed: TimeInterval, trigger: Trigger) -> Bool {
        guard armed, !alreadyWrote else { return false }
        switch trigger {
        case .orderlyQuit: return true
        case .delay: return elapsed >= AutoUpdateSchedule.healthDelay
        }
    }
}

public enum TerminationPolicy {
    public enum Effect: Equatable, Sendable {
        case writeHealthMarker
        case spawnInstaller
    }

    /// Orderly termination writes the health marker. It does not spawn an installer.
    public static func effects(userInitiatedQuit: Bool) -> [Effect] {
        _ = userInitiatedQuit
        return [.writeHealthMarker]
    }
}

public enum StartProbe {
    /// 0 iff the running bundle id is the id this binary was baked with.
    public static func exitCode(bundleIdentifier: String?, bakedID: String) -> Int32 {
        guard let bundleIdentifier, bundleIdentifier == bakedID else { return 1 }
        return 0
    }
}

/// QA does not sync accuracy.json. Share stays off because its sync file URL is nil.
public enum AccuracySyncSwitch {
    public static func enabled(identity: String) -> Bool {
        identity != SkylineIdentity.qaBundleID
    }
}

extension QuitPolicy {
    /// Menu and app-menu quits are the user's. Dock, logout, restart, and window-close are not an at-quit install.
    public static func isUserInitiatedTermination(_ source: Source) -> Bool {
        switch source {
        case .menuBarQuit, .quitCompletely: return true
        case .commandQ, .closeButton, .dockOrSystem: return false
        }
    }
}
