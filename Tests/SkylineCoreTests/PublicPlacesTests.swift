import Foundation
import XCTest
@testable import SkylineCore

/// This repository is public, so nothing in it may show where somebody lives or which places they saved.
/// These checks list what is allowed: a list of what to avoid would give away the thing it protects.
final class PublicPlacesTests: XCTestCase {
    /// Well-known cities. Anything within 40 km counts as the city. Add one when a test needs it.
    private static let cities: [(name: String, latitude: Double, longitude: Double)] = [
        ("New York", 40.71, -74.01), ("Philadelphia", 39.95, -75.17), ("Boston", 42.36, -71.06),
        ("Washington", 38.90, -77.04), ("Baltimore", 39.29, -76.61), ("Atlanta", 33.75, -84.39),
        ("Miami", 25.76, -80.19), ("Tampa", 27.95, -82.46), ("Chicago", 41.88, -87.63),
        ("Detroit", 42.33, -83.05), ("Cleveland", 41.50, -81.69), ("Buffalo", 42.89, -78.88),
        ("Minneapolis", 44.98, -93.27), ("Dallas", 32.78, -96.80), ("Houston", 29.76, -95.37),
        ("Denver", 39.74, -104.99), ("Phoenix", 33.45, -112.07), ("Seattle", 47.61, -122.33),
        ("Portland, Oregon", 45.52, -122.68), ("San Francisco", 37.77, -122.42),
        ("Los Angeles", 34.05, -118.24), ("San Diego", 32.72, -117.16),
        ("Toronto", 43.65, -79.38), ("Vancouver", 49.28, -123.12),
    ]

    /// Smaller places a test needs for what they are: towns on the border, the other Portlands in a search
    /// result, a radar site. These have to match to 5 km.
    private static let spots: [(name: String, latitude: Double, longitude: Double)] = [
        ("Key West", 24.55, -81.78), ("Eastport, Maine", 44.91, -66.99), ("Calais, Maine", 45.18, -67.28),
        ("Burlington, Vermont", 44.48, -73.21), ("Spokane", 47.66, -117.43), ("Portland, Maine", 43.66, -70.26),
        ("Portland, Indiana", 40.43, -84.98), ("Portland, Texas", 27.88, -97.32),
        ("Islip, Long Island", 40.79, -73.13), ("KOKX radar", 40.87, -72.86),
        ("made-up digits for rounding", 40.12, -75.99),
    ]

    /// Big airports, plus the ones a parsing test quotes. KXXX is nobody's.
    private static let airports: Set<String> = ["KNYC", "KJFK", "KLGA", "KPHL", "KSFO", "KOAK", "KSDB", "KXXX"]
    /// Radar sites and forecast offices. Each stands for a whole region.
    private static let regions: Set<String> = ["KOKX", "KDIX", "KLOT", "KBOU", "KOTX", "KAMX", "KKJK"]

    /// Finds `latitude: 40.71, longitude: -74.01`, the same in JSON, and the ids made from them:
    /// `40.7128,-74.0060` for a saved city and `here@40.8,-74.0` for My Location.
    func testCoordinatesAreWellKnownPlaces() throws {
        let written = #""?latitude"?\s*:\s*(-?[0-9]+(?:\.[0-9]+)?)\s*,\s*"?longitude"?\s*:\s*(-?[0-9]+(?:\.[0-9]+)?)"#
        let saved = #"(?<![0-9.])(-?[0-9]{1,2}\.[0-9]{4}),(-?[0-9]{1,3}\.[0-9]{4})(?![0-9])"#
        let here = #"here@(-?[0-9]+\.[0-9]+),(-?[0-9]+\.[0-9]+)"#
        var checked = 0
        for (pattern, isCorner) in [(written, true), (saved, false), (here, false)] {
            for match in try Self.matches(pattern) {
                guard let latitude = Double(match.groups[0]), let longitude = Double(match.groups[1]) else { continue }
                // The contiguous states and the border. Elsewhere the tests use made-up points.
                guard (24...50).contains(latitude), (-125 ... -66).contains(longitude) else { continue }
                checked += 1
                // Whole and half degrees are the corners of a made-up grid.
                if isCorner, latitude * 2 == (latitude * 2).rounded(), longitude * 2 == (longitude * 2).rounded() { continue }
                let place = Coordinate(latitude: latitude, longitude: longitude)
                XCTAssertTrue(Self.isWellKnown(place), "\(match.file):\(match.line) isn't a well-known place. "
                    + "Use a city from the list above, or add a big one if the test needs it.")
            }
        }
        XCTAssertGreaterThan(checked, 500, "the search found the coordinates it is meant to check")
    }

