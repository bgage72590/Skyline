import Foundation
import SkylineCore

/// `swift run SkylineBacktest <verified.jsonl>`
/// Replays the verification log with the previous learner and the current one.
/// Exit 0 after printing the table. Exit 2 when the path is missing.
@main
struct SkylineBacktestMain {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 2, !args[1].isEmpty else {
            let usage = "usage: SkylineBacktest <verified.jsonl>\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(2)
        }
        do {
            let summary = try ForecastReplay.run(path: args[1])
            print(summary.text)
        } catch {
            let line = "SkylineBacktest: \(error)\n"
            FileHandle.standardError.write(Data(line.utf8))
            exit(1)
        }
    }
}
