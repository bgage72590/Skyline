import AppIntents
import AppKit
import Carbon.HIToolbox
import SwiftUI
import SkylineCore

/// "Exiting leaves Skyline in the menu bar" (batch 6): ⌘Q and the close button only close windows, so
/// the batch 2 teardown (WindowVisibility) frees the map/radar and the menu-bar extra keeps running.
/// Full quits: the dropdown's "Quit Skyline", Skyline › Quit Skyline Completely (⌥⌘Q), the Dock menu,
/// logout/restart. Policy lives in SkylineCore.QuitPolicy (tested).
@MainActor
enum AppExit {
    static func perform(_ source: QuitPolicy.Source) {
        switch QuitPolicy.action(for: source) {
        case .terminate: NSApp.terminate(nil)
        case .closeWindow: closeWindows()
        }
    }

    /// Closes Skyline's ordinary windows (main, Settings); the menu-bar extra's panel isn't one of them.
    static func closeWindows() {
        GlobalHotkey.closePanel() // the hotkey panel is an NSPanel, so close it explicitly (QA batch 6 Q1)
        for w in NSApp.windows where w.isVisible && isAppWindow(w) {
            let id = w.identifier?.rawValue ?? ""
            let isMain = id == SceneID.main || id.hasPrefix("main-")
            // performClose is a click on the close button, and a window with a sheet on it ignores that.
            if isMain, w.attachedSheet != nil, let dismiss = AppActions.dismissMainWindow {
                dismiss()
            } else {
                w.performClose(nil)
            }
            if isMain { noteMainWindowClosed() }
        }
    }

    /// Dock-off reuses the main window and can drop the visibility reader's close event. Clear the flag here so the
    /// next open is a new content generation and counts once. Only once the window is gone, though: it shows plain
    /// black while the flag is off.
    private static func noteMainWindowClosed() {
        guard AppActions.mainWindowIsOnScreen else {
            IntentStore.shared?.setMainWindowOpen(false)
            return
        }
        Task {
            for _ in 0..<40 where AppActions.mainWindowIsOnScreen { try? await Task.sleep(for: .milliseconds(50)) }
            if !AppActions.mainWindowIsOnScreen { IntentStore.shared?.setMainWindowOpen(false) }
        }
    }

    /// A sheet isn't one: it goes with the window it is on.
    static func isAppWindow(_ w: NSWindow) -> Bool {
        w.styleMask.contains(.titled) && !(w is NSPanel) && !w.isSheet && w.className != "NSStatusBarWindow"
    }

    static var mainWindowVisible: Bool {
        NSApp.windows.contains { $0.isVisible && ($0.identifier?.rawValue.hasPrefix(SceneID.main) == true || $0.title == "Skyline") && isAppWindow($0) }
    }

    /// Brings the main window back (dropdown, Dock click, relaunch, hotkey fallback, Shortcuts).
    /// Opens Settings from any context (main window, menu-bar dropdown, or ⌃⌥W panel). SettingsLink
    /// only works inside an app Scene; the hotkey panel hosts the dropdown outside one (QA #3).
    static func openSettings() {
        // The menu-bar scene's openSettings action. showSettingsWindow: presents nothing when
        // Skyline is accessory and has no window, and the forced regular policy then sticks.
        DockIcon.holdRegularForPresentation()
        NSApp.activate()
        if let open = AppActions.openSettings {
            open()
            return
        }
        let sel = Selector(("showSettingsWindow:"))
        if NSApp.sendAction(sel, to: nil, from: nil) { return }
        NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
    }

    static func showMainWindow() {
        AppActions.presentMainWindow()
    }