    /// The nearest weather station says where a place is as well as its coordinates do. Any quoted code counts,
    /// and those in a report or an address.
    func testStationsAreWellKnownAirports() throws {
        let found = try Self.matches(#"(?:METAR |SPECI |stations/|")(K[A-Z]{3})\b"#)
        let allowed = Self.airports.union(Self.regions)
        for match in found {
            XCTAssertTrue(allowed.contains(match.groups[0]), "\(match.file):\(match.line) names a station that "
                + "isn't in the lists above. Use a big city's airport.")
        }
        XCTAssertGreaterThan(found.count, 100, "the search found the stations it is meant to check")
    }

    /// The replay reports My Location by itself. It has to find that place in the log it was given.
    func testReplayTakesMyLocationFromTheLog() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "replay-regime", withExtension: "jsonl", subdirectory: "Fixtures"))
        let log = try ForecastReplay.read(path: url.path)
        let home = "here@40.0,-75.2", trip = "here@41.8,-87.6"
        func sameRows(_ place: (Int) -> String) throws -> [String] {
            var records = log
            for i in records.indices { records[i].r.loc = place(i) }
            let text = ForecastReplay.evaluate(records).text
            let table = try XCTUnwrap(text.components(separatedBy: "\n\n").first { $0.hasPrefix("SAME ROWS.") })
            return table.components(separatedBy: "\n")
        }
        let mixed = try sameRows { $0 % 4 == 0 ? trip : home }
        XCTAssertTrue(mixed.contains { $0.hasPrefix(home + "\t") }, "the place with the most hours is My Location")
        XCTAssertFalse(mixed.contains { $0.hasPrefix(trip + "\t") }, "a short trip isn't")
        let moved = try sameRows { $0 % 4 == 0 ? home : trip }
        XCTAssertTrue(moved.contains { $0.hasPrefix(trip + "\t") }, "no place is built in")
        let none = try sameRows { _ in "39.9526,-75.1652" }
        XCTAssertFalse(none.contains { $0.hasPrefix("here@") }, "a log without My Location still reports")
    }

    // MARK: Reading the repository

    private struct Match {
        var file: String
        var text: NSString
        var offset: Int
        var groups: [String]

        /// Counted only when a check fails.
        var line: Int { text.substring(to: offset).components(separatedBy: "\n").count }
    }

    private static func isWellKnown(_ place: Coordinate) -> Bool {
        func near(_ list: [(name: String, latitude: Double, longitude: Double)], within km: Double) -> Bool {
            list.contains {
                NexradStation.distanceKm(place, Coordinate(latitude: $0.latitude, longitude: $0.longitude)) <= km
            }
        }
        return near(cities, within: 40) || near(spots, within: 5)
    }

    private static func matches(_ pattern: String) throws -> [Match] {
        let regex = try NSRegularExpression(pattern: pattern)
        var out: [Match] = []
        for (file, text) in try files() {
            let ns = text as NSString
            for found in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let groups = (1..<found.numberOfRanges).map { ns.substring(with: found.range(at: $0)) }
                out.append(Match(file: file, text: ns, offset: found.range.location, groups: groups))
            }
        }
        return out
    }

    /// Every text file in the repository's own folders, apart from the public table of radar sites.
    private static func files() throws -> [(file: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let kinds: Set<String> = ["swift", "json", "jsonl", "md", "sh", "py", "txt"]
        var out: [(file: String, text: String)] = []
        for folder in ["Sources", "Tests", "scripts", "docs"] {
            let base = root.appendingPathComponent(folder)
            guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walk where kinds.contains(url.pathExtension) && url.lastPathComponent != "NexradStations.swift" {
                out.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
            }
        }
        out.append(("README.md", try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)))
        return out
    }
}
