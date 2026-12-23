import Foundation
import Testing
@testable import SkylineCore

/// Birds, insects and ground clutter come off a nearest-site scan with the mask its frame carries.
struct RadarClutterFilterTests {
    private typealias Point = (latitude: Double, longitude: Double)

    /// Where four mask tiles meet, so that few are needed.
    private static let site: Point = (31.95, -84.375)
    private static let time = Level2Fixture.time("02:30:00")
    /// The bearing is the middle of a bin.
    private static let rain = point(bearing: 45.25, km: 100)
    private static let birds = point(bearing: 200.25, km: 40)
    private static let insects = point(bearing: 315.25, km: 40)

    private static func point(bearing: Double, km: Double) -> Point {
        Level2Geometry.destination(latitude: site.latitude, longitude: site.longitude, azimuthDegrees: bearing, rangeMeters: km * 1_000)
    }

    /// Rain, birds and insects, all at the same strength, which is why strength can't tell them apart.
    private static func scan() -> Level2Sweep {
        var gates = [UInt8](repeating: 0, count: 720 * 200)
        for (bearing, km) in [(45.25, 100), (200.25, 40), (315.25, 40)] {
            gates[Int(bearing * 2) * 200 + km - 2] = 66 + 25 * 2
        }
        return Level2Sweep(site: "KOKX", latitude: site.latitude, longitude: site.longitude, time: time, gateCount: 200,
                           firstGateMeters: 2_000, gateSpacingMeters: 1_000, scale: 2, offset: 66, gates: gates,
                           filled: [UInt8](repeating: 1, count: 720), radialCount: 720, complete: true)
    }

    private static func echo(_ scan: Level2Sweep, _ point: Point) -> Double? {
        scan.reflectivity(latitude: point.latitude, longitude: point.longitude)
    }

    /// The frame as the app has it: the site's tile, its raster, smoothing, the mask, and the snow and hail tag.
    private static func frame(latestMask: Date) -> RadarFrame {
        let site = IEMRidge.frames(site: "OKX", scans: [time], range: .oneHour)
        return RadarPrecipTag.apply(RadarSmoothing.applying(RadarQC.masked(site, latestMask: latestMask), q: 1), on: true)[0]
    }

    /// The mask tiles: an echo at these points, by mask time, and clear sky everywhere else.
    private actor MaskServer {
        private let echoes: [String: [Point]]
        private var broken: String?
        private(set) var asked: [String] = []

        init(_ echoes: [Date: [Point]]) {
            self.echoes = Dictionary(uniqueKeysWithValues: echoes.map { (RadarQC.maskTemplate(at: $0), $1) })
        }

        /// The tile that fails to download, or nil when they all work.
        func setBroken(_ tile: String?) { broken = tile }

        nonisolated var store: RadarQCMaskStore { RadarQCMaskStore { await self.alpha($0.absoluteString) } }

        private func alpha(_ address: String) -> [UInt8]? {
            asked.append(address)
            let parts = address.split(separator: "/")
            guard let x = Int(parts[parts.count - 2]), let y = Int(parts[parts.count - 1].dropLast(4)),
                  broken != "\(x)/\(y)" else { return nil }
            var alpha = [UInt8](repeating: 0, count: 256 * 256)
            let template = address.replacingOccurrences(of: "/6/\(x)/\(y).png", with: "/{z}/{x}/{y}.png")
            for echo in echoes[template] ?? [] {
                let column = Int(Level2Mercator.x(longitude: echo.longitude) / TileMath.worldSize * 64 * 256)
                let row = Int(Level2Mercator.y(latitude: echo.latitude) / TileMath.worldSize * 64 * 256)
                if column / 256 == x, row / 256 == y { alpha[row % 256 * 256 + column % 256] = 255 }
            }
            return alpha.contains { $0 > 0 } ? alpha : []
        }
    }

