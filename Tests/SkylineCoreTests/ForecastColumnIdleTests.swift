import XCTest
@testable import SkylineCore

/// The city page's forecast column used to wake every 250 ms for 30 s after each appearance, in case
/// a QA hook wanted it scrolled. The app's views don't build on Linux, so these read the source: the
/// column must wait for nothing, a scroll request must arrive as an observed change, and the hooks
/// must not wait unless their launch argument is there.
final class ForecastColumnIdleTests: XCTestCase {
    private let page = "Sources/Skyline/Views/LocationDetailView.swift"

    func testTheForecastColumnWaitsForNothing() throws {
        let column = try code("struct ForecastColumn", in: page)
        XCTAssertFalse(column.contains("Task.sleep"), "nothing in the column sleeps, so nothing in it polls")
        XCTAssertFalse(column.contains("for i in"), "no counting loop")
        XCTAssertFalse(column.contains("for _ in"), "no counting loop")
        XCTAssertFalse(column.contains("while "), "no waiting loop")
        XCTAssertFalse(column.contains("Timer"), "no timer either")
        XCTAssertFalse(column.contains("TimelineView"))
        // Its one task hands straight over to the QA hooks.
        XCTAssertEqual(column.components(separatedBy: ".task").count - 1, 1)
        let task = try XCTUnwrap(column.range(of: ".task {"))
        let body = column[task.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(body.hasPrefix("await ScrollProbe.runIfRequested(store: store, report: report, proxy: proxy)"), String(body.prefix(120)))
    }

    func testAScrollRequestArrivesAsAnObservedChange() throws {
        let column = try code("struct ForecastColumn", in: page)
        // Read in the body, so the store's observation is what wakes the column.
        XCTAssertTrue(column.contains("let scrollRequest = store.scrollToDailyRequest"))
        let change = try XCTUnwrap(column.range(of: ".onChange(of: scrollRequest) { _, _ in"))
        let action = column[change.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(action.hasPrefix("proxy.scrollTo(ScrollProbe.dailyID, anchor: .top)"), String(action.prefix(80)))
        // The card it scrolls to still carries that id.
        XCTAssertTrue(column.contains(".id(ScrollProbe.dailyID)"))

        let store = try String(contentsOf: root.appendingPathComponent("Sources/Skyline/Stores/WeatherStore.swift"), encoding: .utf8)
        XCTAssertTrue(store.contains("\n    var scrollToDailyRequest = 0\n"), "an observed property of the store, as focusContentRequest is")
        XCTAssertTrue(store.contains("\n@Observable\nfinal class WeatherStore {"))
    }

    func testTheHitTestAsksThroughTheStore() throws {
        let probe = try code("enum OverscanHitProbe", in: "Sources/Skyline/Support/OverscanHitProbe.swift")
        XCTAssertEqual(probe.components(separatedBy: "store.scrollToDailyRequest += 1").count - 1, 1)
        // It still measures the scroll before and after asking.
        let ask = try XCTUnwrap(probe.range(of: "store.scrollToDailyRequest += 1"))
        let before = try XCTUnwrap(probe.range(of: "let scrollBefore = ScrollProbe.heroMinY"))
        let after = try XCTUnwrap(probe.range(of: "let scrollAfter = ScrollProbe.heroMinY"))
        XCTAssertLessThan(before.lowerBound, ask.lowerBound)
        XCTAssertLessThan(ask.lowerBound, after.lowerBound)
    }

    func testTheOldUnobservedFlagIsGone() throws {
        // A flag nobody observes is what needed the poll.
        let files = try appSources()
        XCTAssertGreaterThan(files.count, 40, "the app's sources were found")
        for (name, text) in files {
            XCTAssertFalse(text.contains("pendingScrollToDaily"), name)
        }
    }

    func testTheHooksWaitOnlyBehindTheirLaunchArguments() throws {
        let probe = try code("enum ScrollProbe", in: page)
        let run = try XCTUnwrap(probe.range(of: "static func runIfRequested("))
        let body = String(probe[run.lowerBound...])
        let card = try XCTUnwrap(body.range(of: #"if let card = UserDefaults.standard.string(forKey: "SkylineScrollToCard") {"#))
        let test = try XCTUnwrap(body.range(of: #"guard UserDefaults.standard.bool(forKey: "SkylineScrollTest"), !ran else { return }"#))
        XCTAssertLessThan(card.lowerBound, test.lowerBound)

        // Before the first argument is looked at, nothing waits.
        XCTAssertFalse(body[..<card.lowerBound].contains("await"))
        // Between the two, the only wait is inside the card hook's own braces.
        let between = String(body[card.upperBound..<test.lowerBound])
        let close = try XCTUnwrap(between.range(of: "\n        }"), "the card hook's closing brace")
        XCTAssertTrue(between[..<close.lowerBound].contains("try? await Task.sleep(for: .seconds(3))"), "the card comes on screen after ~3 s, as before")
        XCTAssertTrue(between[..<close.lowerBound].contains(#"proxy.scrollTo("forecast-\(card)", anchor: .center)"#))
        XCTAssertFalse(between[close.upperBound...].contains("await"), "no wait outside the hook")
        // Everything else that waits comes after the scroll test's guard.
        XCTAssertTrue(body[test.upperBound...].contains("Task.sleep"))
    }

    func testTheCardsTheHookNamesStillExist() throws {
        let column = try code("struct ForecastColumn", in: page)
        for card in ["outlook", "notes", "models"] {
            XCTAssertTrue(column.contains(#".id("forecast-\#(card)")"#), card)
        }
        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains(#"| `-SkylineScrollToCard outlook\|notes\|models` | Scroll the forecast column to that card after ~3 s |"#))
    }

    // MARK: Reading the app's source

    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func appSources() throws -> [(String, String)] {
        let dir = root.appendingPathComponent("Sources/Skyline")
        let files = try XCTUnwrap(FileManager.default.enumerator(atPath: dir.path))
        var out: [(String, String)] = []
        for case let f as String in files where f.hasSuffix(".swift") {
            out.append((f, try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)))
        }
        return out
    }

    /// The declaration that starts with `start`, to its closing brace, without comments.
    private func code(_ start: String, in path: String) throws -> String {
        let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
        let from = try XCTUnwrap(source.range(of: start), "\(start) isn't in \(path)").lowerBound
        var depth = 0
        for i in source[from...].indices {
            if source[i] == "{" { depth += 1 }
            if source[i] == "}" {
                depth -= 1
                if depth == 0 { return String(source[from...i]) }
            }
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}