    /// Hidden QA hook: `-SkylineQuitKeyTest YES` sends ⌘Q through the app's own main menu (in-process,
    /// no events to other apps), checks Skyline is still running with the window closed and the
    /// menu-bar item present, reopens the window, logs PASS/FAIL and quits completely.
    /// A manual launch opens the window first. With `-SkylineLaunchKind login`, pass `-SkylineSlimMode NO`
    /// or the window is still closed when this starts.
    static func runQuitKeyTestIfRequested() {
        guard UserDefaults.standard.bool(forKey: "SkylineQuitKeyTest") else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            var failures: [String] = []
            if !mainWindowVisible { failures.append("window not open at start") }
            let q = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil,
                                     characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)!
            let handled = NSApp.mainMenu?.performKeyEquivalent(with: q) ?? false
            if !handled { failures.append("⌘Q not handled by the menu") }
            try? await Task.sleep(for: .seconds(2))
            if mainWindowVisible { failures.append("window still open after ⌘Q") }
            let statusItem = NSApp.windows.contains { $0.className == "NSStatusBarWindow" }
            if !statusItem { failures.append("menu-bar item missing") }
            print("[quit-test] after ⌘Q: alive=yes window=\(mainWindowVisible ? "open" : "closed") statusItem=\(statusItem)")
            _ = AppDelegateReopen.simulateReopen()
            try? await Task.sleep(for: .seconds(2))
            if !mainWindowVisible { failures.append("reopen did not bring the window back") }
            print("[quit-test] after reopen: window=\(mainWindowVisible ? "open" : "closed")")
            print(failures.isEmpty ? "[quit-test] PASS" : "[quit-test] FAIL: \(failures.joined(separator: "; "))")
            fflush(stdout)
            perform(.quitCompletely)
        }
    }
}

/// Same path as a Dock click / relaunch (`applicationShouldHandleReopen` with no visible windows).
@MainActor
enum AppDelegateReopen {
    static func simulateReopen() -> Bool {
        NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false) ?? false
    }
}

/// Optional global hotkey (L22): ⌃⌥W opens the menu-bar dropdown from any app. Off by default
/// (Settings). Carbon `RegisterEventHotKey` needs no Accessibility permission and only sees this one
/// key combination.
@MainActor
enum GlobalHotkey {
    static let key = "globalHotkey"
    static let label = "⌃⌥W"
    private static var ref: EventHotKeyRef?
    private static var handlerInstalled = false

    /// Set when ⌃⌥W couldn't be registered (another app holds it); Settings shows it (QA batch 6 H1).
    static var lastError: String?

    /// Returns false (and turns the setting back off) when the key couldn't be registered.
    @discardableResult
    static func apply() -> Bool {
        let on = UserDefaults.standard.bool(forKey: key)
        if on, ref == nil {
            if register() != noErr || ref == nil {
                ref = nil
                lastError = "\(label) is in use by another app, so Skyline couldn't take it."
                UserDefaults.standard.set(false, forKey: key)
                return false
            }
        } else if !on, let r = ref { UnregisterEventHotKey(r); ref = nil }
        lastError = nil
        return true
    }

