import XCTest
@testable import SkylineCore

/// A warning's full text: which one opens, and that the page, the window and a quit all get along with it.
final class AlertDetailTests: XCTestCase {
    private let f = Batch6Fixture()

    private func alert(_ id: String, ends: TimeInterval?) -> WeatherAlert {
        WeatherAlert(id: id, event: "Flood Warning", headline: nil, severity: .severe, urgency: nil, areaDescription: nil,
                     description: nil, instruction: nil, effective: f.now, expires: nil,
                     ends: ends.map { f.now.addingTimeInterval($0) }, senderName: nil)
    }

    // MARK: Which alert opens

    func testTheAlertAskedForIsTheOneThatOpens() {
        let first = alert("a", ends: 3600), second = alert("b", ends: 7200)
        let report = f.report(alerts: [first, second])
        XCTAssertEqual(report.activeAlert(id: "a", at: f.now), first)
        XCTAssertEqual(report.activeAlert(id: "b", at: f.now), second)
        XCTAssertNil(report.activeAlert(id: "c", at: f.now), "not this city's, or replaced since")
        XCTAssertNil(report.activeAlert(id: nil, at: f.now), "nobody asked")
        XCTAssertNil(f.report().activeAlert(id: "a", at: f.now), "no alerts at all")
    }

    func testAnAlertThatIsOverDoesNotOpen() {
        var cancelled = alert("cancelled", ends: 3600)
        cancelled.isCancellation = true
        let report = f.report(alerts: [alert("a", ends: 3600), cancelled, alert("no end", ends: nil)])
        XCTAssertEqual(report.activeAlert(id: "a", at: f.now.addingTimeInterval(3599))?.id, "a")
        XCTAssertNil(report.activeAlert(id: "a", at: f.now.addingTimeInterval(3600)))
        XCTAssertNil(report.activeAlert(id: "cancelled", at: f.now))
        XCTAssertEqual(report.activeAlert(id: "no end", at: f.now.addingTimeInterval(864_000))?.id, "no end")
    }

    // MARK: App source (the app target does not compile on Linux)

    /// The lazy stack drops the banner once it scrolls away, and the wide/narrow switch rebuilds the whole column.
    /// A sheet on either one can't open while it's gone.
    func testTheTextOpensFromThePageNotFromAnythingThatScrollsAway() throws {
        let views = "Sources/Skyline/Views/"
        let banner = try code("struct AlertBanner", in: views + "ForecastSections.swift")
        XCTAssertFalse(banner.contains(".sheet("))
        XCTAssertFalse(banner.contains("pendingAlertID"))
        XCTAssertEqual(banner.components(separatedBy: "store.alertDetail = ").count - 1, 2, "Full Alert, and each of the others")
        XCTAssertFalse(try code("struct ForecastColumn", in: views + "LocationDetailView.swift").contains(".sheet("))

        // `body` holds the switch between the two layouts, and the sheet comes after it.
        let body = try code("var body: some View", in: views + "LocationDetailView.swift")
        let layouts = try XCTUnwrap(body.range(of: "wideLayout(report)"))
        let sheet = try XCTUnwrap(body.range(of: ".sheet(item: Bindable(store).alertDetail)"))
        XCTAssertLessThan(layouts.upperBound, sheet.lowerBound)
        XCTAssertTrue(body.contains(".onChange(of: report?.activeAlert(id: store.pendingAlertID), initial: true)"))
    }

    func testTheTextClosesWithItsCityAndItsWindow() throws {
        let store = "Sources/Skyline/Stores/WeatherStore.swift"
        XCTAssertTrue(try code("var selectedID: String?", in: store).contains("alertDetail = nil"))
        XCTAssertTrue(try code("func setMainWindowOpen", in: store).contains("alertDetail = nil"))
    }

    /// ContentView shows plain black while the window counts as closed. ⌘Q used to say "closed" first and then ask the
    /// window to close, which it won't do with a sheet on it.
    func testTheWindowCountsAsClosedOnlyOnceItIsGone() throws {
        let quit = "Sources/Skyline/Integration/QuitAndHotkey.swift"
        let close = try code("static func closeWindows()", in: quit)
        XCTAssertFalse(close.contains("setMainWindowOpen"))
        XCTAssertTrue(close.contains("if isMain, w.attachedSheet != nil, let dismiss = AppActions.dismissMainWindow {"))
        XCTAssertTrue(try code("enum AppActions", in: "Sources/Skyline/App/SkylineApp.swift")
            .contains("withTransaction(\\.dismissBehavior, .destructive) { dismissWindow(id: SceneID.main) }"))
        XCTAssertTrue(try code("struct ContentView", in: "Sources/Skyline/Views/ContentView.swift")
            .contains("AppActions.register(dismissWindow)"))

        XCTAssertTrue(try code("static func isAppWindow", in: quit).contains("!w.isSheet"), "a sheet has no close button to click")

        let note = try code("private static func noteMainWindowClosed()", in: quit)
        XCTAssertEqual(note.components(separatedBy: "setMainWindowOpen(false)").count - 1, 2)
        XCTAssertTrue(note.contains("guard AppActions.mainWindowIsOnScreen else {"))
        XCTAssertTrue(note.contains("if !AppActions.mainWindowIsOnScreen { IntentStore.shared?.setMainWindowOpen(false) }"))
    }

    func testTheTextNeverHoldsUpAQuit() throws {
        let file = "Sources/Skyline/Views/AlertsCard.swift"
        XCTAssertTrue(try code("struct AlertDetailView", in: file).contains(".modifier(SheetLetsAppQuit())"))
        let modifier = try code("struct SheetLetsAppQuit", in: file)
        XCTAssertTrue(modifier.contains("presentationPreventsAppTermination(false)"))
        XCTAssertTrue(modifier.contains("preventsApplicationTerminationWhenModal = false"), "macOS 15.0 to 15.3")
    }

    /// The dropdown is a plain panel: only these let it onto another app's full-screen desktop, and only while it
    /// doesn't activate Skyline, which would switch desktops.
    func testTheDropdownMayOpenOverAnotherAppInFullScreen() throws {
        let panel = try code("final class HotkeyPanel", in: "Sources/Skyline/Integration/QuitAndHotkey.swift")
        XCTAssertTrue(panel.contains("collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]"))
        XCTAssertTrue(panel.contains("styleMask: [.borderless, .nonactivatingPanel]"))
        XCTAssertFalse(panel.contains("NSApp.activate"))
    }

    /// The declaration that starts with `start`, to its closing brace, without comments.
    private func code(_ start: String, in path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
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
