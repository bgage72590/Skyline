import XCTest
@testable import SkylineCore

/// sync.json as every Mac sees it. `writes` counts how often it was written.
final class CloudFile {
    private(set) var data: Data?
    private(set) var writes = 0
    var document: SyncDocument? { data.flatMap(SyncDocument.decode) }

    func write(_ doc: SyncDocument) throws {
        data = try doc.encoded()
        writes += 1
    }
}

/// One Mac doing what `SyncCoordinator` does, without AppKit: note its own changes, merge them with the file,
/// write the file only if its content differs, then apply the result.
final class FakeMac {
    var cities: [WeatherLocation]
    var settings: [String: String]
    var starter: StarterCity?
    private(set) var last: SyncDocument?
    private(set) var deletions: DeletionLog
    private(set) var additions: AdditionLog
    private let defaults: UserDefaults
    /// How far this Mac's clock is ahead of the real time, in seconds.
    var clockAhead: TimeInterval

    init(_ cities: [WeatherLocation], settings: [String: String] = [:], clockAhead: TimeInterval = 0,
         starter: StarterCity? = nil, in test: XCTestCase) {
        self.cities = cities
        self.settings = settings
        self.clockAhead = clockAhead
        self.starter = starter
        let name = "skyline.tests.\(UUID().uuidString)"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defaults = UserDefaults(suiteName: name)!
        deletions = DeletionLog(url: folder.appendingPathComponent("deletions.json"))
        additions = AdditionLog(url: folder.appendingPathComponent("additions.json"))
        test.addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    var names: [String] { cities.map(\.name) }
    private var syncable: [WeatherLocation] { StarterCity.syncable(cities, starter: starter) }

    /// One look at the file. Returns whether this Mac wrote it.
    @discardableResult
    func sync(_ file: CloudFile, at time: Date) throws -> Bool {
        let now = time + clockAhead
        let previous = last ?? .migrating(locations: syncable, settings: settings, now: now)
        let local = SyncDocument.noting(locations: syncable, settings: settings, previous: previous, now: now,
                                        deletions: deletions.entries, additions: additions.entries,
                                        deletionVersions: deletions.seenVersions)
        let remote = file.document
        let merged = remote.map { SyncDocument.merge(local: local, remote: $0, now: now) } ?? local
        let writes = remote.map { !merged.sameContent(as: $0) } ?? true
        if writes { try file.write(merged) }
        // Like the app: the merged document stays in memory; the file isn't read back.
        last = merged
        for l in merged.locations where additions.entries[l.id] != nil { additions.forget(l.id) }
        deletions.forgetOverruled(by: merged)
        settings = merged.settings
        show(merged.locations, now: now)
        return writes
    }

    /// Quit and open again: the synced state and the logs come back from disk, then the launch check runs.
    func relaunch(at time: Date) throws {
        let now = time + clockAhead
        deletions = DeletionLog(url: deletions.url, now: now)
        additions = AdditionLog(url: additions.url, now: now)
        guard let saved = last, let read = SyncDocument.decode(try saved.encoded()) else { return }
        last = read
        let plan = LaunchSync.plan(local: syncable, last: read, deletions: deletions.entries,
                                   deletionVersions: deletions.seenVersions, legacy: [], defaults: defaults, now: now)
        show(plan.cities, now: now)
    }

    func remove(_ city: WeatherLocation, at time: Date) {
        if StarterCity.sharesRemoval(of: city.id, starter: starter) {
            additions.forget(city.id)
            deletions.record(city.id, at: time + clockAhead, seenVersion: last?.version(city.id))
        }
        chose(city)
        cities.removeAll { $0.id == city.id }
    }

    /// Added from search (at the end), or put back by Undo (at `index`).
    func add(_ city: WeatherLocation, at index: Int? = nil, time: Date) {
        deletions.forget(city.id)
        additions.record(city.id, at: time + clockAhead)
        chose(city)
        guard !cities.contains(where: { $0.id == city.id }) else { return }
        cities.insert(city, at: index ?? cities.count)
    }

    /// The user did something with it on purpose.
    func chose(_ city: WeatherLocation) { if starter?.id == city.id { starter = nil } }

    private func show(_ synced: [WeatherLocation], now: Date) {
        let settled = StarterCity.settle(saved: cities, synced: synced, starter: starter, now: now)
        cities = settled.cities
        starter = settled.starter
    }
}

enum SyncCities {
    static func city(_ name: String, _ lat: Double, _ lon: Double) -> WeatherLocation {
        WeatherLocation(name: name, coordinate: Coordinate(latitude: lat, longitude: lon))
    }
    static let newYork = city("New York", 40.7128, -74.0060)
    static let sanFrancisco = city("San Francisco", 37.7749, -122.4194)
    static let sydney = city("Sydney", -33.8678, 151.2073)
    static let boston = city("Boston", 42.3601, -71.0589)
    static let chicago = city("Chicago", 41.8781, -87.6298)
    static let denver = city("Denver", 39.7392, -104.9903)
}

/// A city removed on one Mac and added back on another: it stays, and where it was put.
final class SyncReturningCityTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let ny = SyncCities.newYork, sf = SyncCities.sanFrancisco, syd = SyncCities.sydney, bos = SyncCities.boston
    let order = ["New York", "San Francisco", "Sydney"]