    @discardableResult
    private static func register() -> OSStatus {
        if !handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotkey.fire() } }
                return noErr
            }, 1, &spec, nil, nil)
            handlerInstalled = true
        }
        let id = EventHotKeyID(signature: OSType(0x534B_594C), id: 1) // 'SKYL'
        // Exclusive: fails (eventHotKeyExistsErr) instead of sharing when another app already has it.
        return RegisterEventHotKey(UInt32(kVK_ANSI_W), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(),
                                   OptionBits(kEventHotKeyExclusive), &ref)
    }

    static var isRegistered: Bool { ref != nil }

    /// The dropdown panel. The status item and ⌃⌥W both show this; neither goes through MenuBarExtra.
    private static var panel: HotkeyPanel?
    /// Intrinsic size of the dropdown content. Placement uses this, not the window's previous frame.
    fileprivate static var measuredContentSize: CGSize?
    private static var reanchorScheduled = false

    static func fire() { MenuBarActions.perform(.hotkey) }

    /// Resign-key, Esc, ⌘Q, and the dropdown's own dismiss buttons. Cancels a live expanded session.
    static func closePanel() { MenuBarActions.perform(.userClose) }

    static var isPanelOpen: Bool { panel?.isVisible == true }

    /// False when the store is not ready yet; the caller then opens the main window instead.
    static func showPanel() -> Bool {
        guard let store = IntentStore.shared else {
            AppExit.showMainWindow()
            return false
        }
        let p = panel ?? HotkeyPanel(store: store)
        panel = p
        if !p.show(under: statusButton()?.window?.frame) { followIcon() }
        return true
    }

    /// Opened before macOS put the icon in the menu bar, which takes a second or so after launch:
    /// move under the icon once it is there.
    private static func followIcon() {
        Task {
            for _ in 0..<40 where isPanelOpen {
                try? await Task.sleep(for: .milliseconds(250))
                if reanchor() { return }
            }
        }
    }

    static func hidePanel() {
        guard let panel, panel.isVisible else { return }
        panel.close()
    }

    static func noteContentSize(_ size: CGSize) {
        guard size.width > 1, size.height > 1, size.width < 4000, size.height < 4000 else { return }
        measuredContentSize = size
        scheduleReanchor()
    }

    /// Coalesced onto the next main turn so a layout pass never calls setFrame itself.
    static func scheduleReanchor() {
        guard isPanelOpen, !reanchorScheduled else { return }
        reanchorScheduled = true
        DispatchQueue.main.async {
            reanchorScheduled = false
            reanchor()
        }
    }

    /// True when the panel hangs from the icon.
    @discardableResult
    static func reanchor() -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.place(under: statusButton()?.window?.frame)
    }

    /// Screen geometry for the status item's display (the same screen `HotkeyPanel.place` uses).
    static func screenGeometry(for statusFrame: NSRect? = nil) -> (status: DropdownBox?, visible: DropdownBox, screenTop: Double) {
        let resolvedStatusFrame = statusFrame ?? statusButton()?.window?.frame
        let screen = NSScreen.screens.first { screen in
            guard let resolvedStatusFrame else { return false }
            return screen.frame.intersects(resolvedStatusFrame)
        } ?? NSScreen.main
        let visibleRect = screen?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? .zero
        let visible = DropdownBox(x: visibleRect.origin.x, y: visibleRect.origin.y, width: visibleRect.width, height: visibleRect.height)
        let status = resolvedStatusFrame.map { DropdownBox(x: $0.origin.x, y: $0.origin.y, width: $0.width, height: $0.height) }
        let screenTop = screen.map { Double($0.frame.maxY) } ?? visible.maxY
        return (status, visible, screenTop)
    }

    /// Tallest dropdown panel that fits on the status item's screen.
    static var maxPanelHeight: CGFloat {
        let g = screenGeometry()
        return CGFloat(DropdownPlacement.maxHeight(status: g.status, visible: g.visible, screenTop: g.screenTop))
    }

    /// Skyline's status item. The button we install is identified even when macOS 27 leaves its
    /// action nil (the expanded-interface session handles the click). Other status-bar windows
    /// in the process are only a fallback.
    static func statusButton() -> NSStatusBarButton? {
        var withAction: NSStatusBarButton?
        var any: NSStatusBarButton?
        for w in NSApp.windows where w.className == "NSStatusBarWindow" {
            guard let b = find(in: w.contentView) else { continue }
            if b.identifier == MenuBarStatusID.button { return b }
            if b.action != nil { withAction = withAction ?? b }
            any = any ?? b
        }
        return withAction ?? any
    }

    /// macOS 27 can put a replica of the status button on each display. Every one of them is the icon.
    static func statusWindowFrames() -> [NSRect] {
        var frames: [NSRect] = []
        for w in NSApp.windows where w.className == "NSStatusBarWindow" {
            guard let b = find(in: w.contentView) else { continue }
            if b.identifier == MenuBarStatusID.button || b.identifier == nil || b.target === MenuBarController.shared {
                frames.append(w.frame)
            }
        }
        return frames
    }

    private static func find(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let b = view as? NSStatusBarButton { return b }
        for s in view.subviews { if let b = find(in: s) { return b } }
        return nil
    }

    /// Hidden QA hook: `-SkylineShowDropdown <seconds>` opens the dropdown panel once the forecast has
    /// loaded and prints its window number (`[dropdown] window=N height=H`) for `screencapture -l N`.
    static func showDropdownIfRequested() {
        let delay = UserDefaults.standard.double(forKey: "SkylineShowDropdown")
        guard delay > 0 else { return }
        Task {
            try? await Task.sleep(for: .seconds(delay))
            fire()
            try? await Task.sleep(for: .seconds(1))
            if let panel {
                print("[dropdown] window=\(panel.windowNumber) height=\(Int(panel.frame.height)) width=\(Int(panel.frame.width))")
                fflush(stdout)
            }
        }
    }

    /// Hidden QA hook: `-SkylineHotkeyTest YES` turns the hotkey on for this run, calls its handler
    /// in-process, checks the dropdown opened, logs PASS/FAIL and quits. No keystrokes are sent.
    static func runTestIfRequested() {
        guard UserDefaults.standard.bool(forKey: "SkylineHotkeyTest") else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if ref == nil { _ = register() }
            // A second exclusive registration of the same key must fail: this is the conflict path (H1).
            var dup: EventHotKeyRef?
            let conflict = RegisterEventHotKey(UInt32(kVK_ANSI_W), UInt32(controlKey | optionKey),
                                               EventHotKeyID(signature: OSType(0x534B_594C), id: 2), GetEventDispatcherTarget(),
                                               OptionBits(kEventHotKeyExclusive), &dup)
            if let dup { UnregisterEventHotKey(dup) }
            print("[hotkey-test] duplicateRegistration=\(conflict) (non-zero means a conflict is detected)")
            let registered = isRegistered
            let found = statusButton() != nil
            // Builds 270 to 282 left a second, blank MenuBarExtra item in the menu bar. macOS 27 can
            // create multiple NSStatusBarWindow replicas for one NSStatusItem, so check that every
            // NSStatusBarButton belongs to Skyline's single status item instead of counting windows.
            let statusWindows = NSApp.windows.filter { $0.className == "NSStatusBarWindow" }
            let buttons = statusWindows.compactMap { find(in: $0.contentView) }
            let foreignButtons = buttons.filter { $0.identifier != MenuBarStatusID.button }
            let isAlone = !buttons.isEmpty && foreignButtons.isEmpty
            fire()
            try? await Task.sleep(for: .seconds(1.5))
            // The MenuBarExtra's window: visible, untitled, not the status-bar strip itself.
            let open = isPanelOpen
            let classes = NSApp.windows.filter(\.isVisible).map { "\($0.className)\(Int($0.frame.height))" }.joined(separator: ",")
            fire()
            try? await Task.sleep(for: .milliseconds(500))
            let closedAgain = !isPanelOpen
            print("[hotkey-test] registered=\(registered) statusButton=\(found) onlyIcon=\(isAlone) (windows=\(statusWindows.count) buttons=\(buttons.count) foreign=\(foreignButtons.count) displays=\(NSScreen.screens.count)) panelOpen=\(open) secondPressCloses=\(closedAgain) windows=\(classes)")
            print(registered && found && isAlone && open && closedAgain ? "[hotkey-test] PASS" : "[hotkey-test] FAIL")
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    /// `-SkylineDropdownCycles N [-SkylineDropdownAt s]`: open the hotkey dropdown for 3 s, close it
    /// for 3 s, N times. Fails if it is not open or the store is missing.
    static func runDropdownCyclesIfRequested() {
        guard let n = LaunchArguments.int("SkylineDropdownCycles") else { return }
        let at = LaunchArguments.double("SkylineDropdownAt") ?? 0
        Task { @MainActor in await dropdownCycles(n: n, at: at) }
    }

    private static func dropdownCycles(n: Int, at: Double) async {
        await SlimLog.waitFromLaunch(at)
        guard n > 0 else {
            SlimLog.line("[slim] cycles FAIL reason=cycles n=\(n)")
            return
        }
        guard IntentStore.shared != nil else {
            SlimLog.line("[slim] cycles FAIL reason=store=nil n=\(n)")
            return
        }
        var failures: [String] = []
        for i in 1...n {
            fire()
            try? await Task.sleep(for: .seconds(3))
            if IntentStore.shared == nil { failures.append("store=nil cycle=\(i)") }
            if !isPanelOpen { failures.append("open=false cycle=\(i)") }
            fire()
            try? await Task.sleep(for: .seconds(3))
            if isPanelOpen { failures.append("close cycle=\(i)") }
        }
        if failures.isEmpty {
            SlimLog.line("[slim] cycles PASS n=\(n)")
        } else {
            SlimLog.line("[slim] cycles FAIL reason=\(failures.joined(separator: ";")) n=\(n)")
        }
    }
}

