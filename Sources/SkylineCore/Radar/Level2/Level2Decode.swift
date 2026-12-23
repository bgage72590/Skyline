import Foundation

/// Lowest-tilt super-resolution reflectivity, kept as a polar grid (azimuth × gate), never a bitmap.
/// One site is 720 × ~1832 bytes, about 1.3 MB, instead of a 50 MB disk image per frame.
public struct Level2Sweep: Sendable {
    public var site: String
    public var latitude: Double
    public var longitude: Double
    public var time: Date
    /// Bins around the circle. Super-res is 0.5°, so this is 720.
    public var azimuthCount: Int
    public var gateCount: Int
    public var firstGateMeters: Double
    public var gateSpacingMeters: Double
    /// dBZ = (raw − offset) / scale. Raw 0 is below threshold, raw 1 is range-folded.
    public var scale: Double
    public var offset: Double
    /// Row-major, azimuth-major. Empty bins stay 0.
    public var gates: [UInt8]
    /// 1 where that azimuth was actually received. Gaps in a partial volume stay empty.
    public var filled: [UInt8]
    public var radialCount: Int
    /// The tilt ended (end-of-elevation, the next tilt started, or the bins are full).
    public var complete: Bool
    /// The clutter mask that cleaned `gates` (`Level2QC.filtered`). Nil until every tile of one has arrived.
    public var mask: String?
    /// `gates` as the radar sent them, held only while a better mask may still come.
    public var received: [UInt8]?

    public var heldBytes: Int { gates.count + filled.count + (received?.count ?? 0) }

    public init(site: String, latitude: Double, longitude: Double, time: Date,
                azimuthCount: Int = 720, gateCount: Int, firstGateMeters: Double, gateSpacingMeters: Double,
                scale: Double, offset: Double, gates: [UInt8], filled: [UInt8],
                radialCount: Int, complete: Bool) {
        self.site = site
        self.latitude = latitude
        self.longitude = longitude
        self.time = time
        self.azimuthCount = azimuthCount
        self.gateCount = gateCount
        self.firstGateMeters = firstGateMeters
        self.gateSpacingMeters = gateSpacingMeters
        self.scale = scale
        self.offset = offset
        self.gates = gates
        self.filled = filled
        self.radialCount = radialCount
        self.complete = complete
    }

    /// Widest run of bearings that never arrived, in degrees.
    public var widestGapDegrees: Double {
        guard azimuthCount > 0, filled.count == azimuthCount, filled.contains(where: { $0 != 0 }) else { return 360 }
        var widest = 0, run = 0
        // Twice round, so a gap across north counts as one.
        for bin in 0..<azimuthCount * 2 {
            run = filled[bin % azimuthCount] != 0 ? 0 : run + 1
            widest = max(widest, run)
        }
        return Double(widest) * 360 / Double(azimuthCount)
    }

    /// A beam or two can go missing. One lost download is 60°.
    static let maxGapDegrees = 1.5

    /// The whole circle arrived. A missing slice would be drawn as dry weather.
    public var isWhole: Bool { complete && widestGapDegrees <= Self.maxGapDegrees }

    /// Reflectivity at a ground point, or nil outside the sweep, in an unreceived azimuth, or below threshold.
    /// Range is capped at a WSR-88D's useful reflectivity range (the same 460 km `NexradStation` uses).
    public func reflectivity(latitude: Double, longitude: Double) -> Double? {
        guard azimuthCount > 0, gateCount > 0, gateSpacingMeters > 0, scale != 0 else { return nil }
        let look = Level2Geometry.rangeAzimuth(fromLat: self.latitude, fromLon: self.longitude,
                                               latitude: latitude, longitude: longitude)
        guard look.range <= Level2Geometry.maxRangeMeters else { return nil }
        guard let gate = Level2Geometry.gateIndex(rangeMeters: look.range, first: firstGateMeters,
                                                  spacing: gateSpacingMeters, count: gateCount) else { return nil }
        let bin = bin(forAzimuth: look.azimuth)
        guard let bin else { return nil }
        let raw = gates[bin * gateCount + gate]
        guard raw > 1 else { return nil }
        return (Double(raw) - offset) / scale
    }

