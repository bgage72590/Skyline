import Foundation
import Testing
@testable import SkylineCore

struct PrecipTypeTagTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var scans: [Date] { (0..<12).map { t0.addingTimeInterval(Double($0) * 300) } }
    private var siteFrames: [RadarFrame] { IEMRidge.frames(site: "OKX", scans: scans, range: .oneHour) }

    @Test func slotFloorsToAnEvenMinute() {
        let later = PrecipSynthetic.utc(2026, 11, 28, 18, 45, 30)
        let earlier = PrecipSynthetic.utc(2026, 11, 28, 18, 41, 0)
        #expect(RadarPrecipTag.slotString(RadarPrecipTag.slotDate(later)) == "202611281844")
        #expect(RadarPrecipTag.slotString(RadarPrecipTag.slotDate(earlier)) == "202611281840")
        #expect(RadarPrecipTag.date(fromSlot: "202611281844") == PrecipSynthetic.utc(2026, 11, 28, 18, 44))
        #expect(RadarPrecipTag.date(fromSlot: "202611281845") == nil)
        #expect(RadarPrecipTag.date(fromSlot: "nope") == nil)
    }

    @Test func applyIsIdempotentAndRoundTrips() {
        let on = RadarPrecipTag.apply(siteFrames, on: true)
        #expect(on.map(\.urlTemplate) == RadarPrecipTag.apply(on, on: true).map(\.urlTemplate))
        #expect(on.allSatisfy { $0.urlTemplate.contains("#raw=") && $0.urlTemplate.contains("&pt=") })
        #expect(on.allSatisfy { $0.urlTemplate.split(separator: "&").last?.hasPrefix("pt=") == true })
        let off = RadarPrecipTag.apply(on, on: false)
        #expect(off.map(\.urlTemplate) == siteFrames.map(\.urlTemplate))
        #expect(RadarPrecipTag.apply(off, on: true).map(\.urlTemplate) == on.map(\.urlTemplate))
        let composite = IEMNexrad.frames(latest: t0, range: .oneHour)
        let tagged = RadarPrecipTag.apply(composite, on: true)
        #expect(tagged.allSatisfy { !$0.isForecast && $0.urlTemplate.contains("pt=") })
        #expect(RadarPrecipTag.apply(tagged, on: false).map(\.urlTemplate) == composite.map(\.urlTemplate))
    }

    @Test func retagKeepsPtLast() {
        let tagged = RadarPrecipTag.apply(siteFrames, on: true)
        let retagged = RadarSmoothing.retag(tagged, q: 0.4)
        #expect(retagged.allSatisfy { template in
            guard let hash = template.urlTemplate.firstIndex(of: "#") else { return false }
            let parts = template.urlTemplate[template.urlTemplate.index(after: hash)...].split(separator: "&").map(String.init)
            return parts.first?.hasPrefix("raw=") == true && parts.last?.hasPrefix("pt=") == true && parts.contains { $0.hasPrefix("sm=") }
        })
    }

    @Test func sourcesOutsideTheProductAreNeverTagged() throws {
        let initTime = try #require(ISO8601DateFormatter().date(from: "2026-10-11T23:00:00Z"))
        let hrrr = IEMHRRR.frames(initTime: initTime, after: t0)
        let hour = try #require(IEMMRMS.frame(.rain1h, now: t0))
        let rainviewer = RadarFrame(time: t0, urlTemplate: "https://tilecache.rainviewer.com/v2/radar/1/256/{z}/{x}/{y}/2/1_1.png", isForecast: false)
        let alaska = try #require(NexradStation.all.first { $0.state.trimmingCharacters(in: .whitespaces) == "AK" })
        let ak = IEMRidge.frames(site: alaska.id, scans: scans, range: .oneHour)
        let akq = IEMRidge.frames(site: "AKQ", scans: scans, range: .oneHour)
        let tagged = RadarPrecipTag.apply(hrrr + [hour, rainviewer] + ak + akq, on: true)
        #expect(tagged.prefix(hrrr.count + 2 + ak.count).allSatisfy { !$0.urlTemplate.contains("pt=") })
        #expect(tagged.suffix(akq.count).allSatisfy { $0.urlTemplate.contains("pt=") })
    }

    @Test func indexUpdateTagsAfterThePrefixCheck() throws {
        let smooth = siteFrames
        let pending = RadarSmoothing.retag(IEMRidge.newestBlocky(smooth, site: "OKX"), q: 0.4)
        for on in [false, true] {
            let current = RadarPrecipTag.apply(pending, on: on)
            let update = RadarPrecipTag.framesAfterIndexUpdate(current: current, fetched: smooth, on: on, q: 0.4,
                                                               index: current.count - 1, isPlaying: true)
            guard case .upgrade(let frames) = update else {
                Issue.record("unmasked blocky to smooth stays an upgrade (on=\(on))")
                continue
            }
            #expect(frames.allSatisfy { $0.urlTemplate.contains("pt=") == on })
        }
        let last = try #require(scans.last)
        let pendingMasked = RadarQC.masked(IEMRidge.newestBlocky(smooth, site: "OKX"), latestMask: last)
        let smoothMasked = RadarQC.masked(smooth, latestMask: last)
        for on in [false, true] {
            let update = RadarPrecipTag.framesAfterIndexUpdate(current: RadarPrecipTag.apply(pendingMasked, on: on),
                                                               fetched: smoothMasked, on: on, q: 0.4, index: 1, isPlaying: true)
            guard case .reset(let frames, _) = update else {
                Issue.record("masked blocky to smooth resets (on=\(on))")
                continue
            }
            #expect(frames.allSatisfy { $0.urlTemplate.contains("pt=") == on })
        }
        let current = RadarPrecipTag.apply(RadarSmoothing.retag(smooth, q: 0.6), on: true)
        let same = RadarPrecipTag.framesAfterIndexUpdate(current: current, fetched: RadarSmoothing.retag(smooth, q: 0.4),
                                                         on: true, q: 0.6, index: 2, isPlaying: true)
        #expect(same == .unchanged)
    }

    @Test func copyDoesNotClaimMixOrIce() {
        let lines = [RadarPrecipTag.toggleTitle, RadarPrecipTag.toggleHelp, RadarPrecipTag.legendCaption,
                     RadarPrecipTag.caveat, RadarPrecipTag.snowLabel, RadarPrecipTag.hailLabel]
        for line in lines {
            #expect(!line.lowercased().contains("mix"))
            #expect(line.range(of: "\\bice\\b", options: [.regularExpression, .caseInsensitive]) == nil)
        }
        #expect(RadarPrecipTag.toggleHelp.contains("sleet"))
        #expect(RadarPrecipTag.caveat.contains("sleet"))
        #expect(!RadarPrecipTag.toggleTitle.lowercased().contains("sleet"))
        #expect(RadarPrecipTag.legendSnow.count == 5)
        #expect(RadarPrecipTag.legendHail == PrecipTypeRecolor.hailTable[14])
        #expect(RadarPrecipTag.isEnabled(stored: nil, forcedOff: false))
        #expect(RadarPrecipTag.isEnabled(stored: false, forcedOff: false) == false)
        #expect(RadarPrecipTag.isEnabled(stored: true, forcedOff: true) == false)
        #expect(RadarPrecipTag.defaultsKey == "radarPrecipType.v1")
    }

    @Test func mrmsHostsAreExactAndHttpsOnly() {
        #expect(KnownHosts.isAllowed(URL(string: "https://noaa-mrms-pds.s3.amazonaws.com/CONUS/PrecipFlag_00.00/x")))
        #expect(KnownHosts.isAllowed(URL(string: "https://mrms.ncep.noaa.gov/2D/PrecipFlag/x")))
        #expect(!KnownHosts.isAllowed(URL(string: "https://noaa-mrms-pds.s3.amazonaws.com.evil.com/x")))
        #expect(!KnownHosts.isAllowed(URL(string: "http://mrms.ncep.noaa.gov/2D/PrecipFlag/x")))
        #expect(!KnownHosts.isAllowed(URL(string: "http://noaa-mrms-pds.s3.amazonaws.com/x")))
    }
}