/// Borderless key panel hosting the dropdown content for the global hotkey.
@MainActor
final class HotkeyPanel: NSPanel {
    init(store: WeatherStore) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 320, height: 400), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // By default a window belongs to one desktop and never joins another app's full-screen one, so the dropdown
        // opened where nobody could see it.
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary]
        // Stays open while a screenshot is taken (QA hook only).
        if UserDefaults.standard.double(forKey: "SkylineShowDropdown") > 0 { keepOpenForScreenshot = true }
        let host = NSHostingController(rootView: MenuBarContentView().environment(store))
        host.sizingOptions = [.preferredContentSize]
        contentViewController = host
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = DropdownShape.radius
        contentView?.layer?.masksToBounds = true
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.keepOpenForScreenshot else { return }
                MenuBarActions.perform(.userClose)
            }
        }
    }

    var keepOpenForScreenshot = false

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { MenuBarActions.perform(.userClose) } // Esc

    /// True when the panel hangs from the icon.
    func show(under statusFrame: NSRect?) -> Bool {
        layoutIfNeeded()
        let isUnderIcon = place(under: statusFrame)
        // Nonactivating panel: show without NSApp.activate(), which would also raise the main window
        // in front of whatever the user was looking at (QA #9).
        orderFrontRegardless()
        makeKey()
        return isUnderIcon
    }

    /// Top edge is the status item's current minY minus the gap, for whatever height the content
    /// has now. The previous frame is not an input, so a shorter forecast moves the bottom up.
    /// False while the icon isn't in the menu bar yet.
    @discardableResult
    func place(under statusFrame: NSRect?) -> Bool {
        let size = resolvedSize()
        let g = GlobalHotkey.screenGeometry(for: statusFrame)
        let isUnderIcon = g.status.map { DropdownPlacement.isInMenuBar($0, screenTop: g.screenTop) } ?? false
        let placed = DropdownPlacement.frame(
            content: DropdownBox(x: 0, y: 0, width: size.width, height: size.height), status: g.status, visible: g.visible, screenTop: g.screenTop)
        let next = NSRect(x: placed.x, y: placed.y, width: placed.width, height: placed.height)
        if abs(frame.origin.x - next.origin.x) < 0.5,
           abs(frame.origin.y - next.origin.y) < 0.5,
           abs(frame.size.width - next.size.width) < 0.5,
           abs(frame.size.height - next.size.height) < 0.5 {
            return isUnderIcon
        }
        setFrame(next, display: true)
        return isUnderIcon
    }

    private func resolvedSize() -> CGSize {
        if let stored = GlobalHotkey.measuredContentSize, stored.width > 1, stored.height > 1 {
            return stored
        }
        let preferred = contentViewController?.preferredContentSize ?? .zero
        if preferred.width > 1, preferred.height > 1 { return preferred }
        let fitting = contentViewController?.view.fittingSize ?? .zero
        if fitting.width > 1, fitting.height > 1 { return fitting }
        return frame.size
    }
}

