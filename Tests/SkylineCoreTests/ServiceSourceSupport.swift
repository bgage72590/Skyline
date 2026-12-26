import Foundation
import XCTest

/// The weather service's own source, for tests that hold its order of steps.
///
/// The service is several files (`WeatherService.swift` and its `WeatherService+….swift` extensions), and a
/// step can move between them. So nothing here names one of them: a test asks for the file that declares a
/// function, or for all of them together.
enum ServiceSource {
    struct File {
        var name: String
        var text: String
    }

    struct MissingDeclaration: Error, CustomStringConvertible {
        var description: String
    }

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static var servicesDirectory: URL {
        repoRoot.appendingPathComponent("Sources/SkylineCore/Services", isDirectory: true)
    }

    /// Every Swift file in `Sources/SkylineCore/Services`, by name.
    static func files() throws -> [File] {
        let names = try FileManager.default.contentsOfDirectory(atPath: servicesDirectory.path)
            .filter { $0.hasSuffix(".swift") }.sorted()
        return try names.map { name in
            File(name: name, text: try String(contentsOf: servicesDirectory.appendingPathComponent(name), encoding: .utf8))
        }
    }

    /// `WeatherService.swift` and its extensions.
    static func weatherServiceFiles() throws -> [File] {
        try files().filter { $0.name == "WeatherService.swift" || $0.name.hasPrefix("WeatherService+") }
    }

    /// The weather service's files as one text.
    static func weatherServiceText() throws -> String {
        try weatherServiceFiles().map(\.text).joined(separator: "\n")
    }

    /// The one weather-service file that declares `signature` (`"func buildReport("`).
    static func file(declaring signature: String) throws -> File {
        let hits = try weatherServiceFiles().filter { code($0.text).contains(signature) }
        guard hits.count == 1, let hit = hits.first else {
            throw MissingDeclaration(description: "\(signature) is declared in \(hits.count) weather-service files, not one")
        }
        return hit
    }

    /// A member function's text, from its signature to the next member-level declaration or the end of the
    /// file. Functions nested inside it are indented further and stay part of it.
    static func memberFunction(_ signature: String) throws -> String {
        let text = try file(declaring: signature).text
        return try memberFunction(signature, in: text)
    }

    static func memberFunction(_ signature: String, in text: String) throws -> String {
        guard let start = text.range(of: signature) else {
            throw MissingDeclaration(description: "\(signature) not found")
        }
        let lines = text[start.lowerBound...].split(separator: "\n", omittingEmptySubsequences: false)
        var body: [Substring] = []
        for (index, line) in lines.enumerated() {
            if index > 0, isMemberDeclaration(line) { break }
            body.append(line)
        }
        return body.joined(separator: "\n")
    }

    /// A declaration at member level: four spaces, optional modifiers, then `func`, `var`, `let`, `struct`…
    private static func isMemberDeclaration(_ line: Substring) -> Bool {
        guard line.hasPrefix("    "), !line.hasPrefix("     ") else { return line.hasPrefix("}") }
        var rest = line.dropFirst(4)
        let modifiers = ["private ", "fileprivate ", "internal ", "public ", "static ", "nonisolated ", "private(set) "]
        var stripped = true
        while stripped {
            stripped = false
            for modifier in modifiers where rest.hasPrefix(modifier) {
                rest = rest.dropFirst(modifier.count)
                stripped = true
            }
        }
        return ["func ", "var ", "let ", "struct ", "enum ", "init(", "// MARK"].contains { rest.hasPrefix($0) }
    }

    /// `text` without its comment lines, so a step named in a comment doesn't count as the step.
    static func code(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    static func count(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }
}

/// The order the report pipeline has to keep, so that scoring and learning only ever see the raw blend.
///
/// 1. The raw hours and days are copied (`rawHourly`, `rawDaily`) before anything is calibrated or corrected.
/// 2. The rain-chance calibration comes after that copy and before the bias correction.
/// 3. The bias correction comes before the copy the display anchor starts from (`unanchoredHourly`).
/// 4. The observation anchor comes after that, and so after the raw copy too.
/// 5. Each of those steps is there once, and the samples that are scored are made from the raw copies.
enum ReportPipelineOrder {
    static let rawHourly = "let rawHourly = hourly"
    static let rawDaily = "let rawDaily = daily"
    static let popCalibration = "PopCalibration.apply("
    static let biasCorrection = "BiasCorrection.apply("
    static let unanchoredHourly = "let unanchoredHourly = hourly"
    static let unanchoredDaily = "let unanchoredDaily = daily"
    static let anchor = "anchorToOfficial("

    /// What `body` (the text of the function that assembles a report) gets wrong. Empty when it is in order.
    static func violations(in body: String) -> [String] {
        let code = ServiceSource.code(body)
        var found: [String] = []
        func position(_ marker: String) -> String.Index? {
            let count = ServiceSource.count(of: marker, in: code)
            if count != 1 { found.append("`\(marker)` appears \(count) times, not once") }
            return code.range(of: marker)?.lowerBound
        }
        func ordered(_ first: String.Index?, _ firstName: String, before second: String.Index?, _ secondName: String) {
            guard let first, let second else { return }
            if first >= second { found.append("\(firstName) has to come before \(secondName)") }
        }
        let rawH = position(rawHourly), rawD = position(rawDaily)
        let pop = position(popCalibration), bias = position(biasCorrection)
        let unanchoredH = position(unanchoredHourly), unanchoredD = position(unanchoredDaily)
        let anchored = position(anchor)

        ordered(rawH, "the raw hourly copy", before: pop, "the rain-chance calibration")
        ordered(rawD, "the raw daily copy", before: pop, "the rain-chance calibration")
        ordered(pop, "the rain-chance calibration", before: bias, "the bias correction")
        ordered(rawH, "the raw hourly copy", before: bias, "the bias correction")
        ordered(rawD, "the raw daily copy", before: bias, "the bias correction")
        ordered(bias, "the bias correction", before: unanchoredH, "the un-anchored hourly copy")
        ordered(bias, "the bias correction", before: unanchoredD, "the un-anchored daily copy")
        ordered(unanchoredH, "the un-anchored hourly copy", before: anchored, "the observation anchor")
        ordered(unanchoredD, "the un-anchored daily copy", before: anchored, "the observation anchor")
        ordered(rawH, "the raw hourly copy", before: anchored, "the observation anchor")
        ordered(rawD, "the raw daily copy", before: anchored, "the observation anchor")

        // What is scored is made from the raw copies and nothing later.
        for needed in ["blended: rawHourly", "measureFresh ? rawDaily : []", "measureFresh ? rawHourly : []",
                       "measureFresh ? unanchoredDaily : []"] where !code.contains(needed) {
            found.append("measurement no longer reads `\(needed)`")
        }
        // The copies are constants: nothing can write a displayed value back into them.
        for copy in ["rawHourly", "rawDaily", "unanchoredHourly", "unanchoredDaily"] {
            for write in ["var \(copy)", "&\(copy)", "\(copy) = ", "\(copy)["] where code.contains(write) {
                if write == "\(copy) = ", ServiceSource.count(of: write, in: code) == 1 { continue }
                found.append("`\(copy)` is written to (`\(write)`)")
            }
        }
        return found
    }
}
