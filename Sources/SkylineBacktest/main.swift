import Foundation
import SkylineCore

/// `swift run SkylineBacktest <verified.jsonl> [--since yyyy-mm-dd] [--until yyyy-mm-dd] [--tune]`
///
/// Replays the verification log with the previous learner and the current one.
/// `--since` and `--until` limit which valid times are scored (UTC, until exclusive).
/// Learning still uses every earlier hour. `--tune` searches the new-policy knobs on
/// everything before the last 14 days, then prints that choice on the last 14 days.
/// Exit 0 after printing the table. Exit 2 when the path is missing.
@main
struct SkylineBacktestMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        var since: Date?
        var until: Date?
        var tune = false
        var path: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--tune" {
                tune = true
                index += 1
                continue
            }
            if arg == "--since" || arg == "--until" {
                guard index + 1 < args.count, let day = day(args[index + 1]) else {
                    usage()
                    return
                }
                if arg == "--since" { since = day } else { until = day }
                index += 2
                continue
            }
            if arg.hasPrefix("-") || path != nil {
                usage()
                return
            }
            path = arg
            index += 1
        }
        guard let path, !path.isEmpty else {
            usage()
            return
        }
        do {
            let records = try ForecastReplay.read(path: path)
            if tune {
                print(ForecastReplay.tune(records))
            } else {
                let options = ForecastReplay.Options(scoreFrom: since, scoreUntil: until)
                print(ForecastReplay.evaluate(records, options: options).text)
            }
        } catch {
            let line = "SkylineBacktest: \(error)\n"
            FileHandle.standardError.write(Data(line.utf8))
            exit(1)
        }
    }

    static func day(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: text)
    }

    static func usage() {
        let text = "usage: SkylineBacktest <verified.jsonl> [--since yyyy-mm-dd] [--until yyyy-mm-dd] [--tune]\n"
        FileHandle.standardError.write(Data(text.utf8))
        exit(2)
    }
}