    /// Azimuth bin that holds this bearing. A ray aimed at a bin edge round-trips a hair under it,
    /// so an empty bin yields to the next one when the bearing is within 0.05° of that bin's start.
    private func bin(forAzimuth azimuth: Double) -> Int? {
        let count = azimuthCount
        guard count > 0, filled.count == count else { return nil }
        let bin = Level2Geometry.azimuthIndex(degrees: azimuth, count: count)
        if filled[bin] != 0 { return bin }
        let next = (bin + 1) % count
        guard filled[next] != 0 else { return nil }
        let spacing = 360.0 / Double(count)
        var into = Double(next) * spacing - azimuth
        if into < 0 { into += 360 }
        return into <= 0.05 ? next : nil
    }
}

/// Sphere shared with `NexradStation.distanceKm` (R = 6371 km), so a gate's range matches that distance.
public enum Level2Geometry {
    public static let earthRadiusMeters = 6_371_000.0
    public static let maxRangeMeters = 460_000.0

    public static func destination(latitude: Double, longitude: Double, azimuthDegrees: Double, rangeMeters: Double) -> (latitude: Double, longitude: Double) {
        let rad = Double.pi / 180
        let phi1 = latitude * rad
        let lambda1 = longitude * rad
        let theta = azimuthDegrees * rad
        let delta = rangeMeters / earthRadiusMeters
        let phi2 = asin(sin(phi1) * cos(delta) + cos(phi1) * sin(delta) * cos(theta))
        let lambda2 = lambda1 + atan2(sin(theta) * sin(delta) * cos(phi1), cos(delta) - sin(phi1) * sin(phi2))
        var lon = lambda2 / rad
        if lon > 180 { lon -= 360 }
        if lon < -180 { lon += 360 }
        return (phi2 / rad, lon)
    }

    /// Range in metres and azimuth in degrees clockwise from north.
    public static func rangeAzimuth(fromLat: Double, fromLon: Double, latitude: Double, longitude: Double) -> (range: Double, azimuth: Double) {
        let rad = Double.pi / 180
        let phi1 = fromLat * rad, phi2 = latitude * rad
        let dPhi = (latitude - fromLat) * rad
        let dLon = (longitude - fromLon) * rad
        let a = sin(dPhi / 2) * sin(dPhi / 2) + cos(phi1) * cos(phi2) * sin(dLon / 2) * sin(dLon / 2)
        let range = 2 * earthRadiusMeters * asin(min(1, sqrt(a)))
        let y = sin(dLon) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dLon)
        var az = atan2(y, x) / rad
        if az < 0 { az += 360 }
        return (range, az)
    }

    /// Nearest gate. Nil inside the first-gate blind zone, past the last gate, or past `maxRangeMeters`.
    public static func gateIndex(rangeMeters: Double, first: Double, spacing: Double, count: Int) -> Int? {
        guard spacing > 0, count > 0, rangeMeters <= maxRangeMeters else { return nil }
        let index = Int(((rangeMeters - first) / spacing).rounded())
        guard index >= 0, index < count else { return nil }
        let center = first + Double(index) * spacing
        guard abs(rangeMeters - center) <= spacing / 2 + 0.5 else { return nil }
        return index
    }

    /// Bin containing `degrees`. Super-res radials are 0.5° wide and the reported angle sits at the
    /// start of the bin, so this truncates instead of rounding to the nearest centre (that collides).
    public static func azimuthIndex(degrees: Double, count: Int) -> Int {
        guard count > 0, degrees.isFinite else { return 0 }
        var az = degrees.truncatingRemainder(dividingBy: 360)
        if az < 0 { az += 360 }
        if az >= 360 { az = 0 }
        let index = Int(az / (360.0 / Double(count)))
        return min(max(index, 0), count - 1)
    }
}