    func names(_ doc: SyncDocument) -> [String] { doc.locations.map(\.name) }

    /// Synced with all three, removed on this Mac (version 2), then added back on another one (version 3).
    func addedBack() -> (shared: SyncDocument, again: SyncDocument) {
        let shared = SyncDocument.noting(locations: [ny, sf, syd], settings: [:], previous: SyncDocument(), now: t0,
                                         deletions: [:])
        let without = SyncDocument.noting(locations: [ny, syd], settings: [:], previous: shared, now: t0 + 20,
                                          deletions: [sf.id: t0 + 20], deletionVersions: [sf.id: 1])
        XCTAssertEqual(names(without), ["New York", "Sydney"])
        let again = SyncDocument.noting(locations: [ny, sf, syd], settings: [:], previous: without, now: t0 + 40,
                                        deletions: [:], additions: [sf.id: t0 + 40])
        XCTAssertEqual(again.version(sf.id), 3)
        return (shared, again)
    }

    /// The bug as reported: at the first Mac's next launch the city vanished, and the sync that followed put it
    /// at the bottom of the list on both.
    func testKeepsItsPlaceThroughARelaunch() throws {
        let file = CloudFile()
        let a = FakeMac([ny, sf, syd], in: self), b = FakeMac([], in: self)
        try a.sync(file, at: t0)
        try b.sync(file, at: t0 + 10)
        XCTAssertEqual(b.names, order)

        a.remove(sf, at: t0 + 20)
        try a.sync(file, at: t0 + 22)
        try b.sync(file, at: t0 + 30)
        XCTAssertEqual(b.names, ["New York", "Sydney"])

        b.add(sf, at: 1, time: t0 + 40)
        try b.sync(file, at: t0 + 42)
        try a.sync(file, at: t0 + 50)
        XCTAssertEqual(a.names, order)

        let writes = file.writes
        try a.relaunch(at: t0 + 60)
        XCTAssertEqual(a.names, order, "there as soon as the app opens")
        try a.sync(file, at: t0 + 61)
        try b.sync(file, at: t0 + 70)
        XCTAssertEqual(a.names, order)
        XCTAssertEqual(b.names, order, "the other Mac's list isn't reordered either")
        XCTAssertEqual(file.writes, writes, "nothing changed, so nothing is written")
    }

