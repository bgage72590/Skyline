// Temporary Mac-check helper: display set-up, window list, CPU sampling and clicks. Not part of the app.
import AppKit
import CoreGraphics
import Foundation

func fail(_ s: String) -> Never { print(s); exit(1) }
let args = CommandLine.arguments
guard args.count > 1 else { fail("usage: mactool display|windows|sample|click") }

struct Usage { var cpu: Double; var footprint: Double }
func usage(_ pid: pid_t) -> Usage? {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { return nil }
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    let ns = Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom)
    return Usage(cpu: ns / 1e9, footprint: Double(info.ri_phys_footprint) / 1_048_576)
}

switch args[1] {
case "display":
    let id = CGMainDisplayID()
    let opts = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
    let sizes = Set(modes.map { "\($0.width)x\($0.height)@\($0.pixelWidth / max(1, $0.width))x" }).sorted()
    print("DISPLAY main=\(id) bounds=\(CGDisplayBounds(id)) modes=\(sizes.joined(separator: " "))")
    let retina = modes.filter { $0.pixelWidth == 2 * $0.width && $0.width >= 1360 && $0.width <= 2000 }.min { $0.width < $1.width }
    if let retina {
        var config: CGDisplayConfigRef?
        CGBeginDisplayConfiguration(&config)
        CGConfigureDisplayWithDisplayMode(config, id, retina, nil)
        let r = CGCompleteDisplayConfiguration(config, .forSession)
        print("DISPLAY switched to \(retina.width)x\(retina.height) @2x result=\(r.rawValue)")
    } else {
        print("DISPLAY no built-in Retina mode")
    }
case "scale":
    print("DISPLAY screens=" + NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))@\($0.backingScaleFactor) origin=\($0.frame.origin)" }.joined(separator: " | "))
case "windows":
    guard args.count > 2, let pid = Int(args[2]) else { fail("windows <pid>") }
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    var printed = 0
    for w in list {
        let owner = w[kCGWindowOwnerPID as String] as? Int ?? -1
        let layer = w[kCGWindowLayer as String] as? Int ?? 0
        let name = w[kCGWindowName as String] as? String ?? ""
        let mine = owner == pid
        let hosted = !mine && layer == 25 && name.localizedCaseInsensitiveContains("skyline")
        guard mine || hosted else { continue }
        let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
        let on = (w[kCGWindowIsOnscreen as String] as? Int ?? 0) == 1
        func v(_ k: String) -> Int { Int((b[k] ?? 0).rounded()) }
        print("  window id=\(w[kCGWindowNumber as String] as? Int ?? 0) layer=\(layer) onscreen=\(on) x=\(v("X")) y=\(v("Y")) w=\(v("Width")) h=\(v("Height")) owner=\(mine ? "app" : (w[kCGWindowOwnerName as String] as? String ?? "?")) name=\(name)")
        printed += 1
    }
    if printed == 0 { print("  window none") }
case "sample":
    guard args.count > 3, let pid = Int32(args[2]), let seconds = Int(args[3]), let first = usage(pid) else { fail("sample: process is gone") }
    var last = first, lastAt = Date(), peaks: [Double] = [], foot = first.footprint
    let began = lastAt
    for i in 1...seconds {
        let due = began.addingTimeInterval(Double(i)).timeIntervalSinceNow
        if due > 0 { Thread.sleep(forTimeInterval: due) }
        guard let now = usage(pid) else { fail("sample: process ended early") }
        let at = Date()
        peaks.append((now.cpu - last.cpu) / at.timeIntervalSince(lastAt) * 100)
        foot = max(foot, now.footprint)
        last = now; lastAt = at
    }
    let avg = (last.cpu - first.cpu) / lastAt.timeIntervalSince(began) * 100
    print(String(format: "cpu_avg=%.1f cpu_max=%.1f footprint_mb=%.0f seconds=%d", avg, peaks.max() ?? 0, foot, seconds))
case "click":
    guard args.count > 3, let x = Double(args[2]), let y = Double(args[3]) else { fail("click x y") }
    let p = CGPoint(x: x, y: y)
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.08)
    }
    print("  clicked \(Int(x)),\(Int(y)) trusted=\(AXIsProcessTrusted())")
default:
    fail("unknown \(args[1])")
}
