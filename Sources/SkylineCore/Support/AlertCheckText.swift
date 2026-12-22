import Foundation

/// What to say when Skyline can't tell whether there are warnings. An empty space would look like "none".
public enum AlertCheckText {
    /// "Couldn't check for weather warnings since 2:10 PM." Nil when they're current, and where none are issued.
    public static func note(_ report: WeatherReport) -> String? {
        guard case .failed(let last)? = report.alertCheck else { return nil }
        return "Couldn't check for weather warnings\(last.map { " since \(time($0, report))" } ?? "")."
    }

    static func time(_ date: Date, _ report: WeatherReport) -> String {
        let f = DateFormatter(); f.timeZone = report.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
        var cal = Calendar(identifier: .gregorian); cal.timeZone = report.timeZone
        f.calendar = cal
        f.dateFormat = cal.isDate(date, inSameDayAs: report.fetchedAt) ? "h:mm a" : "EEE h:mm a"
        return f.string(from: date)
    }
}