    /// Builds up to 300 kept the overruled delete in the log, so it's still there at the first launch after
    /// updating. It has the version that Mac had seen, or none if it's from before versions.
    func testADeleteAlreadyOverruledNoLongerCountsAtLaunch() throws {
        let last = addedBack().again
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "skyline.tests.\(UUID().uuidString)"))
        defaults.set(true, forKey: LaunchSync.recoveryFlagKey)
        func launch(_ versions: [String: Int]) -> [String] {
            LaunchSync.plan(local: [ny, sf, syd], last: last, deletions: [sf.id: t0 + 20], deletionVersions: versions,
                            legacy: [], defaults: defaults, now: t0 + 60).cities.map(\.name)
        }
        XCTAssertEqual(launch([sf.id: 1]), order)
        XCTAssertEqual(launch([:]), order)
        XCTAssertEqual(launch([sf.id: 3]), ["New York", "Sydney"], "removed again after it came back: that one counts")
    }

    func testTheLogForgetsOnlyDeletesThatWereOverruled() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = DeletionLog(url: folder.appendingPathComponent("deletions.json"), now: t0)
        let (shared, again) = addedBack()
        log.record(sf.id, at: t0 + 20, seenVersion: 1)
        log.record(bos.id, at: t0 + 20, seenVersion: 4)
        log.forgetOverruled(by: shared)
        XCTAssertEqual(Set(log.entries.keys), [sf.id, bos.id], "not synced yet, or a city the file doesn't list: both stand")
        log.forgetOverruled(by: again)
        XCTAssertEqual(DeletionLog(url: log.url, now: t0 + 60).entries, [bos.id: t0 + 20], "on disk too")
    }

    /// Put back at the end, the city also counted as a reorder, which every other Mac then followed.
    func testACityPutBackIsNotAReorder() {
        let (shared, again) = addedBack()
        let overruled = SyncDocument.noting(locations: [ny, syd], settings: [:], previous: again, now: t0 + 60,
                                            deletions: [sf.id: t0 + 20], deletionVersions: [sf.id: 1])
        XCTAssertEqual(names(overruled), order)
        XCTAssertNil(overruled.orderStamp)
        XCTAssertTrue(overruled.sameContent(as: again))

        // The same for one this Mac simply lost, with a new city added meanwhile.
        let lost = SyncDocument.noting(locations: [ny, syd, bos], settings: [:], previous: shared, now: t0 + 60, deletions: [:])
        XCTAssertEqual(names(lost), order + ["Boston"])
        XCTAssertNil(lost.orderStamp)
    }

    /// Edit › Undo puts a city back where it was. The other Macs used to add it at the bottom, and from there
    /// it moved to the bottom here too.
    func testUndoPutsItBackInTheSamePlaceOnEveryMac() throws {
        let all = [ny, sf, syd, bos]
        for i in all.indices {
            let file = CloudFile()
            let a = FakeMac(all, in: self), b = FakeMac([], in: self)
            try a.sync(file, at: t0)
            try b.sync(file, at: t0 + 10)
            a.remove(all[i], at: t0 + 20)
            try a.sync(file, at: t0 + 22)
            try b.sync(file, at: t0 + 30)
            XCTAssertEqual(b.names, a.names)
            a.add(all[i], at: i, time: t0 + 40)
            try a.sync(file, at: t0 + 42)
            XCTAssertFalse(try b.sync(file, at: t0 + 50), "nothing to correct in the file")
            XCTAssertFalse(try a.sync(file, at: t0 + 60))
            XCTAssertEqual(b.names, all.map(\.name))
            XCTAssertEqual(a.names, all.map(\.name))
        }
    }

    /// Deleted while the push that added it is still running. The version to log is the one in that push; the
    /// last synced state doesn't know the city yet, and with its version (0) the add looks like a later re-add.
    func testDeletedWhileItsOwnAddIsBeingWritten() {
        let shared = addedBack().shared
        let inFlight = SyncDocument.noting(locations: [ny, sf, syd, bos], settings: [:], previous: shared, now: t0 + 60,
                                           deletions: [:])
        func after(seen: Int) -> [String] {
            names(SyncDocument.rebasing(locations: [ny, sf, syd], settings: [:], snapshot: inFlight, onto: inFlight, now: t0 + 61,
                                        deletions: [bos.id: t0 + 61], deletionVersions: [bos.id: seen]))
        }
        XCTAssertEqual(shared.version(bos.id), 0)
        XCTAssertEqual(after(seen: max(shared.version(bos.id), inFlight.version(bos.id))), order)
        XCTAssertEqual(after(seen: 0), order + ["Boston"], "why SyncCoordinator.recordDeletion looks at the running push")
    }

    func testMergedOrder() {
        func merged(_ base: String, _ other: String) -> String {
            LocationList.mergedOrder(base.map(String.init), with: other.map(String.init)).joined()
        }
        XCTAssertEqual(merged("ac", "abc"), "abc")
        XCTAssertEqual(merged("bc", "abc"), "abc", "first in the list")
        XCTAssertEqual(merged("ab", "abc"), "abc", "last in the list")
        XCTAssertEqual(merged("abx", "aby"), "abxy", "both added one at the end")
        XCTAssertEqual(merged("cab", "abxc"), "cabx", "after everything it follows there")
        XCTAssertEqual(merged("cba", "abc"), "cba", "the first list's order stands")
        XCTAssertEqual(merged("", "abc"), "abc")
        XCTAssertEqual(merged("abc", ""), "abc")
        XCTAssertEqual(merged("aab", "bb"), "ab", "no duplicates")
    }
}

