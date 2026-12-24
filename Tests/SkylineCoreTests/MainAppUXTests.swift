import XCTest
@testable import SkylineCore

final class MainAppUXTests: XCTestCase {

    // MARK: 2.2 Notification actions

    func testNotificationActionCategoriesAndDestinations() {
        XCTAssertEqual(NotificationAction.category(for: .alert), .alert)
        XCTAssertEqual(NotificationAction.category(for: .rainStart), .rain)
        XCTAssertEqual(NotificationAction.category(for: .rainStop), .rain)
        XCTAssertEqual(NotificationAction.category(for: .rainOvernight), .rain)
        XCTAssertNil(NotificationAction.category(for: .briefing))

        XCTAssertEqual(NotificationAction.Category.alert.actions, [.showOnMap, .fullAlert])
        XCTAssertEqual(NotificationAction.Category.rain.actions, [.openRadar])

        XCTAssertEqual(
            NotificationAction.destination(actionID: NotificationAction.showOnMap.rawValue, alertID: "a1"),
            .alertOnMap("a1")
        )
        XCTAssertEqual(
            NotificationAction.destination(actionID: NotificationAction.showOnMap.rawValue, alertID: nil),
            .radar
        )
        XCTAssertEqual(
            NotificationAction.destination(actionID: NotificationAction.fullAlert.rawValue, alertID: "a1"),
            .alertDetail("a1")
        )
        XCTAssertEqual(
            NotificationAction.destination(actionID: NotificationAction.openRadar.rawValue, alertID: nil),
            .radar
        )
        XCTAssertEqual(
            NotificationAction.destination(actionID: nil, alertID: "a1"),
            .alertDetail("a1")
        )
        XCTAssertEqual(
            NotificationAction.destination(actionID: nil, alertID: nil),
            .forecast
        )
    }

    // MARK: 2.4 & 2.14 NotifyCities and AlertCount

    func testNotifyCitiesLabelAndSummary() {
        let myLoc = WeatherLocation(
            id: WeatherLocation.currentLocationID,
            name: "New York",
            region: "NY",
            country: "United States",
            coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
            timeZoneIdentifier: "America/New_York",
            isCurrentLocation: true
        )
        let myLocBlank = WeatherLocation(
            id: WeatherLocation.currentLocationID,
            name: "My Location",
            region: "",
            country: "",
            coordinate: Coordinate(latitude: 40.71, longitude: -74.01),
            timeZoneIdentifier: "America/New_York",
            isCurrentLocation: true
        )
        let boston = WeatherLocation(
            id: "bos",
            name: "Boston",
            region: "MA",
            country: "United States",
            coordinate: Coordinate(latitude: 42.36, longitude: -71.06),
            timeZoneIdentifier: "America/New_York"
        )
        let chicago = WeatherLocation(
            id: "chi",
            name: "Chicago",
            region: "IL",
            country: "United States",
            coordinate: Coordinate(latitude: 41.88, longitude: -87.63),
            timeZoneIdentifier: "America/Chicago"
        )

        XCTAssertEqual(NotifyCities.label(myLoc), "My Location · New York")
        XCTAssertEqual(NotifyCities.label(myLocBlank), "My Location")
        XCTAssertEqual(NotifyCities.label(boston), "Boston")

        let all = [myLoc, boston, chicago]
        XCTAssertEqual(NotifyCities.summary(all, notifying: []), "No cities")
        XCTAssertEqual(NotifyCities.summary(all, notifying: [myLoc.id]), "My Location · New York")
        XCTAssertEqual(NotifyCities.summary(all, notifying: [myLoc.id, boston.id]), "2 of 3 cities")
        XCTAssertEqual(NotifyCities.summary(all, notifying: [myLoc.id, boston.id, chicago.id]), "All 3 cities")
    }

    func testAlertCountMore() {
        XCTAssertNil(AlertCount.more(0))
        XCTAssertNil(AlertCount.more(1))
        XCTAssertEqual(AlertCount.more(2), "+1 more")
        XCTAssertEqual(AlertCount.more(4), "+3 more")
    }

    // MARK: 2.10, 2.11, 2.14 WindowKey

