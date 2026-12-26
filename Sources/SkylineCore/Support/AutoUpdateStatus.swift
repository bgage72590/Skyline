import Foundation

/// The line under "Install updates automatically" in Settings, in plain English.
///
/// The updater reports every outcome as an `AutoUpdateReason`, a machine name such as `not_newer` that belongs in
/// the log. Settings used to print it as it was ("Last update check: not_newer."). This turns each one into a
/// sentence, and says which of them are a real problem. Nothing here decides anything: the gate, the checks and
/// the installer are untouched.
public enum AutoUpdateStatus {
    public enum Tone: Equatable, Sendable {
        /// Up to date, or switched off. Nothing to do.
        case fine
        /// An update is on its way and is waiting for something ordinary.
        case waiting
        /// Something stopped the update and it will not fix itself by being left alone.
        case problem
    }

    public struct Line: Equatable, Sendable {
        public var text: String
        public var tone: Tone

        public init(text: String, tone: Tone) {
            self.text = text
            self.tone = tone
        }
    }

    /// - Parameters:
    ///   - reason: how the last check ended. Nil when none has finished yet.
    ///   - build: the build that outcome is about: the new one when there is one, else the one installed.
    ///   - installedBuild: the build that is running.
    ///   - lastCheck: when the feed was last read, already written out ("Dec 26, 2026 at 9:41 AM"). Nil before the first.
    ///   - enabled: the Settings switch.
    public static func line(reason: AutoUpdateReason?, build: Int = 0, installedBuild: Int = 0,
                            lastCheck: String? = nil, enabled: Bool = true) -> Line {
        let off = Line(text: "Automatic updates are off.", tone: .fine)
        guard let reason else {
            if !enabled { return off }
            return Line(text: lastCheck.map { "Last checked \($0)." } ?? "Automatic updates are on.", tone: .fine)
        }
        let line = sentence(reason, build: build, installedBuild: installedBuild, lastCheck: lastCheck)
        // Switched off, the only thing still worth saying is a problem a manual update ran into.
        return enabled || line.tone == .problem ? line : off
    }

    private static func sentence(_ reason: AutoUpdateReason, build: Int, installedBuild: Int, lastCheck: String?) -> Line {
        let checked = lastCheck.map { " Last checked \($0)." } ?? ""
        // Only a build newer than this one is worth naming.
        let named = build > installedBuild && build > 0 ? "Build \(build)" : "A newer version"
        switch reason {
        case .notNewer, .ok:
            return Line(text: "You’re up to date.\(checked)", tone: .fine)
        case .disabled:
            return Line(text: "Automatic updates are off.", tone: .fine)
        case .feedChanged:
            return Line(text: "Checking for a new version…", tone: .waiting)
        case .downloadRequested:
            return Line(text: "\(named) is downloading from iCloud.", tone: .waiting)
        case .notCurrent, .timedOut:
            return Line(text: "A newer version is still downloading from iCloud. Skyline will check again shortly.", tone: .waiting)
        case .windowVisible, .dropdownOpen, .quietPeriod:
            return Line(text: "\(named) is ready. It installs once Skyline’s windows have been closed for a couple of minutes.", tone: .waiting)
        case .radarPlaying, .scrubbing:
            return Line(text: "\(named) is ready. It installs once the radar is paused.", tone: .waiting)
        case .inFlight:
            return Line(text: "An update is already under way on this Mac.", tone: .waiting)
        case .badBuild:
            return Line(text: "\(build > 0 ? "Build \(build)" : "The last build") didn’t pass its check on this Mac, so it was skipped. The next build will install as usual.", tone: .problem)
        case .preflightFailed, .inconsistentFolder, .probeFailed:
            return Line(text: "The new version didn’t pass Skyline’s checks, so nothing changed. Skyline will check again later.", tone: .problem)
        case .installFailed:
            return Line(text: "The last update didn’t finish, so nothing changed. Skyline will try again later.", tone: .problem)
        case .destNotAllowed, .notShareIdentity, .notApp, .symlink, .parentNotWritable, .translocated, .readOnly:
            return Line(text: "Skyline can’t update itself from where it is. Move it to an Applications folder this account can change, then open it again.", tone: .problem)
        case .releasesDirRefused:
            return Line(text: "Skyline can’t find its releases folder. Check that iCloud Drive is on.", tone: .problem)
        }
    }

    /// True when a line still carries a machine name: a word with an underscore in it (`not_newer`), or the old
    /// "Last update check:" prefix that used to introduce one. The tests hold every line to this.
    public static func leaksCode(_ text: String) -> Bool {
        if text.contains("Last update check:") { return true }
        if text.range(of: #"[A-Za-z0-9]_[A-Za-z0-9]"#, options: .regularExpression) != nil { return true }
        let words = Set(text.lowercased().split { !$0.isLetter && $0 != "_" }.map(String.init))
        return AutoUpdateReason.allCases.contains { $0.rawValue.contains("_") && words.contains($0.rawValue) }
    }
}
