import XCTest
@testable import SkylineCore

/// The New York a new Mac starts with stays on that Mac: setting one up doesn't change the others.
final class StarterCityTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let ny = SyncCities.newYork, bos = SyncCities.boston, chi = SyncCities.chicago
    let day: TimeInterval = 86400

    private func newMac(at time: Date) -> FakeMac {
        FakeMac([ny], starter: StarterCity(id: ny.id, since: time), in: self)
    }

    /// A Mac with Boston and Chicago that has synced.
    private func usedMac(_ file: CloudFile) throws -> FakeMac {
        let mac = FakeMac([bos, chi], in: self)
        try mac.sync(file, at: t0)
        return mac
    }

    func testANewMacShowsTheSyncedCitiesAndAddsNothing() throws {
        let file = CloudFile()
        let old = try usedMac(file), new = newMac(at: t0 + 100)
        let writes = file.writes
        try new.sync(file, at: t0 + 110)
        XCTAssertEqual(file.writes, writes, "the new Mac had nothing to add")
        XCTAssertEqual(new.names, ["Boston", "Chicago"], "the user's cities take the starter's place")
        XCTAssertNil(new.starter)
        try old.sync(file, at: t0 + 120)
        XCTAssertEqual(old.names, ["Boston", "Chicago"])
    }

    /// iCloud Drive can still be catching up on a new Mac, so it sees no file and writes its own. iCloud then
    /// keeps both, and the app merges them.
    func testNewYorkIsNotSentBeforeTheRealFileArrives() throws {
        let real = CloudFile(), early = CloudFile()
        _ = try usedMac(real)
        let new = newMac(at: t0 + 100)
        try new.sync(early, at: t0 + 110)
        XCTAssertEqual(early.document?.locations, [])
        XCTAssertEqual(new.names, ["New York"], "and the new Mac isn't left with an empty list")
        XCTAssertNotNil(new.starter)

        let merged = SyncDocument.merge(local: try XCTUnwrap(early.document), remote: try XCTUnwrap(real.document), now: t0 + 200)
        XCTAssertEqual(merged.locations.map(\.name), ["Boston", "Chicago"])
        try new.sync(real, at: t0 + 210)
        XCTAssertEqual(new.names, ["Boston", "Chicago"])
        XCTAssertEqual(real.document?.locations.map(\.name), ["Boston", "Chicago"])
    }

    /// The user's only Mac: New York stays where it was as they add cities, and across launches.
    func testItStaysInPlaceOnTheFirstMac() throws {
        let file = CloudFile()
        let mac = newMac(at: t0)
        try mac.sync(file, at: t0 + 5)
        mac.add(bos, time: t0 + 60)
        try mac.sync(file, at: t0 + 62)
        XCTAssertEqual(mac.names, ["New York", "Boston"])
        XCTAssertEqual(file.document?.locations.map(\.name), ["Boston"])
        try mac.relaunch(at: t0 + 100)
        XCTAssertEqual(mac.names, ["New York", "Boston"])
        XCTAssertFalse(try mac.sync(file, at: t0 + 101))
        // A city from another Mac arrives, and New York isn't lost.
        let other = FakeMac([], in: self)
        try other.sync(file, at: t0 + 110)
        other.add(chi, time: t0 + 120)
        try other.sync(file, at: t0 + 122)
        try mac.sync(file, at: t0 + 130)
        XCTAssertEqual(mac.names, ["New York", "Boston", "Chicago"])
        XCTAssertEqual(other.names, ["Boston", "Chicago"])
    }

    /// Chosen by the user (search, a menu bar pin, notifications, Undo after removing it): synced like the rest.
    func testChoosingItMakesItAnOrdinaryCity() throws {
        let file = CloudFile()
        let old = try usedMac(file), new = newMac(at: t0 + 100)
        new.add(ny, time: t0 + 105) // picked in search before the first sync
        XCTAssertNil(new.starter)
        try new.sync(file, at: t0 + 110)
        try old.sync(file, at: t0 + 120)
        XCTAssertEqual(Set(old.names), ["New York", "Boston", "Chicago"])
        XCTAssertEqual(old.names, new.names)
    }

    /// Another Mac really has New York: here it's that city, so removing it here removes it there.
    func testAnotherMacHasIt() throws {
        let file = CloudFile()
        let old = FakeMac([bos, ny], in: self)
        try old.sync(file, at: t0)
        let new = newMac(at: t0 + 100)
        try new.sync(file, at: t0 + 110)
        XCTAssertEqual(new.names, ["Boston", "New York"])
        XCTAssertNil(new.starter)
        new.remove(ny, at: t0 + 200)
        try new.sync(file, at: t0 + 202)
        try old.sync(file, at: t0 + 210)
        XCTAssertEqual(old.names, ["Boston"])
    }

    /// Found by search on another Mac, New York has slightly different coordinates and another id. One is enough.
    func testTheSamePlaceUnderAnotherIDIsNotShownTwice() {
        let searched = SyncCities.city("New York", 40.71427, -74.00597)
        XCTAssertNotEqual(searched.id, ny.id)
        let starter = StarterCity(id: ny.id, since: t0)
        let settled = StarterCity.settle(saved: [ny, bos], synced: [bos, searched], starter: starter, now: t0 + 60)
        XCTAssertEqual(settled.cities, [bos, searched])
        XCTAssertNil(settled.starter)
    }

    func testRemovingItSendsNothing() throws {
        let file = CloudFile()
        _ = try usedMac(file)
        let new = newMac(at: t0 + 100)
        new.remove(ny, at: t0 + 101)
        XCTAssertFalse(try new.sync(file, at: t0 + 110))
        XCTAssertEqual(new.names, ["Boston", "Chicago"])
        XCTAssertEqual(file.document?.removed, [:])
    }

    /// Removed while iCloud Drive was still catching up: the New York on the user's other Macs is a city they
    /// chose, not the one they just removed here.
    func testRemovingItBeforeTheRealFileArrivesKeepsTheOneOtherMacsHave() throws {
        let real = CloudFile(), early = CloudFile()
        let old = FakeMac([bos, ny], in: self)
        try old.sync(real, at: t0)
        let new = newMac(at: t0 + 100)
        try new.sync(early, at: t0 + 101)
        new.remove(ny, at: t0 + 105)
        XCTAssertEqual(new.names, [])
        for time in [110.0, 120] { try new.sync(real, at: t0 + time) }
        try old.sync(real, at: t0 + 130)
        XCTAssertEqual(old.names, ["Boston", "New York"])
        XCTAssertEqual(new.names, ["Boston", "New York"])
        // Now it's one of their cities here too, and removing it means everywhere.
        new.remove(ny, at: t0 + 200)
        try new.sync(real, at: t0 + 202)
        try old.sync(real, at: t0 + 210)
        XCTAssertEqual(old.names, ["Boston"])
    }

    /// Someone who has only ever looked at New York on this Mac doesn't lose it months later because they add a
    /// city on another one.
    func testItOnlyMakesWayInTheFirstWeek() {
        let starter = StarterCity(id: ny.id, since: t0)
        func settled(after days: Double, saved: [WeatherLocation], synced: [WeatherLocation]) -> [String] {
            StarterCity.settle(saved: saved, synced: synced, starter: starter, now: t0 + days * day).cities.map(\.name)
        }
        XCTAssertEqual(settled(after: 6, saved: [ny], synced: [bos]), ["Boston"])
        XCTAssertEqual(settled(after: 8, saved: [ny], synced: [bos]), ["New York", "Boston"])
        XCTAssertEqual(settled(after: 1, saved: [ny], synced: []), ["New York"], "never an empty list")
        XCTAssertEqual(settled(after: 1, saved: [ny, chi], synced: []), ["New York"], "Chicago was removed on another Mac")
    }

    /// Macs set up by an older build have no mark. Their New York is synced already and stays that way.
    func testWithoutTheMarkNothingChanges() throws {
        let file = CloudFile()
        let mac = FakeMac([ny, bos], in: self)
        try mac.sync(file, at: t0)
        XCTAssertEqual(file.document?.locations.map(\.name), ["New York", "Boston"])
        XCTAssertEqual(StarterCity.syncable([ny, bos], starter: nil), [ny, bos])
    }

    func testItKeepsItsPlaceAmongTheSyncedCities() {
        let starter = StarterCity(id: ny.id, since: t0)
        func settled(_ saved: [WeatherLocation], _ synced: [WeatherLocation]) -> [String] {
            StarterCity.settle(saved: saved, synced: synced, starter: starter, now: t0 + 60).cities.map(\.name)
        }
        XCTAssertEqual(settled([ny, bos, chi], [chi, bos]), ["New York", "Chicago", "Boston"], "reordered on another Mac")
        XCTAssertEqual(settled([bos, ny, chi], [bos, chi]), ["Boston", "New York", "Chicago"])
        XCTAssertEqual(settled([bos, chi, ny], [bos, chi]), ["Boston", "Chicago", "New York"])
        XCTAssertEqual(settled([bos, ny, chi], [chi]), ["New York", "Chicago"], "the city above it was removed elsewhere")
    }

    func testTheMarkIsPerMac() throws {
        XCTAssertFalse(SyncDocument.syncedSettingKeys.contains(StarterCity.defaultsKey))
        let starter = StarterCity(id: ny.id, since: t0)
        XCTAssertEqual(try JSONDecoder().decode(StarterCity.self, from: JSONEncoder().encode(starter)), starter)
    }
}
