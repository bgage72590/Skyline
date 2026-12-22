// Temporary: what macOS 27 sends when the menu bar icon is clicked while its dropdown is open.
// Same calls as MenuBarController + HotkeyPanel. Modes: asis | leave (don't cancel when the pointer is
// on the icon) | guard (the press that dismissed the panel can't open it again).
import AppKit

let mode = CommandLine.arguments.dropFirst().first ?? "asis"
let t0 = ProcessInfo.processInfo.systemUptime
func now() -> Double { ProcessInfo.processInfo.systemUptime - t0 }
func note(_ s: String) { print(String(format: "%7.3f  %@", now(), s)); fflush(stdout) }

final class Panel: NSPanel { override var canBecomeKey: Bool { true } }

@MainActor final class Controller: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var panel: Panel!
    var window: NSWindow!
    var open = false, session = false, ownEnds = 0, generation = 0, handling = false
    var dismissedAt = -10.0
    var lastVisible = false

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 60, y: 100, width: 900, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Main"; window.makeKeyAndOrderFront(nil); NSApp.activate()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let b = item.button!
        b.image = NSImage(systemSymbolName: "cloud.sun", accessibilityDescription: "t")
        let setter = NSSelectorFromString("setExpandedInterfaceDelegate:")
        if item.responds(to: setter) { _ = item.perform(setter, with: self); note("delegate set") } else { note("no expanded interface API") }
        b.target = self; b.action = #selector(clicked)
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 344, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true; panel.level = .popUpMenu; panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.backgroundColor = .systemBlue
        let c = NotificationCenter.default
        for (name, label) in [(NSWindow.didResignKeyNotification, "resign key"), (NSWindow.didBecomeKeyNotification, "become key")] {
            c.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self, let w = n.object as? NSWindow else { return }
                    let who = w === self.panel ? "panel" : w === self.window ? "main" : w.className
                    note("\(who) \(label) onIcon=\(self.onIcon()) buttons=\(NSEvent.pressedMouseButtons)")
                    if w === self.panel, label == "resign key" { self.resigned() }
                }
            }
        }
        for (name, label) in [(NSApplication.didResignActiveNotification, "app resign active"), (NSApplication.didBecomeActiveNotification, "app become active")] {
            c.addObserver(forName: name, object: nil, queue: .main) { _ in note(label) }
        }
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { e in note("local \(e.type == .leftMouseDown ? "down" : "up") in \(e.window?.className ?? "nil")"); return e }
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }
                let on = self.item.button?.window?.frame.insetBy(dx: -1, dy: -1).contains(e.locationInWindow) ?? false
                note("global \(e.type == .leftMouseDown ? "down" : "up") at \(e.locationInWindow) onIcon=\(on) age=\(String(format: "%.3f", ProcessInfo.processInfo.systemUptime - e.timestamp))")
                guard mode == "watch" else { return }
                if e.type == .leftMouseDown { self.pressed = on && self.shownAt.map { e.timestamp > $0 } == true }
                else { let hit = self.pressed && on && self.panel.isVisible; self.pressed = false; if hit { note("  second click"); self.perform("userClose") } }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible != self.lastVisible else { return }
                self.lastVisible = self.panel.isVisible; note("=== panel \(self.lastVisible ? "VISIBLE" : "hidden")")
            }
        }
        signal(SIGUSR1, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main); s.setEventHandler { MainActor.assumeIsolated { note("hotkey"); self.perform("hotkey") } }; s.resume(); source = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated {
            let f = b.window?.frame ?? .zero
            note("ICON \(Int(f.midX)) window=\(b.window?.className ?? "nil") frame=\(f)")
        } }
    }
    var source: DispatchSourceSignal?
    var shownAt: Double?
    var pressed = false

    func onIcon() -> Bool { item.button?.window?.frame.contains(NSEvent.mouseLocation) ?? false }
    func resigned() {
        if mode == "leave", onIcon() { note("  left alone"); return }
        dismissedAt = onIcon() ? now() : -10
        perform("userClose")
    }
    func currentSession() -> NSObject? {
        let g = NSSelectorFromString("expandedInterfaceSession")
        guard item.responds(to: g) else { return nil }
        return item.perform(g)?.takeUnretainedValue() as? NSObject
    }
    func show() {
        let f = item.button?.window?.frame ?? .zero
        panel.setFrame(NSRect(x: f.midX - 172, y: f.minY - 404, width: 344, height: 400), display: true)
        if !panel.isVisible { shownAt = ProcessInfo.processInfo.systemUptime }
        panel.orderFrontRegardless(); panel.makeKey(); note("  show")
    }
    func perform(_ event: String) {
        let visible = panel.isVisible
        note("event \(event) visible=\(visible) open=\(open) session=\(session) live=\(currentSession() != nil)\(handling ? " (nested)" : "")")
        func apply() -> [String] {
            switch event {
            case "began":
                if visible && !session { open = false; session = false; return ["hide", "cancel"] }
                open = true; session = true; return ["show"]
            case "ended": open = false; session = false; return visible ? ["hide"] : []
            case "userClose":
                let c = (visible ? ["hide"] : []) + (session ? ["cancel"] : []); open = false; session = false; return c
            default:
                if visible { let c = ["hide"] + (session ? ["cancel"] : []); open = false; session = false; return c }
                let c = (session ? ["cancel"] : []) + ["show"]; open = true; session = false; return c
            }
        }
        if handling { _ = apply(); return }
        handling = true; defer { handling = false }
        for c in apply() {
            switch c {
            case "show": show()
            case "hide": panel.close(); note("  hide")
            default: if let s = currentSession() { ownEnds += 1; _ = s.perform(NSSelectorFromString("cancel")); note("  cancel sent") } else { note("  nothing to cancel") }
            }
        }
    }
    @objc func clicked() {
        if !item.responds(to: NSSelectorFromString("expandedInterfaceSession")) { note("button action"); perform("hotkey"); return }
        let g = generation
        note("button action generation=\(g) event=\(NSApp.currentEvent.map { "\($0.type.rawValue)" } ?? "nil")")
        DispatchQueue.main.async { MainActor.assumeIsolated {
            guard self.generation == g, self.panel.isVisible else { note("  action dropped"); return }
            self.perform("userClose")
        } }
    }
    @objc(statusItem:didBeginExpandedInterfaceSession:) func began(_ i: NSStatusItem, _ s: NSObject) {
        note("SESSION BEGAN onIcon=\(onIcon()) sinceDismiss=\(String(format: "%.3f", now() - dismissedAt))")
        generation += 1; let g = generation
        if mode == "guard", now() - dismissedAt < 0.5 {
            dismissedAt = -10; ownEnds += 1; _ = s.perform(NSSelectorFromString("cancel")); note("  same press that closed it: cancelled")
        } else { perform("began") }
        DispatchQueue.main.async { MainActor.assumeIsolated { if self.generation == g { self.generation += 1 } } }
    }
    @objc(statusItemDidEndExpandedInterfaceSession:animated:) func ended(_ i: NSStatusItem, animated: Bool) {
        note("SESSION ENDED own=\(ownEnds)")
        if ownEnds > 0 { ownEnds -= 1; session = false } else { perform("ended") }
    }
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let c = Controller()
    app.delegate = c
    withExtendedLifetime(c) { app.run() }
}
