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
    case inFlight = "in_flight"
    case preflightFailed = "preflight_failed"
    case notNewer = "not_newer"
    case badBuild = "bad_build"
    case inconsistentFolder = "inconsistent_folder"
    case notCurrent = "not_current"
    case timedOut = "timed_out"
    case disabled = "disabled"
    case releasesDirRefused = "releases_dir_refused"
    case probeFailed = "probe_failed"
    case ok = "ok"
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

    public static func resolve(_ input: Input) -> Result<String, AutoUpdateReason> {
        guard input.bundleIdentifier == SkylineIdentity.shareBundleID else {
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

        public init(radarPlaying: Bool = false, scrubbing: Bool = false, windowVisible: Bool = false,
                    dropdownOpen: Bool = false, updateInFlight: Bool = false, markerPresent: Bool = false,
                    lockPresent: Bool = false, atQuit: Bool = false, userInitiatedQuit: Bool = false) {
            self.radarPlaying = radarPlaying
            self.scrubbing = scrubbing
            self.windowVisible = windowVisible
            self.dropdownOpen = dropdownOpen
            self.updateInFlight = updateInFlight
            self.markerPresent = markerPresent
            self.lockPresent = lockPresent
            self.atQuit = atQuit
            self.userInitiatedQuit = userInitiatedQuit
        }
    }

    public var policy: Policy

    public init(policy: Policy) { self.policy = policy }

    public func allows(_ state: State) -> Bool { refusal(state) == nil }

    public func refusal(_ state: State) -> AutoUpdateReason? {
        if state.radarPlaying { return .radarPlaying }
        if state.scrubbing { return .scrubbing }
        if state.dropdownOpen { return .dropdownOpen }
        if state.updateInFlight || state.markerPresent || state.lockPresent { return .inFlight }
        if state.atQuit {
            return state.userInitiatedQuit ? nil : .windowVisible
        }
        switch policy {
        case .noVisibleWindow:
            return state.windowVisible ? .windowVisible : nil
        case .radarOnly:
            return nil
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
    public static let healthDelay: TimeInterval = 20
    public static let installerHealthWait: TimeInterval = 90
    public static let downloadTimeout: TimeInterval = 120

    /// Absent stored value means on. The defaults key itself lives only in the share app target.
    public static func enabled(stored: Bool?) -> Bool { stored ?? true }

    public static func shouldCheck(lastCheck: Date?, now: Date, enabled: Bool) -> Bool {
        guard enabled else { return false }
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= interval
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
        public init(name: String, ageSeconds: TimeInterval) {
            self.name = name
            self.ageSeconds = ageSeconds
        }
    }

    public static let staleStageAge: TimeInterval = 24 * 60 * 60

    public static func namesToRemove(items: [Item], destinationExists: Bool, healthMatchesRunningBuild: Bool) -> [String] {
        var out: [String] = []
        for item in items where item.name.contains(".Skyline.app.new.") && item.ageSeconds >= staleStageAge {
            out.append(item.name)
        }
        if destinationExists && healthMatchesRunningBuild {
            for item in items where item.name.contains(".Skyline.app.previous.") {
                out.append(item.name)
            }
        }
        return out
    }
}

/// The command the share app uses to spawn its baked installer. The default `UpdateScript.command` is separate.
public enum ShareInstallCommand {
    public static let logPrefix = "skyline-share-update-"
    public static let lockName = "skyline-share-install.lock"
    public static let fixedPATH = "/usr/bin:/bin:/usr/sbin:/sbin"

    public enum Kind: Equatable, Sendable {
        case preflight
        case automatic
        case atQuit
        case manual
    }

    public struct Invocation: Equatable, Sendable {
        public var installerArguments: [String]
        public var environment: [String: String]
        public var shell: String
        public var opensByName: Bool
    }

    public static func environment(home: String, tmpdir: String, dest: String) -> [String: String] {
        [
            "PATH": fixedPATH,
            "HOME": home,
            "TMPDIR": tmpdir,
            "SKYLINE_INSTALL_DEST": dest
        ]
    }

    public static func make(kind: Kind, installer: String, zip: String, expectBuild: Int, newerThan: Int,
                            dest: String, home: String, tmpdir: String, resultLog: String) -> Invocation {
        var args = [installer]
        switch kind {
        case .preflight:
            args += ["--preflight", "--expect-build", String(expectBuild), "--newer-than", String(newerThan), zip]
        case .automatic, .manual:
            args += ["--expect-build", String(expectBuild), "--newer-than", String(newerThan), zip]
        case .atQuit:
            args += ["--no-relaunch", "--expect-build", String(expectBuild), "--newer-than", String(newerThan), zip]
        }
        let env = environment(home: home, tmpdir: tmpdir, dest: dest)
        let quotedLog = shellQuote(resultLog)
        let quotedPartial = shellQuote(resultLog + ".partial")
        let joined = args.map(shellQuote).joined(separator: " ")
        let deleteOnFailure = kind == .automatic || kind == .atQuit
        let failure: String
        if deleteOnFailure {
            failure = "rm -f \(quotedPartial) \(quotedLog)"
        } else {
            failure = "mv -f \(quotedPartial) \(quotedLog)"
        }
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

    public static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func isShareFailureLogName(_ name: String) -> Bool {
        if name.hasSuffix(".partial") { return false }
        return name.hasPrefix(logPrefix) && name.hasSuffix(".txt")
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
