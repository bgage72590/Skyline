import Foundation

/// The readout under Settings › Privacy & energy:
/// "142 requests since launch (about 18 an hour) · CPU 0.1% on average · Memory 187 MB".
/// The app supplies its own counters. The wording lives here so it is tested on every platform.
public enum UsageLine {
    /// A part whose number is unknown (nil, or not a real number) is left out.
    public static func text(requests: Int, perHour: Double?, averageCPU: Double?, footprintBytes: UInt64?) -> String {
        var line = "\(requests) requests since launch"
        if let perHour, perHour.isFinite, perHour >= 0 {
            line += " (about \(Int(min(perHour.rounded(), 1e15))) an hour)"
        }
        if let averageCPU, averageCPU.isFinite, averageCPU >= 0 {
            line += String(format: " · CPU %.1f%% on average", averageCPU)
        }
        if let memory = memory(footprintBytes) { line += " · Memory \(memory)" }
        return line
    }

    /// "187 MB", and "1.25 GB" from 1 GB up: the units of Activity Monitor's Memory column (1 MB = 1,024 KB),
    /// so the two numbers agree. Nil when the footprint is unknown.
    public static func memory(_ bytes: UInt64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let megabytes = Double(bytes) / 1_048_576
        // 1,023.6 MB would round up to "1024 MB", so the switch to GB is on the rounded number.
        if megabytes.rounded() < 1024 { return "\(Int(megabytes.rounded())) MB" }
        return String(format: "%.2f GB", megabytes / 1024)
    }
}
