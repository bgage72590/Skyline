import Foundation
import SkylineCore

/// `swift run SkylineBacktest <verified.jsonl> [--since yyyy-mm-dd] [--until yyyy-mm-dd] [--tune]`
/// `    [--wind] [--collapse] [--prior days] [--held-out shown|lead|off] [--spread degrees|off]`
///
/// Replays the verification log with the previous learner and the current one.
/// `--since` and `--until` limit which valid times are scored (UTC, until exclusive).
/// Learning still uses every earlier hour. `--tune` searches the new-policy knobs on
/// everything before the last 14 days, then prints that choice on the last 14 days.
///
/// The rest change the new policy's bias correction, to compare one setting with another on the same log.
/// Left out, each is what the app does.
/// - `--collapse` counts an hour two Macs both checked once, as the app's scoring does
///   (`AccuracySync.collapsedForScoring`). A log merged from several Macs needs it.
/// - `--prior` is the day-prior the offset is shrunk with (`BiasCorrection.fastShrink`).
/// - `--held-out` is what the held-out on/off rule grades: `shown` the offset an hour is shown with, its
///   time-of-day part included; `lead` the lead offset alone; `off` no held-out rule.
/// - `--spread` is the day-to-day spread of the daily-mean error (°C) above which the correction stays
///   off. `off` never holds it off.
/// - `--wind` replays the per-city wind scale instead, and prints the raw and corrected wind error.
/// Exit 0 after printing the table. Exit 2 when the path is missing.
@main
struct SkylineBacktestMain {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        var since: Date?
        var until: Date?
        var tune = false
        var collapse = false
        var wind = false
        var prior: Double = BiasCorrection.fastShrink
        var gate = ForecastReplay.BiasGate.live
        var path: String?
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--tune" {
                tune = true
                index += 1
                continue
            }
            if arg == "--wind" {
                wind = true
                index += 1
                continue
            }
            if arg == "--collapse" {
                collapse = true
                index += 1
                continue
            }
            if arg == "--prior" || arg == "--held-out" || arg == "--spread" {
                guard index + 1 < args.count else {
                    usage()
                    return
                }
                let value = args[index + 1]
                switch (arg, value) {
                case ("--held-out", "shown"): gate.heldOut = true; gate.heldOutGradesTimeOfDay = true
                case ("--held-out", "lead"): gate.heldOut = true; gate.heldOutGradesTimeOfDay = false
                case ("--held-out", "off"): gate.heldOut = false; gate.heldOutGradesTimeOfDay = false
                case ("--spread", "off"): gate.maxDailyErrorSpreadC = nil
                default:
                    guard arg != "--held-out", let number = Double(value), number.isFinite, number >= 0 else {
                        usage()
                        return
                    }
                    if arg == "--prior" { prior = number } else { gate.maxDailyErrorSpreadC = number }
                }
                index += 2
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
        guard let path, !path.isEmpty, !(wind && tune) else {
            usage()
            return
        }
        do {
            var records = try ForecastReplay.read(path: path)
            if collapse { records = AccuracySync.collapsedForScoring(records) }
            if wind {
                let options = ForecastReplay.Options(scoreFrom: since, scoreUntil: until)
                print(WindReplay.evaluate(records, options: options).text)
            } else if tune {
                print(ForecastReplay.tune(records))
            } else {
                let options = ForecastReplay.Options(scoreFrom: since, scoreUntil: until,
                                                     shrinkPrior: prior, biasGate: gate)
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
        let text = "usage: SkylineBacktest <verified.jsonl> [--since yyyy-mm-dd] [--until yyyy-mm-dd] [--tune]"
            + " [--wind] [--collapse] [--prior days] [--held-out shown|lead|off] [--spread degrees|off]\n"
        FileHandle.standardError.write(Data(text.utf8))
        exit(2)
    }
}
