import Foundation

/// How Skyline and its installer take turns. Skyline stays open until the new copy has passed every check. Then the installer
/// puts `ready` in its lock folder, and Skyline renames it to answer. `hand_over` in install-verified.sh is the other half.
public enum InstallHandoff {
    static let ready = "ready"

    public enum Answer: String, Sendable {
        /// Skyline is quitting, so the new copy can go in.
        case go
        /// Skyline is in use. The installer stops, and nothing changes.
        case wait
    }

    /// True once the installer that `pid` started has the new copy ready.
    public static func isReady(lock: URL, pid: Int32) -> Bool {
        let text = try? String(contentsOf: lock.appendingPathComponent(ready), encoding: .utf8)
        return text?.trimmingCharacters(in: .whitespacesAndNewlines) == String(pid)
    }

    /// False when the installer gave up first. There's nothing to quit for then.
    public static func answer(_ answer: Answer, lock: URL) -> Bool {
        (try? FileManager.default.moveItem(at: lock.appendingPathComponent(ready),
                                           to: lock.appendingPathComponent(answer.rawValue))) != nil
    }
}

/// An update that didn't go in, from the log its installer left.
public struct FailedInstall: Equatable, Sendable {
    public var build: Int
    public var date: Date
    public var message: String

    public init(build: Int, date: Date, message: String) {
        self.build = build
        self.date = date
        self.message = message
    }

    /// Skyline opens again after a failure and checks for updates right away. Without this pause it would quit for the
    /// same build over and over. A newer build doesn't wait.
    public func holdsOff(version: Int, now: Date) -> Bool {
        version == build && abs(now.timeIntervalSince(date)) < AutoUpdateSchedule.interval
    }

    /// The installer's own words, without its "REFUSING:" and the indented lines, which are for whoever reads the log.
    /// It tries more than once to open Skyline, so the same line can come up again.
    public static func message(log: String, installed: Int) -> String {
        var seen: Set<Substring> = []
        let reasons = log.split(whereSeparator: \.isNewline)
            .filter { $0.first?.isWhitespace == false && seen.insert($0).inserted }
            .map { line -> String in
                let refusal = ["REFUSING: ", "REFUSING TO INSTALL: "].first { line.hasPrefix($0) }
                let text = line.dropFirst(refusal?.count ?? 0)
                return text.prefix(1).uppercased() + text.dropFirst()
            }
        return (["Skyline is still on build \(installed)."] + (reasons.isEmpty ? ["The installer stopped without saying why."] : reasons))
            .joined(separator: "\n")
    }
}