    func testWindowKeySpaceArrowsZoomAndSearch() {
        let radarCtx = WindowKey.Context(hasSelection: true, radarOnScreen: true, radarFrames: 10)
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.space), in: radarCtx),
            .toggleRadarPlay
        )
        XCTAssertNil(
            WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.space, isRepeat: true), in: radarCtx)
        )
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.leftArrow), in: radarCtx),
            .stepRadar(-1)
        )
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.rightArrow), in: radarCtx),
            .stepRadar(1)
        )

        // Text field or chart focus blocks radar arrows
        let editingCtx = WindowKey.Context(hasSelection: true, isEditingText: true, radarOnScreen: true, radarFrames: 10)
        XCTAssertNil(WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.leftArrow), in: editingCtx))
        XCTAssertNil(WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.space), in: editingCtx))

        let chartCtx = WindowKey.Context(hasSelection: true, chartHasFocus: true, radarOnScreen: true, radarFrames: 10)
        XCTAssertNil(WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.rightArrow), in: chartCtx))

        // Zoom shortcuts when radar is on screen
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: 24, characters: "=", command: true), in: radarCtx),
            .zoomRadar(WindowKey.zoomInFactor)
        )
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: 24, characters: "+", command: true, shift: true), in: radarCtx),
            .zoomRadar(WindowKey.zoomInFactor)
        )
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: 27, characters: "-", command: true), in: radarCtx),
            .zoomRadar(WindowKey.zoomOutFactor)
        )
        let noRadarCtx = WindowKey.Context(hasSelection: true, radarOnScreen: false, radarFrames: 10)
        XCTAssertNil(WindowKey.action(for: WindowKey.Press(keyCode: 24, characters: "+", command: true), in: noRadarCtx))

        // Search ↑/↓ only when editing search with results
        let searchCtx = WindowKey.Context(isEditingText: true, isEditingSearch: true, searchResults: 3)
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.downArrow), in: searchCtx),
            .moveSearchHighlight(1)
        )
        XCTAssertEqual(
            WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.upArrow), in: searchCtx),
            .moveSearchHighlight(-1)
        )
        let otherTextCtx = WindowKey.Context(isEditingText: true, isEditingSearch: false, searchResults: 3)
        XCTAssertNil(WindowKey.action(for: WindowKey.Press(keyCode: WindowKey.Code.downArrow), in: otherTextCtx))
    }

    // MARK: 2.13 Refresh all targets & help tooltip

    func testRefreshAllTargetsAndHelp() {
        let a = WeatherLocation(id: "a", name: "A", region: "", country: "US",
                                coordinate: Coordinate(latitude: 40, longitude: -73), timeZoneIdentifier: "America/New_York")
        let b = WeatherLocation(id: "b", name: "B", region: "", country: "US",
                                coordinate: Coordinate(latitude: 41, longitude: -74), timeZoneIdentifier: "America/New_York")
        let c = WeatherLocation(id: "c", name: "C", region: "", country: "US",
                                coordinate: Coordinate(latitude: 42, longitude: -71), timeZoneIdentifier: "America/New_York")

        let all = RefreshPlanner.refreshAllTargets(selected: c, menuBar: a, all: [a, b, c])
        XCTAssertEqual(all.map(\.id), ["c", "a", "b"])
        XCTAssertTrue(RefreshPlanner.refreshHelp(selected: a, menuBar: a).contains("⌥-click to refresh all"))
        XCTAssertTrue(RefreshPlanner.refreshHelp(selected: b, menuBar: a).contains("and the menu-bar city"))
    }

    // MARK: 2.14 Search highlight movement & pick

    func testSearchSubmitHighlightMovementAndPick() {
        XCTAssertNil(SearchSubmit.moved(nil, by: 1, count: 0))
        XCTAssertEqual(SearchSubmit.moved(nil, by: 1, count: 3), 0)
        XCTAssertEqual(SearchSubmit.moved(nil, by: -1, count: 3), 2)
        XCTAssertEqual(SearchSubmit.moved(0, by: -1, count: 3), 0)
        XCTAssertEqual(SearchSubmit.moved(0, by: 1, count: 3), 1)
        XCTAssertEqual(SearchSubmit.moved(2, by: 1, count: 3), 2)

        let r0 = PlaceSearchResult(id: 1, name: "Portland", admin1: "OR", country: "United States",
                                   countryCode: "US", coordinate: Coordinate(latitude: 45.52, longitude: -122.68),
                                   timeZoneIdentifier: "America/Los_Angeles", population: 650_000)
        let r1 = PlaceSearchResult(id: 2, name: "Portland", admin1: "ME", country: "United States",
                                   countryCode: "US", coordinate: Coordinate(latitude: 43.66, longitude: -70.26),
                                   timeZoneIdentifier: "America/New_York", population: 68_000)

        let picked = SearchSubmit.pick(results: [r0, r1], highlighted: 1, resultsQuery: "portland", currentText: "Portland")
        XCTAssertEqual(picked?.id, 2)
        let fallback = SearchSubmit.pick(results: [r0, r1], highlighted: nil, resultsQuery: "portland", currentText: "Portland")
        XCTAssertEqual(fallback?.id, 1)
    }
}