/// Two Macs whose clocks disagree settle on the same cities and settings, then leave the file alone.
final class SyncClockTests: XCTestCase {
    /// Not on a whole second, as in real life. The file keeps whole seconds.
    let t0 = Date(timeIntervalSince1970: 1_800_000_000.7)
    let ny = SyncCities.newYork, sf = SyncCities.sanFrancisco, bos = SyncCities.boston
    let hour: TimeInterval = 3600, day: TimeInterval = 86400

    /// Both Macs look at the file, twice each, without anyone changing anything.
    private func settle(_ a: FakeMac, _ b: FakeMac, _ file: CloudFile, at time: Date) throws {
        for i in 0..<4 { try (i % 2 == 0 ? a : b).sync(file, at: time + Double(i) * 10.3) }
    }

    /// The Macs agree, and looking again writes nothing.
    private func assertSettled(_ a: FakeMac, _ b: FakeMac, _ file: CloudFile, at time: Date, line: UInt = #line) throws {
        XCTAssertEqual(a.settings, b.settings, line: line)
        XCTAssertEqual(a.cities, b.cities, line: line)
        let writes = file.writes
        for i in 0..<6 { try (i % 2 == 0 ? a : b).sync(file, at: time + Double(i) * 10.3) }
        XCTAssertEqual(file.writes, writes, "still rewriting the file", line: line)
    }

    /// Stamps were finer in memory than in the file, so each Mac's own last change always looked newer than
    /// the file, and every check wrote it again.
    func testNobodyKeepsRewritingTheFile() throws {
        let file = CloudFile()
        let a = FakeMac([ny, sf], settings: ["clockStyle": "s:h24"], in: self), b = FakeMac([], in: self)
        try settle(a, b, file, at: t0)
        a.settings["unit.speed"] = "s:mph"
        try a.sync(file, at: t0 + 60.4)
        b.cities.append(bos)
        try b.sync(file, at: t0 + 90.2)
        b.remove(sf, at: t0 + 100.9)
        try settle(a, b, file, at: t0 + 120)
        XCTAssertEqual(a.names, ["New York", "Boston"])
        try assertSettled(a, b, file, at: t0 + 300)
    }

    /// One clock is an hour fast. A change made on the other Mac after seeing that one's is the newer one. It
    /// was stamped a millisecond later, which the file dropped: a tie, and each Mac kept its own setting.
    func testTheLaterChangeWinsWhenAClockIsFast() throws {
        let file = CloudFile()
        let fast = FakeMac([ny], settings: ["clockStyle": "s:system"], clockAhead: hour, in: self), b = FakeMac([], in: self)
        try settle(fast, b, file, at: t0)
        fast.settings["clockStyle"] = "s:h24"
        try settle(fast, b, file, at: t0 + 60)
        XCTAssertEqual(b.settings["clockStyle"], "s:h24")
        b.settings["clockStyle"] = "s:h12"
        try b.sync(file, at: t0 + 120)
        try settle(fast, b, file, at: t0 + 140)
        XCTAssertEqual(fast.settings["clockStyle"], "s:h12")
        XCTAssertEqual(b.settings["clockStyle"], "s:h12")
        try assertSettled(fast, b, file, at: t0 + 300)
    }