    @Test func aFramesMaskAddressKeepsItsPlaceholders() {
        #expect(RadarQC.maskTemplate(in: Self.frame(latestMask: Self.time).urlTemplate)
            == "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/mrms::lcref-202612160230/{z}/{x}/{y}.png")
        #expect(RadarQC.maskTemplate(in: IEMRidge.tileTemplate(site: "OKX", time: Self.time)) == nil)
    }

    @Test func aScanLosesItsBirdsAndKeepsItsRain() async {
        let server = MaskServer([Self.time: [Self.rain]])
        let clean = await Level2QC.filtered(Self.scan(), for: Self.frame(latestMask: Self.time), store: server.store)
        #expect(Self.echo(clean, Self.rain) == 25)
        #expect(Self.echo(clean, Self.birds) == nil)
        #expect(Self.echo(clean, Self.insects) == nil)
        #expect(clean.received == nil, "nothing better is coming")
        // Every address has numbers where the template has placeholders: 4 tiles and their neighbours.
        let asked = await server.asked
        var expected: Set<String> = []
        for x in 15...18 {
            for y in 24...27 {
                expected.insert("https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0/mrms::lcref-202612160230/6/\(x)/\(y).png")
            }
        }
        #expect(Set(asked) == expected)
    }

    /// Gates under a mask that didn't arrive stay, since they may be rain, and are looked at again next time.
    @Test func aMaskTileThatFailsIsTriedAgain() async {
        let server = MaskServer([Self.time: [Self.rain]])
        let store = server.store, frame = Self.frame(latestMask: Self.time)
        await server.setBroken("15/24") // only the insects' tile needs this one
        let first = await Level2QC.filtered(Self.scan(), for: frame, store: store)
        #expect(Self.echo(first, Self.insects) == 25)
        #expect(Self.echo(first, Self.birds) == nil)
        #expect(first.mask == nil)
        await server.setBroken(nil)
        let second = await Level2QC.filtered(first, for: frame, store: store)
        #expect(Self.echo(second, Self.insects) == nil)
        #expect(Self.echo(second, Self.rain) == 25)
        #expect(second.mask != nil && second.received == nil)
    }

    /// The newest frame borrows an older mask until NOAA publishes its own. That one can't know a new storm.
    @Test func aStormTheBorrowedMaskMissedComesBack() async {
        let before = Self.time.addingTimeInterval(-360)
        let server = MaskServer([before: [], Self.time: [Self.rain]])
        let borrowed = await Level2QC.filtered(Self.scan(), for: Self.frame(latestMask: before), store: server.store)
        #expect(Self.echo(borrowed, Self.rain) == nil)
        let own = await Level2QC.filtered(borrowed, for: Self.frame(latestMask: Self.time), store: server.store)
        #expect(Self.echo(own, Self.rain) == 25)
        #expect(Self.echo(own, Self.birds) == nil)
        #expect(own.received == nil)
    }

    @Test func aCleanedScanIsNotCleanedAgain() async {
        let server = MaskServer([Self.time: [Self.rain]])
        let frame = Self.frame(latestMask: Self.time)
        let clean = await Level2QC.filtered(Self.scan(), for: frame, store: server.store)
        let idle = MaskServer([:])
        let again = await Level2QC.filtered(clean, for: frame, store: idle.store)
        #expect(again.gates == clean.gates)
        let asked = await idle.asked
        #expect(asked.isEmpty)
        // Masks come every 2 minutes, so an odd minute's own mask is the one before it.
        let odd = Self.time.addingTimeInterval(60)
        #expect(RadarQC.isOwnMask(RadarQC.maskTemplate(at: Self.time), at: odd))
        #expect(!RadarQC.isOwnMask(RadarQC.maskTemplate(at: Self.time.addingTimeInterval(-120)), at: odd))
    }
}

/// Which radar a place gets, going between US cities and cities abroad.
struct RadarSourceTests {
    private static let fairfield = Coordinate(latitude: 41.1408, longitude: -73.2613)
    private static let miami = Coordinate(latitude: 25.7617, longitude: -80.1918)
    private static let paris = Coordinate(latitude: 48.8566, longitude: 2.3522)

    private func radar(_ place: Coordinate, after last: RadarSelection? = nil, saved: RadarProvider? = nil,
                       site: RadarSiteChoice = .auto) -> RadarSelection {
        RadarSelection.resolved(saved: RadarProvider(stored: saved?.rawValue), site: site, layer: last?.layer ?? .reflectivity,
                                coordinate: place, inCONUS: place.isInCONUS)
    }

    /// Leaving a US city used to change the site and stop there: NEXRAD with no site, an empty US map.
    @Test(arguments: [RadarSiteChoice.auto, .composite, .site("OKX")])
    func aCityAbroadGetsTheWorldwideRadar(site: RadarSiteChoice) {
        let home = radar(Self.fairfield, site: site)
        #expect(home.provider == .nexrad)
        let abroad = radar(Self.paris, after: home, site: site)
        #expect(abroad == RadarSelection(provider: .rainViewer, station: nil, layer: .reflectivity))
        #expect(abroad.needsNewFrames(after: home))
    }