/// One pass of the antenna in a volume's scan plan.
public struct Level2PlannedPass: Equatable, Sendable {
    /// Counted from 1. Every radial of the pass carries it.
    public var number: Int
    public var angleDegrees: Double
    /// The long-range pass that reflectivity comes from. The one after it at the same angle measures wind.
    public var isSurveillance: Bool
    /// The first chunk it can start in. Chunk 1 is the plan itself, and a pass is stored 120 radials to a chunk.
    /// In 3 volumes of 100, status reports in chunks of their own push the passes after them back.
    public var firstChunk: Int
}

/// Incremental Archive II reader. Chunks are appended in order; a record split across chunks waits.
/// Stops after one tilt, the lowest unless `seek` names another, so the rest of the volume is never
/// downloaded or held.
public struct Level2VolumeReader: Sendable {
    private var bytes: [UInt8] = []
    private var cursor = 0
    private var headerDone = false
    private var builder: Level2SweepBuilder
    /// The tilt has ended (or the next one started). Further bytes are ignored.
    public private(set) var elevationDone = false
    /// What the antenna does in this volume, from its first chunk. Empty until that has been read.
    public private(set) var plan: [Level2PlannedPass] = []

    public init(fallbackLatitude: Double, fallbackLongitude: Double) {
        builder = Level2SweepBuilder(fallbackLatitude: fallbackLatitude, fallbackLongitude: fallbackLongitude)
    }

    /// Reads the pass with this number instead of the first to arrive.
    public mutating func seek(pass number: Int) { builder.wanted = UInt8(clamping: number) }

    /// When the tilt being read began, once a radial of it has arrived.
    public var began: Date? { builder.began }

    public mutating func append(_ data: Data) {
        guard !elevationDone, !data.isEmpty else { return }
        if cursor > 1 << 20 {
            bytes.removeFirst(cursor)
            cursor = 0
        }
        bytes.append(contentsOf: data)
        drain()
    }

    /// No more chunks. A trailing partial record is dropped; radials already decoded are kept.
    public mutating func finish() -> Level2Sweep? {
        elevationDone = true
        bytes.removeAll()
        return builder.sweep()
    }

    public func sweep() -> Level2Sweep? { builder.sweep() }

    private mutating func drain() {
        if !headerDone {
            guard bytes.count - cursor >= 24 else { return }
            guard bytes[cursor] == 0x41, bytes[cursor + 1] == 0x52, bytes[cursor + 2] == 0x32, bytes[cursor + 3] == 0x56 else {
                elevationDone = true
                return
            }
            // 9-byte "AR2V000x." + 3-byte volume + uint32 day + uint32 ms + 4-byte ICAO.
            if let day = u32(cursor + 12), let ms = u32(cursor + 16), let time = Level2VolumeReader.date(day: Int(day), milliseconds: Int(ms)) {
                builder.time = time
            }
            builder.site = String(bytes: Array(bytes[cursor + 20..<cursor + 24]), encoding: .ascii) ?? builder.site
            cursor += 24
            headerDone = true
        }
        while !elevationDone, let record = nextRecord() {
            if consume(record) { elevationDone = true }
        }
    }

    /// Modified Julian day in the volume header: day 1 is 1970-01-01.
    static func date(day: Int, milliseconds: Int) -> Date? {
        guard day > 0, milliseconds >= 0, milliseconds < 86_400_000 + 1_000 else { return nil }
        return Date(timeIntervalSince1970: Double(day - 1) * 86_400 + Double(milliseconds) / 1_000)
    }

    private func u32(_ i: Int) -> UInt32? {
        guard i >= 0, i + 4 <= bytes.count else { return nil }
        return UInt32(bytes[i]) << 24 | UInt32(bytes[i + 1]) << 16 | UInt32(bytes[i + 2]) << 8 | UInt32(bytes[i + 3])
    }

