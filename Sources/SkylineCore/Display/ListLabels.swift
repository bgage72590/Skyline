import Foundation

/// How the notification settings name cities, and the line beside the "Cities…" button.
public enum NotifyCities {
    /// "My Location · Islip" for where the Mac is. Its town name alone read as one more saved city.
    public static func label(_ location: WeatherLocation) -> String {
        guard location.isCurrentLocation else { return location.name }
        let town = location.name.trimmingCharacters(in: .whitespaces)
        return town.isEmpty || town == "My Location" ? "My Location" : "My Location · \(town)"
    }

    /// "No cities", the one city's name, "All 5 cities" or "2 of 5 cities".
    public static func summary(_ cities: [WeatherLocation], notifying: Set<String>) -> String {
        let on = cities.filter { notifying.contains($0.id) }
        if on.isEmpty { return "No cities" }
        if on.count == 1 { return label(on[0]) }
        return on.count == cities.count ? "All \(on.count) cities" : "\(on.count) of \(cities.count) cities"
    }
}

/// A sidebar row names one warning. This says how many others are in force.
public enum AlertCount {
    /// "+2 more" for three warnings. Nil for one or none.
    public static func more(_ count: Int) -> String? {
        count > 1 ? "+\(count - 1) more" : nil
    }
}
