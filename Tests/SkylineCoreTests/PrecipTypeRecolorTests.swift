import Foundation
import Testing
@testable import SkylineCore

struct PrecipTypeRecolorTests {
    @Test func tablesMatchTheCommittedPalette() throws {
        let json = try JSONSerialization.jsonObject(with: PrecipFixture.data("palettes", ext: "json")) as? [String: Any]
        let snow = try #require(json?["snowTable"] as? [[Int]])
        let hail = try #require(json?["hailTable"] as? [[Int]])
        #expect(snow.count == 25 && hail.count == 25)
        #expect(PrecipTypeRecolor.snowTable.count == 25 && PrecipTypeRecolor.hailTable.count == 25)
        for (i, row) in snow.enumerated() {
            #expect(row == [Int(PrecipTypeRecolor.snowTable[i].0), Int(PrecipTypeRecolor.snowTable[i].1), Int(PrecipTypeRecolor.snowTable[i].2)])
        }
        for (i, row) in hail.enumerated() {
            #expect(row == [Int(PrecipTypeRecolor.hailTable[i].0), Int(PrecipTypeRecolor.hailTable[i].1), Int(PrecipTypeRecolor.hailTable[i].2)])
        }
        #expect(PrecipTypePalettes.n0q.count == 256)
        #expect(PrecipTypePalettes.n0b.count == 256)
        let n0q = try #require(json?["n0q"] as? [[Int]])
        #expect(n0q[4] == [Int(PrecipTypePalettes.n0q[4].0), Int(PrecipTypePalettes.n0q[4].1), Int(PrecipTypePalettes.n0q[4].2)])
    }

    @Test func mergedLutPrefersN0QAndKeepsTheTwoN0BOnlyColours() {
        for (i, colour) in PrecipTypePalettes.n0q.enumerated() {
            #expect(PrecipTypeRecolor.halfSteps(r: colour.0, g: colour.1, b: colour.2) != nil, "n0q \(i)")
        }
        let only = [PrecipTypePalettes.n0b[2], PrecipTypePalettes.n0b[3]]
        #expect(only[0] == (131, 108, 146) && only[1] == (132, 110, 144))
        for colour in only {
            #expect(PrecipTypeRecolor.halfSteps(r: colour.0, g: colour.1, b: colour.2) != nil)
        }
        // Shared colour: N0Q index 4 and N0B index 4. Lowest index is N0Q, half-steps index − 62.
        let shared = PrecipTypePalettes.n0q[4]
        #expect(PrecipTypeRecolor.halfSteps(r: shared.0, g: shared.1, b: shared.2) == 4 - 62)
        #expect(PrecipTypeRecolor.bin(halfSteps: 0) == 0)
        #expect(PrecipTypeRecolor.bin(halfSteps: 4) == 0)
        #expect(PrecipTypeRecolor.bin(halfSteps: 5) == 1)
        #expect(PrecipTypeRecolor.bin(halfSteps: 124) == 24)
        #expect(PrecipTypeRecolor.bin(halfSteps: 200) == 24)
    }

    @Test func recolorReplacesSnowAndHailOnly() {
        let colour = PrecipTypePalettes.n0q[80]
        var rgba: [UInt8] = [
            colour.0, colour.1, colour.2, 255,
            colour.0, colour.1, colour.2, 255,
            colour.0, colour.1, colour.2, 0,
            1, 2, 3, 255,
            colour.0, colour.1, colour.2, 200,
        ]
        let before = rgba
        let stats = PrecipTypeRecolor.apply(rgba: &rgba, types: [2, 1, 2, 3, 0], palette: .n0q)
        let snow = PrecipTypeRecolor.snowTable[PrecipTypeRecolor.bin(halfSteps: 80 - 62)]
        #expect(Array(rgba[0..<3]) == [snow.0, snow.1, snow.2])
        #expect(rgba[3] == 255)
        #expect(Array(rgba[4..<8]) == Array(before[4..<8]))
        #expect(Array(rgba[8..<12]) == Array(before[8..<12]))
        #expect(stats.lutMisses == 1)
        #expect(Array(rgba[12..<16]) == Array(before[12..<16]))
        #expect(Array(rgba[16..<20]) == Array(before[16..<20]))
        var untouched = before
        _ = PrecipTypeRecolor.apply(rgba: &untouched, types: [UInt8](repeating: 0, count: 5), palette: .n0b)
        #expect(untouched == before)
    }
}