    /// Control word is a big-endian int32. Negative means bzip2 of that many bytes (ICD). The chunk
    /// feed writes a positive length in front of a `BZh` payload, so the magic decides. Nil when the
    /// record hasn't all arrived. A damaged one comes back empty, so the records after it are still read.
    private mutating func nextRecord() -> [UInt8]? {
        guard bytes.count - cursor >= 4, let word = u32(cursor).map({ Int32(bitPattern: $0) }) else { return nil }
        let size = Int(word.magnitude) // `-word` traps for Int32.min
        guard size > 0, size <= (4 << 20) else { elevationDone = true; return nil }
        guard bytes.count - cursor >= 4 + size else { return nil }
        let payload = Array(bytes[cursor + 4..<cursor + 4 + size])
        cursor += 4 + size
        let magic: [UInt8] = [0x42, 0x5a, 0x68]
        if payload.starts(with: magic) {
            return Level2BZip.decompress(payload) ?? []
        }
        if payload.dropFirst(4).starts(with: magic) {
            return Level2BZip.decompress(Array(payload.dropFirst(4))) ?? []
        }
        return word < 0 ? [] : payload
    }

    /// Only radials (message 31) are as long as they say. Every other message sits in a slot of this many
    /// bytes, counted from the 12 unused ones in front of its header.
    static let slotBytes = 2_432

    /// Returns true when the tilt is finished.
    private mutating func consume(_ raw: [UInt8]) -> Bool {
        var p = 0
        while p + 16 <= raw.count, !elevationDone {
            let framed = p + 28 <= raw.count && raw[p..<p + 12].allSatisfy({ $0 == 0 }) && Self.validHeader(raw, p + 12)
            let header = framed ? p + 12 : p
            guard framed || Self.validHeader(raw, p) else {
                // A slot nothing was written to. Anything else is damage, and what follows can't be found.
                guard raw[p..<min(p + 28, raw.count)].allSatisfy({ $0 == 0 }) else { break }
                p += Self.slotBytes
                continue
            }
            let length = Int(Self.u16(raw, header)) * 2
            switch raw[header + 3] {
            case 31:
                if builder.take(raw, message: header, length: length) { return true }
                p = header + length
            case 5:
                plan = Self.plan(raw, body: header + 16, limit: header + length)
                p = header - 12 + Self.slotBytes
            default:
                // Status messages turn up between the radials of a tilt.
                p = header - 12 + Self.slotBytes
            }
        }
        return elevationDone
    }

    /// Message 5, the scan plan: 22 bytes, then 46 for each pass.
    private static func plan(_ raw: [UInt8], body: Int, limit: Int) -> [Level2PlannedPass] {
        guard body + 22 <= limit else { return [] }
        let count = Int(u16(raw, body + 6))
        guard count > 0, body + 22 + count * 46 <= limit else { return [] }
        var passes: [Level2PlannedPass] = []
        var chunk = 2
        for i in 0..<count {
            let at = body + 22 + i * 46
            passes.append(Level2PlannedPass(number: i + 1,
                                            angleDegrees: Double(Int16(bitPattern: u16(raw, at))) * 180 / 32_768,
                                            isSurveillance: raw[at + 3] == 1, firstChunk: chunk))
            chunk += raw[at + 4] & 1 != 0 ? 6 : 3 // 720 radials (super-resolution), or 360
        }
        return passes
    }

    static func validHeader(_ raw: [UInt8], _ p: Int) -> Bool {
        guard p + 16 <= raw.count else { return false }
        let half = Int(u16(raw, p))
        let length = half * 2
        let type = raw[p + 3]
        return (1...32).contains(type) && length >= 16 && p + length <= raw.count && length <= 65_535
    }

    static func u16(_ raw: [UInt8], _ i: Int) -> UInt16 {
        UInt16(raw[i]) << 8 | UInt16(raw[i + 1])
    }

