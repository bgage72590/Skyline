import Foundation

/// CONUS PrecipFlag grid the decoder checks and `typeTile` samples. Production is the MRMS
/// 7000×3500 0.01° grid. Tests pass a smaller spec through the same walker.
public struct PrecipGridSpec: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// Centre of the north-west cell, degrees.
    public var lat0: Double
    public var lon0: Double
    public var delta: Double

    public init(width: Int, height: Int, lat0: Double, lon0: Double, delta: Double) {
        self.width = width
        self.height = height
        self.lat0 = lat0
        self.lon0 = lon0
        self.delta = delta
    }

    /// MRMS CONUS PrecipFlag: first cell centre 54.995°N, −129.995°E, 0.01°.
    public static let production = PrecipGridSpec(width: 7000, height: 3500, lat0: 54.995, lon0: -129.995, delta: 0.01)

    public var pointCount: Int { width * height }
    /// One PNG filter byte plus one sample per column.
    public var inflatedRowBytes: Int { width + 1 }
    public var inflatedPNGBytes: Int { height * inflatedRowBytes }

    /// Section 3 La1, microdegrees. `round` so 54.995 stays 54_995_000.
    public var microLa1: Int { Int((lat0 * 1_000_000).rounded()) }
    /// Section 3 Lo1. GRIB stores east longitude: −129.995° is 230.005°.
    public var microLo1: Int { Int((((lon0 < 0 ? lon0 + 360 : lon0) * 1_000_000).rounded())) }
    public var microDelta: Int { Int((delta * 1_000_000).rounded()) }
}

/// Run-length precip class for one MRMS frame. Never stores the 24.5 MB grid.
/// Class ids: 0 untyped, 1 rain, 2 snow, 3 hail. Runs do not cross rows.
public struct PrecipFlagField: Sendable {
    public let valid: Date
    public let spec: PrecipGridSpec
    /// `rowStart[row]` is the first run of that row. `rowStart[height]` is the run count.
    let rowStart: [UInt32]
    /// Exclusive end column of each run.
    let runEnd: [UInt16]
    let runClass: [UInt8]
    /// Raw flag values (PNG byte minus 3) and how many cells had each. Not the grid.
    public let flagCounts: [Int: Int]

    init(valid: Date, spec: PrecipGridSpec, rowStart: [UInt32], runEnd: [UInt16], runClass: [UInt8],
         flagCounts: [Int: Int] = [:]) {
        self.valid = valid
        self.spec = spec
        self.rowStart = rowStart
        self.runEnd = runEnd
        self.runClass = runClass
        self.flagCounts = flagCounts
    }

    public var width: Int { spec.width }
    public var height: Int { spec.height }
    public var runCount: Int { runClass.count }

    /// Bytes kept for the field. The compressed download and the gunzip buffer are not retained.
    public var heldBytes: Int {
        rowStart.count * MemoryLayout<UInt32>.stride
            + runEnd.count * MemoryLayout<UInt16>.stride
            + runClass.count * MemoryLayout<UInt8>.stride
    }

    public func `class`(row: Int, col: Int) -> UInt8 {
        guard row >= 0, row < height, col >= 0, col < width else { return 0 }
        return lookup(row: row, col: col)
    }

    /// Nearest cell. Banker's rounding, matching `ptype_ref.py` (`round` / `np.rint`). Nil outside the grid.
    public func gridIndex(latitude: Double, longitude: Double) -> (row: Int, col: Int)? {
        let row = ((spec.lat0 - latitude) / spec.delta).rounded(.toNearestOrEven)
        let col = ((longitude - spec.lon0) / spec.delta).rounded(.toNearestOrEven)
        let r = Int(row), c = Int(col)
        guard r >= 0, r < height, c >= 0, c < width else { return nil }
        return (r, c)
    }

    public func sample(latitude: Double, longitude: Double) -> UInt8 {
        guard let index = gridIndex(latitude: latitude, longitude: longitude) else { return 0 }
        return lookup(row: index.row, col: index.col)
    }