    /// With nothing saved, "the source showing now" was taken for the user's pick: RainViewer, after Paris.
    @Test func aUSCityGetsNexradBack() {
        let home = radar(Self.fairfield)
        let abroad = radar(Self.paris, after: home)
        let back = radar(Self.fairfield, after: abroad)
        #expect(back == home)
        #expect(back.provider == .nexrad && back.station?.icao == "KOKX")
        #expect(back.needsNewFrames(after: abroad))
        #expect(RadarProvider(stored: nil) == .nexrad)
        #expect(RadarProvider(stored: "unknown") == .nexrad)
    }

    @Test func aSavedPickIsKeptForUSCities() {
        #expect(radar(Self.fairfield, saved: .rainViewer).provider == .rainViewer)
        #expect(radar(Self.paris, saved: .nexrad).provider == .rainViewer)
        #expect(radar(Self.fairfield, saved: .nexrad).provider == .nexrad)
        // Switching back to RainViewer in Paris only undoes an empty map. It isn't a choice about home.
        #expect(!RadarProvider.remembersPick(inCONUS: false))
        #expect(RadarProvider.remembersPick(inCONUS: true))
    }

    @Test func rainfallTotalsStayInTheUS() {
        var home = radar(Self.fairfield)
        home.layer = .rain24h
        #expect(radar(Self.miami, after: home).layer == .rain24h)
        #expect(radar(Self.paris, after: home).layer == .reflectivity)
    }

    @Test func framesAreReplacedOnlyWhenTheyAreWrong() {
        let home = radar(Self.fairfield)
        #expect(!home.needsNewFrames(after: home))
        #expect(radar(Self.miami, after: home).needsNewFrames(after: home), "another site")
        // These cover both cities.
        let worldwide = radar(Self.fairfield, saved: .rainViewer)
        #expect(!radar(Self.miami, after: worldwide, saved: .rainViewer).needsNewFrames(after: worldwide))
        let national = radar(Self.fairfield, site: .composite)
        #expect(!radar(Self.miami, after: national, site: .composite).needsNewFrames(after: national))
        var totals = home
        totals.layer = .rain1h
        #expect(!radar(Self.miami, after: totals).needsNewFrames(after: totals))
        #expect(home.needsNewFrames(after: totals))
    }
}

/// Rain on screen belongs to the time under it.
struct RadarOldPictureTests {
    private static let frames = [("02:20:00", false), ("02:25:00", false), ("03:00:00", true), ("04:00:00", true)].map {
        RadarFrame(time: Level2Fixture.time($0.0), urlTemplate: $0.0, isForecast: $0.1)
    }

    @Test func aFrameWithNothingToDrawClearsTheLastOne() {
        #expect(!RadarPolicy.keepsScan(tiles: 0, scanShown: true, sameFrame: false))
        #expect(!RadarPolicy.keepsScan(tiles: 4, scanShown: true, sameFrame: false))
        // The frame's own scan stays: its tiles were dropped when the scan took over.
        #expect(RadarPolicy.keepsScan(tiles: 0, scanShown: true, sameFrame: true))
        #expect(!RadarPolicy.keepsScan(tiles: 0, scanShown: false, sameFrame: true))
    }

    @Test func aDryRefreshReplacesOldRain() {
        #expect(RadarPolicy.hasDrawable(tiles: 0, grid: false, knownEmpty: true))
        // Nothing arrived, which says nothing about the weather.
        #expect(!RadarPolicy.hasDrawable(tiles: 0, grid: false, knownEmpty: false))
    }

    /// What the radar saw at 02:25 isn't a forecast for 03:00.
    @Test func aForecastFrameNeverGetsAScan() {
        #expect(RadarPolicy.scanOrder(Self.frames, shown: 0) == [0, 1])
        #expect(RadarPolicy.scanOrder(Self.frames, shown: 1) == [1, 0])
        #expect(RadarPolicy.scanOrder(Self.frames, shown: 2) == [0, 1])
        #expect(RadarPolicy.scanOrder([], shown: 0) == [])
    }

    /// The label shows the new time once the map reports ready. The clock rounds what it is told to 0.02.
    @Test func theNewTimeWaitsForItsPicture() {
        var gate = ChangeGate(step: 0.02)
        let waiting = gate.filter(RadarPolicy.reportedProgress(1, oldPictureUp: true)) ?? 1
        #expect(waiting < RadarPolicy.readyProgress)
        let shown = gate.filter(RadarPolicy.reportedProgress(1, oldPictureUp: false)) ?? 0
        #expect(shown >= RadarPolicy.readyProgress)
        #expect(RadarPolicy.reportedProgress(0.4, oldPictureUp: true) == 0.4)
    }
}