    /// After a fast clock, both Macs' next changes get the same stamp: just after that clock's last one. They
    /// can't both win, but both Macs must end up with the same one, for a setting and for a city's details.
    func testChangesWithTheSameStampSettleOnOneCopy() throws {
        for aFirst in [true, false] {
            let file = CloudFile()
            let a = FakeMac([ny], settings: ["clockStyle": "s:system"], clockAhead: hour, in: self), b = FakeMac([], in: self)
            try settle(a, b, file, at: t0)
            let latest = try XCTUnwrap(file.document).latestStamp
            a.clockAhead = 0 // put right, but the stamps stay an hour ahead
            a.settings["clockStyle"] = "s:h24"
            b.settings["clockStyle"] = "s:h12"
            a.cities[0].name = "New York City"
            b.cities[0].region = "New York"
            let (first, second) = aFirst ? (a, b) : (b, a)
            try first.sync(file, at: t0 + 150)
            try second.sync(file, at: t0 + 151)
            XCTAssertEqual(file.document?.settingStamps["clockStyle"], latest + 1, "both changes have this stamp")
            XCTAssertEqual(file.document?.locationStamps[ny.id], latest + 1)
            try settle(a, b, file, at: t0 + 160)
            XCTAssertEqual(b.settings["clockStyle"], "s:h24", "whichever wrote first")
            XCTAssertEqual(a.cities[0].region, "New York", "the copy with more filled in")
            XCTAssertEqual(a.cities[0].name, "New York")
            try assertSettled(a, b, file, at: t0 + 300)
        }
    }

    /// The first change after two Macs meet is a delete, of a city that came from a Mac whose clock is ahead. By
    /// the clock the city is newer than the delete, so it came straight back.
    func testADeleteCountsForACityFromAMacWithAFastClock() throws {
        let file = CloudFile()
        let ahead = FakeMac([ny, sf], clockAhead: hour, in: self), b = FakeMac([], in: self)
        try settle(ahead, b, file, at: t0)
        XCTAssertNil(b.last?.versions, "nothing has a version yet")
        b.remove(sf, at: t0 + 60)
        try b.sync(file, at: t0 + 62)
        XCTAssertEqual(b.names, ["New York"])
        try b.relaunch(at: t0 + 65)
        XCTAssertEqual(b.names, ["New York"])
        try settle(ahead, b, file, at: t0 + 70)
        XCTAssertEqual(ahead.names, ["New York"])
        try assertSettled(ahead, b, file, at: t0 + 200)
    }

    /// Removals are forgotten after 180 days by each Mac's own clock. With one clock a year ahead, that Mac
    /// took them out of the file and the other put them back, at every check.
    func testAClockAYearAheadDoesNotFightOverOldRemovals() throws {
        let file = CloudFile()
        let ahead = FakeMac([ny, sf, bos], clockAhead: 365 * day, in: self), b = FakeMac([], in: self)
        try settle(ahead, b, file, at: t0)
        b.remove(sf, at: t0 + 60)
        try b.sync(file, at: t0 + 62)
        try settle(ahead, b, file, at: t0 + 70)
        XCTAssertEqual(ahead.names, ["New York", "Boston"])

        // The fast clock runs on: by it, the removal is now older than 180 days.
        for later in [100 * day, 170 * day, 190 * day] { try settle(ahead, b, file, at: t0 + later) }
        XCTAssertNil(ahead.last?.removed[sf.id])
        XCTAssertEqual(ahead.names, ["New York", "Boston"])
        try assertSettled(ahead, b, file, at: t0 + 191 * day)
    }

    /// Not counting a removal that only one side lists must not hide a real one.
    func testARealRemovalIsAlwaysWritten() {
        let base = SyncDocument.noting(locations: [ny, sf], settings: [:], previous: SyncDocument(), now: t0, deletions: [:])
        let without = SyncDocument.noting(locations: [ny], settings: [:], previous: base, now: t0 + 60, deletions: [sf.id: t0 + 60])
        XCTAssertFalse(without.sameContent(as: base))
        var forgotten = without
        forgotten.removed = [:]
        forgotten.deletedByUser = [:]
        XCTAssertTrue(without.sameContent(as: forgotten), "one Mac forgot it: not a change")
        XCTAssertTrue(forgotten.sameContent(as: without))
        var moved = without
        moved.removed[sf.id] = t0 + 999
        XCTAssertFalse(without.sameContent(as: moved), "both list it, differently")
        // Files from a build without versions have nothing else to tell the two apart.
        var old = without
        old.versions = nil
        forgotten.versions = nil
        XCTAssertFalse(old.sameContent(as: forgotten))
    }

