import Foundation

/// Sentences the Shortcuts / Siri intents speak (L22). Pure, so they're tested on any platform.
public enum IntentText {
    /// "Boston: 64°, Partly Cloudy. High 70°, low 55°. Rain likely from 3 PM (70%). Flood Warning in effect."
    public static func weather(_ report: WeatherReport, name: String, units: DisplayUnits, now: Date) -> String {
        var parts = ["\(name): \(units.temperatureString(report.current.temperature)), \(report.current.condition.description)."]
        if let t = report.today(at: now) {
            parts.append("High \(units.temperatureString(t.high)), low \(units.temperatureString(t.low)).")
        }
        let tz = report.timeZone
        parts.append(Briefing.headline(report, now: now, hourLabel: hourLabel(tz), units: units))
        if let a = report.activeAlerts(at: now).filter({ !$0.isCancellation }).max(by: { $0.severity < $1.severity }) {
            parts.append(alertPhrase(a, now: now, timeZone: tz))
        }
        return parts.joined(separator: " ") + staleNote(report, now: now)
    }

    /// "4 PM", in the city's time zone.
    private static func hourLabel(_ timeZone: TimeZone) -> (Date) -> String {
        let f = DateFormatter(); f.timeZone = timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "h a"
        return { f.string(from: $0) }
    }

    /// "Flood Warning in effect.", or "Winter Storm Warning from Tuesday 7 PM." for one that hasn't started.
    public static func alertPhrase(_ alert: WeatherAlert, now: Date, timeZone: TimeZone) -> String {
        guard alert.startsLater(at: now), let start = alert.startTime else { return "\(alert.event) in effect." }
        let f = DateFormatter(); f.timeZone = timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        f.calendar = cal
        f.dateFormat = cal.isDate(start, inSameDayAs: now) ? "h a" : "EEEE h a"
        return "\(alert.event) from \(f.string(from: start))."
    }

    /// " (as of 7:10 AM)" when the answer comes from old data (offline fallback, or over an hour old),
    /// so Siri doesn't read an hours-old temperature as current (QA batch 6 I1). Empty when fresh.
    public static func staleNote(_ report: WeatherReport, now: Date) -> String {
        guard report.isOfflineFallback || now.timeIntervalSince(report.dataAsOf) > 3600 else { return "" }
        let f = DateFormatter(); f.timeZone = report.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        // Same-day check in the city's own zone too, so Tokyo at 11 PM there isn't "today" by the Mac's clock (N1).
        var cal = Calendar(identifier: .gregorian); cal.timeZone = report.timeZone
        f.calendar = cal
        f.dateFormat = cal.isDate(report.dataAsOf, inSameDayAs: now) ? "h:mm a" : "EEE h:mm a"
        return " (as of \(f.string(from: report.dataAsOf)))"
    }

    /// Uses the same 15-minute rule as the rain notification and the briefing. When the 15-minute forecast has
    /// nothing to announce, the answer is `RainTiming`'s, the sentence the headline and the rain card print: a dry
    /// 15-minute forecast used to answer "no rain expected in the next 2 hours" under a headline that said
    /// "Rain likely around 11 AM (70%)". Where there's no 15-minute data it falls back to the hourly chance. The
    /// backup sources can have no chance either: then an amount or a rain icon still counts, and with none of them
    /// it says so rather than "0%".
    public static func rain(_ report: WeatherReport, name: String, now: Date) -> String {
        rainSentence(report, name: name, now: now) + staleNote(report, now: now)
    }

    private static func rainSentence(_ report: WeatherReport, name: String, now: Date) -> String {
        if let s = report.nowcastSummary(at: now) { return "\(name): \(s)." }
        let next = report.hourly.filter { $0.time > now && $0.time <= now.addingTimeInterval(2 * 3600) }
        let dryWord = RainTiming.word(temperatures: [report.current.temperature] + next.map(\.temperature))
        if report.minutely.contains(where: { $0.time > now }) {
            if let timing = RainTiming.next(report, now: now), !timing.isUnavailable {
                return "\(name): \(RainTiming.sentence(timing, hourLabel: hourLabel(report.timeZone)))."
            }
            // No hourly forecast to go by: the 15-minute one answers, for as far as it reaches and no further.
            let window = RainTiming.nowcastWindow(report.minutely, now: now)
            return report.current.condition.isPrecipitation
                ? "\(name): \(report.current.condition.description) continuing for the next \(window)."
                : "\(name): no \(dryWord) expected in the next \(window)."
        }
        if report.current.condition.isPrecipitation, let line = RainTiming.text(report, now: now, hourLabel: hourLabel(report.timeZone)) {
            return "\(name): \(line)."
        }
        if let peak = next.max(by: { ($0.precipitationProbability ?? -1) < ($1.precipitationProbability ?? -1) }),
           let chance = peak.precipitationProbability {
            return "\(name): \(Int(chance.rounded()))% chance of \(RainTiming.word(peak)) in the next 2 hours."
        }
        if let wet = next.first(where: RainTiming.isWet) { return "\(name): \(RainTiming.word(wet)) likely in the next 2 hours." }
        return !next.isEmpty && next.allSatisfy { $0.precipitation != nil }
            ? "\(name): no \(dryWord) expected in the next 2 hours."
            : "\(name): the \(dryWord) forecast isn't available right now."
    }
}