/// `-SkylineSlimOpenTest reopen|dropdown|hotkey|intent [-SkylineSlimOpenCycles n] [-SkylineSlimOpenAt s]`.
/// Each entry point is the real code path. The handler must appear within 2 s.
@MainActor
enum SlimOpen {
    static func runIfRequested() {
        guard let mode = LaunchArguments.string("SkylineSlimOpenTest")?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !mode.isEmpty else { return }
        let cycles = LaunchArguments.int("SkylineSlimOpenCycles") ?? 1
        let at = LaunchArguments.double("SkylineSlimOpenAt") ?? 0
        Task { @MainActor in await run(mode: mode, cycles: cycles, at: at) }
    }

    private static func run(mode: String, cycles: Int, at: Double) async {
        await SlimLog.waitFromLaunch(at)
        guard cycles > 0 else {
            SlimLog.line("[slim] open FAIL reason=cycles n=0 mode=\(mode)")
            return
        }
        guard ["reopen", "dropdown", "hotkey", "intent"].contains(mode) else {
            SlimLog.line("[slim] open FAIL reason=mode n=\(SlimWindows.count) visible=\(SlimWindows.visible) mode=\(mode)")
            return
        }
        guard await SlimLaunchRuntime.waitForHandler() else {
            SlimLog.line("[slim] open FAIL reason=handler nil n=\(SlimWindows.count) visible=\(SlimWindows.visible) appear=\(ContentAppear.count) mode=\(mode)")
            return
        }
        let restoreSelection = mode == "hotkey" || mode == "intent"
        let startSelection = IntentStore.shared?.selectedID
        let startRadar = IntentStore.shared?.radarExpanded ?? false
        let startModule = IntentStore.shared?.activeModule
        var reasons: [String] = []
        for cycle in 1...cycles {
            let before = ContentAppear.count
            if let problem = await trigger(mode) { reasons.append("\(problem) cycle=\(cycle)") }
            let opened = Date()
            for mark in [3.0, 5.0] {
                let remain = mark - Date().timeIntervalSince(opened)
                if remain > 0 { try? await Task.sleep(for: .seconds(remain)) }
                let n = SlimWindows.count
                if n != 1 { reasons.append("windows cycle=\(cycle) t=\(Int(mark)) n=\(n) visible=\(SlimWindows.visible)") }
                if ContentAppear.count != before + 1 {
                    reasons.append("appear cycle=\(cycle) t=\(Int(mark)) appear=\(ContentAppear.count) expected=\(before + 1)")
                }
            }
            AppExit.closeWindows()
            let want = SlimWindows.expectedPolicy(windows: 0)
            if !(await policy(want, within: 1)) {
                reasons.append("policy cycle=\(cycle) policy=\(SlimWindows.policyLabel(NSApp.activationPolicy())) expected=\(SlimWindows.policyLabel(want))")
            }
        }
        if restoreSelection, let store = IntentStore.shared {
            // ShowRadarIntent selects the menu-bar city and expands the radar, in memory only.
            // hotkey uses the store-nil window fallback and should not move the city either.
            if store.selectedID != startSelection { store.selectedID = startSelection }
            if store.radarExpanded != startRadar { store.radarExpanded = startRadar }
            if store.activeModule != startModule { store.activeModule = startModule }
        }
        let restored = IntentStore.shared?.selectedID ?? "nil"
        let fields = "mode=\(mode) cycles=\(cycles) n=\(SlimWindows.count) visible=\(SlimWindows.visible) appear=\(ContentAppear.count) policy=\(SlimWindows.policyLabel(NSApp.activationPolicy())) restored=\(restored)"
        if reasons.isEmpty {
            SlimLog.line("[slim] open PASS \(fields)")
        } else {
            SlimLog.line("[slim] open FAIL reason=\(reasons.joined(separator: ";")) \(fields)")
        }
    }

    /// nil when the entry point ran. reopen calls the delegate as if no windows are visible.
    private static func trigger(_ mode: String) async -> String? {
        switch mode {
        case "reopen":
            _ = AppDelegateReopen.simulateReopen()
            return nil
        case "dropdown":
            // Same calls as the dropdown's "Open Skyline" button.
            AppExit.showMainWindow()
            GlobalHotkey.closePanel()
            NSApp.activate()
            return nil
        case "hotkey":
            // fire() opens the main window only when the store is not ready yet (the fallback).
            // The live hotkey opens the dropdown panel; that path is -SkylineDropdownCycles.
            let saved = IntentStore.shared
            IntentStore.shared = nil
            GlobalHotkey.fire()
            IntentStore.shared = saved
            return nil
        case "intent":
            do {
                _ = try await ShowRadarIntent().perform()
                return nil
            } catch {
                return "intent"
            }
        default:
            return "mode"
        }
    }

    private static func policy(_ expected: NSApplication.ActivationPolicy, within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if NSApp.activationPolicy() == expected { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return NSApp.activationPolicy() == expected
    }
}