    func testEveryStampIsWhatTheFileKeeps() throws {
        var doc = SyncDocument.migrating(locations: [ny, sf], settings: ["clockStyle": "s:h24"], now: t0)
        doc = SyncDocument.noting(locations: [sf, ny, bos], settings: ["clockStyle": "s:h12"], previous: doc, now: t0 + 0.2,
                                  deletions: [:])
        doc = SyncDocument.noting(locations: [sf, bos], settings: ["clockStyle": "s:h12"], previous: doc, now: t0 + 0.4,
                                  deletions: [ny.id: t0 + 0.4], deletionVersions: [ny.id: 0])
        let read = try XCTUnwrap(SyncDocument.decode(try doc.encoded()))
        XCTAssertTrue(read.sameContent(as: doc))
        XCTAssertEqual(read.removed, doc.removed)
        XCTAssertEqual(read.deletedByUser, doc.deletedByUser)
        XCTAssertGreaterThan(try XCTUnwrap(doc.orderStamp), try XCTUnwrap(doc.locationStamps[sf.id]),
                             "changes in the same second still come one after the other")
    }

    /// Three Macs, clocks wrong by an hour, a day and a year, two hundred random changes: once they stop, all
    /// show the same list and settings within two rounds, and the file is left alone.
    func testRandomChangesAlwaysSettle() throws {
        struct Random { // the same sequence every run
            var state: UInt64
            mutating func next(_ below: Int) -> Int {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Int((state >> 33) % UInt64(below))
            }
        }
        let known = [ny, sf, bos, SyncCities.sydney, SyncCities.chicago, SyncCities.denver]
        for seed in 1...25 {
            var random = Random(state: UInt64(seed))
            let file = CloudFile()
            let macs = [FakeMac([ny, sf, bos], settings: ["clockStyle": "s:system"], in: self),
                        FakeMac([SyncCities.chicago, ny], settings: ["clockStyle": "s:h12"],
                                clockAhead: seed % 2 == 0 ? hour : 365 * day, in: self),
                        FakeMac([], clockAhead: -day, in: self)]
            var time = t0
            for _ in 0..<200 {
                time += 0.1 + Double(random.next(400)) / 10
                let mac = macs[random.next(3)], city = known[random.next(known.count)]
                switch random.next(8) {
                case 0: mac.remove(city, at: time)
                case 1: mac.add(city, at: random.next(mac.cities.count + 1), time: time)
                case 2:
                    if mac.cities.count > 1 {
                        let moved = mac.cities.remove(at: random.next(mac.cities.count - 1))
                        mac.cities.append(moved)
                    }
                case 3: mac.settings["clockStyle"] = ["s:h12", "s:h24", "s:system"][random.next(3)]
                case 4: mac.settings["unit.speed"] = random.next(2) == 0 ? nil : "s:kmh"
                case 5: if !mac.cities.isEmpty { mac.cities[random.next(mac.cities.count)].region = "Region \(random.next(9))" }
                case 6: try mac.relaunch(at: time)
                default: break
                }
                if random.next(2) == 0 { try mac.sync(file, at: time) }
            }
            for _ in 0..<2 { for mac in macs { time += 5.3; try mac.sync(file, at: time) } }
            let writes = file.writes
            for _ in 0..<2 { for mac in macs { time += 5.3; try mac.sync(file, at: time) } }
            XCTAssertEqual(file.writes, writes, "seed \(seed): still rewriting the file")
            for mac in macs.dropFirst() {
                XCTAssertEqual(mac.cities, macs[0].cities, "seed \(seed)")
                XCTAssertEqual(mac.settings, macs[0].settings, "seed \(seed)")
            }
        }
    }
}