    static func u32(_ raw: [UInt8], _ i: Int) -> UInt32 {
        UInt32(raw[i]) << 24 | UInt32(raw[i + 1]) << 16 | UInt32(raw[i + 2]) << 8 | UInt32(raw[i + 3])
    }

    static func f32(_ raw: [UInt8], _ i: Int) -> Float { Float(bitPattern: u32(raw, i)) }
}

/// Decodes a whole archive (already concatenated chunks) into the lowest tilt.
public enum Level2Decoder {
    public static func decode(_ data: Data, fallbackLatitude: Double, fallbackLongitude: Double) -> Level2Sweep? {
        var reader = Level2VolumeReader(fallbackLatitude: fallbackLatitude, fallbackLongitude: fallbackLongitude)
        reader.append(data)
        return reader.finish()
    }
}

private struct Level2SweepBuilder: Sendable {
    var site = ""
    var latitude: Double
    var longitude: Double
    var time = Date(timeIntervalSince1970: 0)
    var azimuthCount = 720
    var gateCount = 0
    var firstGate = 0.0
    var spacing = 0.0
    var scale = 0.0
    var offset = 0.0
    var gates: [UInt8] = []
    var filled: [UInt8] = []
    var radialCount = 0
    var elevation: UInt8?
    /// The pass to read. Nil takes the first to arrive.
    var wanted: UInt8?
    var began: Date?
    var complete = false
    var usedVolumeLocation = false

    init(fallbackLatitude: Double, fallbackLongitude: Double) {
        latitude = fallbackLatitude
        longitude = fallbackLongitude
    }

    /// True when this radial ends the tilt or the next one has started.
    mutating func take(_ raw: [UInt8], message: Int, length: Int) -> Bool {
        let body = message + 16
        guard body + 34 <= message + length else { return false }
        let status = raw[body + 21]
        let el = raw[body + 22]
        let azimuth = Double(Level2VolumeReader.f32(raw, body + 12))
        guard (0...360).contains(azimuth) else { return false }
        if let elevation {
            if el != elevation {
                complete = true
                return true
            }
        } else {
            if let wanted, el != wanted { return false }
            elevation = el
            began = Level2VolumeReader.date(day: Int(Level2VolumeReader.u16(raw, body + 8)),
                                            milliseconds: Int(Level2VolumeReader.u32(raw, body + 4)))
            if let began { time = began }
        }
        let azRes = raw[body + 20]
        let blocks = Int(Level2VolumeReader.u16(raw, body + 30))
        guard blocks > 0, blocks <= 12, body + 32 + blocks * 4 <= message + length else { return false }
        var ref: (ptr: Int, gates: Int, first: Int, step: Int, word: Int, scale: Float, offset: Float)?
        for b in 0..<blocks {
            let ptr = Int(Level2VolumeReader.u32(raw, body + 32 + b * 4))
            guard ptr > 0, body + ptr + 28 <= message + length else { continue }
            let name = raw[body + ptr..<body + ptr + 4]
            if !usedVolumeLocation, name.elementsEqual([0x52, 0x56, 0x4f, 0x4c]) { // RVOL
                let lat = Double(Level2VolumeReader.f32(raw, body + ptr + 8))
                let lon = Double(Level2VolumeReader.f32(raw, body + ptr + 12))
                if (-90...90).contains(lat), (-180...180).contains(lon) {
                    latitude = lat
                    longitude = lon
                    usedVolumeLocation = true
                }
            }
            if name.elementsEqual([0x44, 0x52, 0x45, 0x46]) { // DREF
                let n = Int(Level2VolumeReader.u16(raw, body + ptr + 8))
                let first = Int(Level2VolumeReader.u16(raw, body + ptr + 10))
                let step = Int(Level2VolumeReader.u16(raw, body + ptr + 12))
                let word = Int(raw[body + ptr + 19])
                let sc = Level2VolumeReader.f32(raw, body + ptr + 20)
                let off = Level2VolumeReader.f32(raw, body + ptr + 24)
                ref = (ptr, n, first, step, word, sc, off)
            }
        }
        if let ref, Self.isPlausible(gates: ref.gates, step: ref.step, scale: ref.scale, offset: ref.offset) {
            store(ref, raw: raw, body: body, limit: message + length, azimuth: azimuth, azRes: azRes)
        }
        if status == 2 || status == 4 {
            complete = true
            return true
        }
        return false
    }