    /// One 256² class tile (or `size`²). Outside the grid is untyped. One row of runs is walked at a time.
    public func typeTile(z: Int, x: Int, y: Int, size: Int = 256) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: max(0, size * size))
        guard size > 0, (0...22).contains(z) else { return out }
        let n = Double(1 << z)
        var cols = [Int](repeating: -1, count: size)
        for px in 0..<size {
            let lon = (Double(x) + (Double(px) + 0.5) / Double(size)) / n * 360 - 180
            cols[px] = Int(((lon - spec.lon0) / spec.delta).rounded(.toNearestOrEven))
        }
        for py in 0..<size {
            let merc = Double.pi * (1 - 2 * (Double(y) + (Double(py) + 0.5) / Double(size)) / n)
            let lat = atan(sinh(merc)) * 180 / Double.pi
            let row = Int(((spec.lat0 - lat) / spec.delta).rounded(.toNearestOrEven))
            guard row >= 0, row < height else { continue }
            let base = py * size
            var run = Int(rowStart[row])
            let end = Int(rowStart[row + 1])
            for px in 0..<size {
                let col = cols[px]
                guard col >= 0, col < width else { continue }
                while run < end, Int(runEnd[run]) <= col { run += 1 }
                if run < end { out[base + px] = runClass[run] }
            }
        }
        return out
    }

    /// Classes along one row of a Mercator picture, in one walk over the row's runs: a picture row is
    /// one latitude, and its longitudes only increase. `cols` are this grid's columns (as from
    /// `gridColumn`), left to right. Writes `cols.count` classes; outside the grid is untyped.
    func classes(latitude: Double, cols: [Int], into out: UnsafeMutablePointer<UInt8>) {
        out.initialize(repeating: 0, count: cols.count)
        let row = Int(((spec.lat0 - latitude) / spec.delta).rounded(.toNearestOrEven))
        guard row >= 0, row < height else { return }
        var run = Int(rowStart[row])
        let end = Int(rowStart[row + 1])
        for (i, col) in cols.enumerated() where col >= 0 && col < width {
            while run < end, Int(runEnd[run]) <= col { run += 1 }
            guard run < end else { break }
            out[i] = runClass[run]
        }
    }

    /// The grid column of a longitude, banker's rounding like `gridIndex`. May be outside the grid.
    func gridColumn(longitude: Double) -> Int {
        let col = ((longitude - spec.lon0) / spec.delta).rounded(.toNearestOrEven)
        return col.isFinite ? Int(max(-1, min(Double(width), col))) : -1
    }

    public func containsSnowOrHail(z: Int, x: Int, y: Int, size: Int = 256) -> Bool {
        typeTile(z: z, x: x, y: y, size: size).contains { $0 >= 2 }
    }

    /// Rebuilds one class row at a time for a streaming hash. The full grid is never allocated.
    public func withEachClassRow(_ body: (UnsafeBufferPointer<UInt8>) -> Void) {
        var row = [UInt8](repeating: 0, count: width)
        for r in 0..<height {
            fill(&row, row: r)
            row.withUnsafeBufferPointer(body)
        }
    }

    private func lookup(row: Int, col: Int) -> UInt8 {
        var run = Int(rowStart[row])
        let end = Int(rowStart[row + 1])
        while run < end, Int(runEnd[run]) <= col { run += 1 }
        guard run < end else { return 0 }
        return runClass[run]
    }

    private func fill(_ row: inout [UInt8], row r: Int) {
        let start = Int(rowStart[r])
        let end = Int(rowStart[r + 1])
        var col = 0
        for i in start..<end {
            let stop = Int(runEnd[i])
            let cls = runClass[i]
            while col < stop && col < row.count {
                row[col] = cls
                col += 1
            }
        }
        while col < row.count {
            row[col] = 0
            col += 1
        }
    }
}
