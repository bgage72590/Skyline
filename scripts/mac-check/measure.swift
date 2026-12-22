// check.sh's measuring tool: a process's CPU and memory, and where Skyline's windows are.
// It only reads. It needs no screen-recording or accessibility permission.
import AppKit
import Foundation

func fail(_ s: String) -> Never { print(s); exit(1) }

struct Usage { var cpu, footprint, resident: Double }

func usage(_ pid: pid_t) -> Usage? {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { return nil }
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    let ns = Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom)
    return Usage(cpu: ns / 1e9, footprint: Double(info.ri_phys_footprint) / 1_048_576, resident: Double(info.ri_resident_size) / 1_048_576)
}

struct Seen { var layer, left, top, width, height: Int }

func windows(_ pid: Int) -> [Seen] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter { $0[kCGWindowOwnerPID as String] as? Int == pid }.map { w in
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        func v(_ k: String) -> Int { Int((b[k] ?? 0).rounded()) }
        return Seen(layer: w[kCGWindowLayer as String] as? Int ?? 0, left: v("X"), top: v("Y"), width: v("Width"), height: v("Height"))
    }
}

/// Every display, measured from the top left of the main one, as window positions are.
func screens() -> [CGRect] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 8), count: UInt32 = 0
    CGGetActiveDisplayList(8, &ids, &count)
    return ids.prefix(Int(count)).map { CGDisplayBounds($0) }
}

let args = CommandLine.arguments
guard args.count > 3, let pid = Int32(args[2]), let seconds = Double(args[3]) else { fail("usage: measure sample|window|panel <pid> <seconds>") }
let began = Date()

switch args[1] {
case "sample": // CPU over that many seconds, as a percentage of one core, and the most memory seen
    guard let first = usage(pid) else { fail("gone") }
    var last = first, lastAt = Date(), peak = 0.0, footprint = first.footprint, resident = first.resident
    let start = lastAt
    for i in 1...max(1, Int(seconds)) {
        Thread.sleep(forTimeInterval: max(0, start.addingTimeInterval(Double(i)).timeIntervalSinceNow))
        guard let now = usage(pid) else { fail("gone") }
        let at = Date()
        peak = max(peak, (now.cpu - last.cpu) / at.timeIntervalSince(lastAt) * 100)
        footprint = max(footprint, now.footprint)
        resident = max(resident, now.resident)
        (last, lastAt) = (now, at)
    }
    print(String(format: "%.1f %.1f %.0f %.0f", (last.cpu - first.cpu) / lastAt.timeIntervalSince(start) * 100, peak, footprint, resident))
case "window": // how long until the main window is on screen
    while Date().timeIntervalSince(began) < seconds {
        if windows(Int(pid)).contains(where: { $0.layer == 0 && $0.width >= 600 && $0.height >= 400 }) {
            print(String(format: "%.1f", Date().timeIntervalSince(began)))
            exit(0)
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    fail("none")
case "panel": // the dropdown's top edge, counted from the top of its screen, and its height: lowest and highest seen
    var tops: [Int] = [], heights: [Int] = []
    while Date().timeIntervalSince(began) < seconds {
        for w in windows(Int(pid)) where w.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)) && w.height > 100 {
            let middle = CGPoint(x: Double(w.left) + Double(w.width) / 2, y: Double(w.top))
            guard let screen = screens().first(where: { $0.contains(middle) }) else { fail("off") }
            tops.append(w.top - Int(screen.minY))
            heights.append(w.height)
        }
        Thread.sleep(forTimeInterval: 0.2)
    }
    guard let low = tops.min(), let high = tops.max(), let short = heights.min(), let tall = heights.max() else { fail("none") }
    print("\(low) \(high) \(short) \(tall)")
default:
    fail("unknown \(args[1])")
}