    /// 460 km of 250 m gates is 1,840. Past these, the numbers are damage, and the radial is left out.
    private static func isPlausible(gates: Int, step: Int, scale: Float, offset: Float) -> Bool {
        (1...2_000).contains(gates) && (100...4_000).contains(step)
            && (0.01...1_000).contains(scale) && abs(offset) <= 100_000
    }

    private mutating func store(_ ref: (ptr: Int, gates: Int, first: Int, step: Int, word: Int, scale: Float, offset: Float),
                                raw: [UInt8], body: Int, limit: Int, azimuth: Double, azRes: UInt8) {
        if gateCount == 0 {
            gateCount = ref.gates
            firstGate = Double(ref.first)
            spacing = Double(ref.step)
            scale = Double(ref.scale)
            offset = Double(ref.offset)
            gates = [UInt8](repeating: 0, count: azimuthCount * gateCount)
            filled = [UInt8](repeating: 0, count: azimuthCount)
        }
        // Every radial of a tilt has its gates in the same places. One that says otherwise is damaged.
        guard Double(ref.first) == firstGate, Double(ref.step) == spacing else { return }
        let dataAt = body + ref.ptr + 28
        let bins = azRes == 2 ? 2 : 1 // a 1.0° radial covers two 0.5° bins
        let center = Level2Geometry.azimuthIndex(degrees: azimuth, count: azimuthCount)
        let n = min(ref.gates, gateCount)
        if ref.word == 16 {
            guard dataAt + n * 2 <= limit else { return }
        } else {
            guard dataAt + n <= limit else { return }
        }
        var wrote = false
        for spread in 0..<bins {
            var bin = center + spread
            if bin >= azimuthCount { bin -= azimuthCount }
            let row = bin * gateCount
            if ref.word == 16 {
                for g in 0..<n {
                    let sample = Int(Level2VolumeReader.u16(raw, dataAt + g * 2))
                    gates[row + g] = encode(sample, scale: ref.scale, offset: ref.offset)
                }
            } else if ref.scale == Float(scale) && ref.offset == Float(offset) {
                for g in 0..<n { gates[row + g] = raw[dataAt + g] }
            } else {
                for g in 0..<n { gates[row + g] = encode(Int(raw[dataAt + g]), scale: ref.scale, offset: ref.offset) }
            }
            if filled[bin] == 0 { wrote = true }
            filled[bin] = 1
        }
        if wrote { radialCount += 1 }
        if radialCount >= azimuthCount { complete = true }
    }

    private func encode(_ sample: Int, scale sampleScale: Float, offset sampleOffset: Float) -> UInt8 {
        if sample <= 0 { return 0 }
        if sample == 1 { return 1 }
        guard sampleScale != 0 else { return 0 }
        let dbz = (Double(sample) - Double(sampleOffset)) / Double(sampleScale)
        guard dbz.isFinite else { return 0 }
        let coded = (dbz * scale + offset).rounded()
        guard coded.isFinite else { return 0 }
        return UInt8(clamping: Int(min(255, max(0, coded))))
    }

    func sweep() -> Level2Sweep? {
        guard radialCount > 0, gateCount > 0, scale != 0 else { return nil }
        return Level2Sweep(site: site, latitude: latitude, longitude: longitude, time: time,
                           azimuthCount: azimuthCount, gateCount: gateCount, firstGateMeters: firstGate,
                           gateSpacingMeters: spacing, scale: scale, offset: offset,
                           gates: gates, filled: filled, radialCount: radialCount, complete: complete)
    }
}
