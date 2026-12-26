import AppKit
import os
import Observation
import SkylineCore

/// The menu-bar icon Skyline draws itself. `MenuBarLabel` still renders the image; this puts it
/// on an `NSStatusItem` instead of a SwiftUI `MenuBarExtra` window.
enum MenuBarIcon {
    static var apply: (@MainActor (NSImage?) -> Void)?
}

enum MenuBarStatusID {
    static let button = NSUserInterfaceItemIdentifier("SkylineStatus")
}

/// Owns the status item and, on macOS 27, its expanded-interface session. Clicks on earlier
/// systems go through the button's action. The selectors are resolved at runtime so this builds
/// against the macOS 26 SDK.
@MainActor
enum MenuBarActions {
    static let lifecycle: DropdownLifecycle<NSObject> = {
        let lifecycle = DropdownLifecycle<NSObject>()
        lifecycle.systemSession = { MenuBarController.shared.currentSession() }
        lifecycle.isPanelVisible = { GlobalHotkey.isPanelOpen }
        lifecycle.showPanel = { GlobalHotkey.showPanel() }
        lifecycle.hidePanel = { GlobalHotkey.hidePanel() }
        lifecycle.cancelSession = { MenuBarController.shared.cancelExpandedSession($0) }
        lifecycle.panelShown = {
            MenuBarController.shared.removeRecoveryMonitors()
            MenuBarController.shared.dropdownShown()
        }
        lifecycle.panelHidden = { MenuBarController.shared.dropdownHidden() }
        lifecycle.transitionFinished = {
            MenuBarController.shared.updateRecoveryMonitors()
            scheduleReconciliation()
        }
        lifecycle.log = { event in
            switch event {
            case .sessionBegan:
                menuLog.info("expanded session began")
            case .sessionEnded(let ignored):
                menuLog.info("expanded session ended, ignored=\(ignored, privacy: .public)")
            case .reentrant(let event):
                menuLog.info("reentrant dropdown event: \(String(describing: event), privacy: .public)")
            case .recovery(let reason):
                menuLog.info("dropdown recovery: \(reason, privacy: .public)")
            }
        }
        return lifecycle
    }()

    static let menuLog = Logger(subsystem: SkylineLog.subsystem, category: "menubar")
    private static var reconciliationScheduled = false

    static var state: DropdownPresentation { lifecycle.state }

    static func perform(_ event: DropdownPresentation.Event) {
        lifecycle.perform(event)
    }

    static func scheduleReconciliation() {
        guard !reconciliationScheduled else { return }
        reconciliationScheduled = true
        Task { @MainActor in
            reconciliationScheduled = false
            reconcile()
        }
    }

    static func reconcile() {
        lifecycle.reconcile()
        MenuBarController.shared.updateRecoveryMonitors()
    }
}

final class MenuBarController: NSObject {
    static let shared = MenuBarController()

    private var item: NSStatusItem?
    private var usesExpandedSession = false
    /// Bumped when a session begins, and again on the next turn. A button action from that same
    /// click then loses the race and does not close the panel it just opened.
    private var clickGeneration = 0
    private var iconPress = DropdownIconPress()
    private var iconMonitor: Any?
    private var localIconMonitor: Any?
    private var recoveryMonitors: [Any] = []
    private var recoveryPressed = false
    private var systemObservers: [(NotificationCenter, NSObjectProtocol)] = []
    /// What the item last told VoiceOver and its tooltip, and which watch on the store is the current one.
    private var spokenLabel: String?
    private var spokenGeneration = 0

    @MainActor
    func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // macOS keeps whether an item shows by its order, and builds 270 to 282 put a hidden helper first.
        item.isVisible = true
        self.item = item
        guard let button = item.button else { return }
        button.identifier = MenuBarStatusID.button
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(MenuBarSpokenLabel.appName)
        button.toolTip = MenuBarSpokenLabel.appName
        installClick(item, button)
        installSystemObservers()
        applyIcon(IntentStore.shared?.menuBarImage)
        MenuBarIcon.apply = { [weak self] image in
            self?.applyIcon(image)
        }
    }

    @MainActor
    func applyIcon(_ image: NSImage?) {
        let button = item?.button
        if let image {
            image.isTemplate = true
            button?.image = image
        } else {
            button?.image = NSImage(systemSymbolName: "cloud.sun", accessibilityDescription: "Skyline")
        }
        trackSpokenLabel()
    }

    /// Keeps the tooltip and the VoiceOver label saying what the item shows: "Skyline — 42°F in New York, Partly
    /// Cloudy", and the most severe warning in force. The temperature is drawn into the image, so without this
    /// both said only "Skyline".
    ///
    /// Called whenever the icon is drawn, and again by itself when the city, the condition, the units or the
    /// warnings change under the same icon. Observation fires once per watch, so each change sets a new one,
    /// and an older watch that fires late is ignored.
    @MainActor
    private func trackSpokenLabel() {
        spokenGeneration &+= 1
        let generation = spokenGeneration
        let text = withObservationTracking {
            Self.spokenText(IntentStore.shared)
        } onChange: { [weak self] in
            // After the change has landed (onChange runs just before it), and on the main actor.
            Task { @MainActor [weak self] in
                guard let self, self.spokenGeneration == generation else { return }
                self.trackSpokenLabel()
            }
        }
        guard text != spokenLabel else { return }
        spokenLabel = text
        item?.button?.setAccessibilityLabel(text)
        item?.button?.toolTip = text
    }

    @MainActor
    private static func spokenText(_ store: WeatherStore?) -> String {
        guard let store, let location = store.menuBarLocation else { return MenuBarSpokenLabel.appName }
        return MenuBarSpokenLabel.text(report: store.menuBarReport, city: IntentStore.name(location), units: store.units,
                                       isStale: store.menuBarLabelSpec?.dimmed == true)
    }

    fileprivate func cancelExpandedSession(_ session: NSObject) {
        let cancel = NSSelectorFromString("cancel")
        guard session.responds(to: cancel) else { return }
        _ = session.perform(cancel)
    }

    private func installClick(_ item: NSStatusItem, _ button: NSStatusBarButton) {
        let setter = NSSelectorFromString("setExpandedInterfaceDelegate:")
        if item.responds(to: setter) {
            _ = item.perform(setter, with: self)
            usesExpandedSession = true
        }
        // On macOS 27 the session delegate opens the panel, and the controller watches for the click
        // that closes it. The action is still set for keyboard navigation (Return), and in case a later
        // macOS delivers the closing click here. The opening click's action is dropped (clickGeneration).
        button.target = self
        button.action = #selector(statusClicked)
    }

    @MainActor
    private func installSystemObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { MenuBarActions.perform(.userClose) }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { MenuBarActions.perform(.userClose) }
        observe(workspace, NSWorkspace.didWakeNotification) {
            MenuBarActions.menuLog.info("dropdown recovery: wake")
            MenuBarActions.reconcile()
        }
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) {
            if GlobalHotkey.isPanelOpen {
                if NSScreen.screens.isEmpty || !GlobalHotkey.reanchor() {
                    MenuBarActions.menuLog.info("dropdown recovery: screen change closed dropdown")
                    MenuBarActions.perform(.userClose)
                }
            } else {
                MenuBarActions.reconcile()
            }
        }
    }

    @MainActor
    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ action: @escaping @MainActor @Sendable () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        systemObservers.append((center, token))
    }

    /// macOS 27 tells Skyline nothing when the icon is clicked with the dropdown open (DropdownIconPress),
    /// so watch for that click while it is open. Mouse events need no permission.
    @MainActor
    func dropdownShown() {
        guard usesExpandedSession, iconMonitor == nil, localIconMonitor == nil else { return }
        iconPress.shown(at: ProcessInfo.processInfo.systemUptime)
        let monitors = makeMouseMonitors(recovery: false)
        iconMonitor = monitors.global
        localIconMonitor = monitors.local
    }

    @MainActor
    func dropdownHidden() {
        if let iconMonitor { NSEvent.removeMonitor(iconMonitor) }
        if let localIconMonitor { NSEvent.removeMonitor(localIconMonitor) }
        iconMonitor = nil
        localIconMonitor = nil
        iconPress.hidden()
    }

    /// Exists only while the dropdown is closed and macOS still holds a stale session.
    @MainActor
    func updateRecoveryMonitors() {
        guard usesExpandedSession, MenuBarActions.lifecycle.hasStaleSession else {
            removeRecoveryMonitors()
            return
        }
        guard recoveryMonitors.isEmpty else { return }
        recoveryPressed = false
        let monitors = makeMouseMonitors(recovery: true)
        if let global = monitors.global { recoveryMonitors.append(global) }
        if let local = monitors.local { recoveryMonitors.append(local) }
    }

    @MainActor
    func removeRecoveryMonitors() {
        for monitor in recoveryMonitors { NSEvent.removeMonitor(monitor) }
        recoveryMonitors.removeAll()
        recoveryPressed = false
    }

    @MainActor
    private func makeMouseMonitors(recovery: Bool) -> (global: Any?, local: Any?) {
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            // A global event has no window, so its location is already in screen coordinates.
            let isDown = event.type == .leftMouseDown, began = event.timestamp, point = event.locationInWindow
            MainActor.assumeIsolated { self?.monitoredMouse(recovery: recovery, isDown: isDown, began: began, point: point) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            let isDown = event.type == .leftMouseDown, began = event.timestamp
            let location = event.locationInWindow, windowNumber = event.windowNumber
            MainActor.assumeIsolated {
                let point: NSPoint
                if windowNumber > 0, let window = NSApp.window(withWindowNumber: windowNumber) {
                    point = window.convertPoint(toScreen: location)
                } else {
                    point = NSEvent.mouseLocation
                }
                self?.monitoredMouse(recovery: recovery, isDown: isDown, began: began, point: point)
            }
            return event
        }
        return (global, local)
    }

    @MainActor
    private func monitoredMouse(recovery: Bool, isDown: Bool, began: TimeInterval, point: NSPoint) {
        if recovery {
            recoveryMouse(isDown: isDown, point: point)
        } else {
            iconMouse(isDown: isDown, began: began, point: point)
        }
    }

    @MainActor
    private func isOnIcon(_ point: NSPoint) -> Bool {
        var frames = GlobalHotkey.statusWindowFrames()
        if let primary = item?.button?.window?.frame, !frames.contains(primary) {
            frames.append(primary)
        }
        return frames.contains { frame in
            DropdownIconPress.isOnIcon(
                x: point.x, y: point.y,
                status: DropdownBox(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height))
        }
    }

    @MainActor
    private func iconMouse(isDown: Bool, began: TimeInterval, point: NSPoint) {
        let onIcon = isOnIcon(point)
        if isDown {
            iconPress.mouseDown(at: began, onIcon: onIcon)
        } else if iconPress.mouseUp(onIcon: onIcon), GlobalHotkey.isPanelOpen {
            MenuBarActions.perform(.userClose)
        }
    }

    @MainActor
    private func recoveryMouse(isDown: Bool, point: NSPoint) {
        let onIcon = isOnIcon(point)
        if isDown {
            guard onIcon, !GlobalHotkey.isPanelOpen, MenuBarActions.lifecycle.hasStaleSession else {
                recoveryPressed = false
                return
            }
            MenuBarActions.lifecycle.recoverClosedClick()
            recoveryPressed = true
            return
        }
        let pressed = recoveryPressed
        recoveryPressed = false
        if pressed && onIcon { finishRecoveryClick() }
    }

    /// If macOS still holds the cancelled session after the click, open the dropdown ourselves.
    /// Otherwise leave the click to macOS, which can now begin a normal session.
    @MainActor
    private func finishRecoveryClick() {
        let generation = clickGeneration
        Task { @MainActor [weak self] in
            guard let self, self.clickGeneration == generation, !GlobalHotkey.isPanelOpen else { return }
            if MenuBarActions.lifecycle.hasStaleSession {
                MenuBarActions.menuLog.info("dropdown recovery: opening after stale session")
                MenuBarActions.perform(.hotkey)
            }
            self.updateRecoveryMonitors()
        }
    }

    fileprivate func currentSession() -> NSObject? {
        guard usesExpandedSession, let item else { return nil }
        let getter = NSSelectorFromString("expandedInterfaceSession")
        guard item.responds(to: getter) else { return nil }
        guard let unmanaged = item.perform(getter) else { return nil }
        return unmanaged.takeUnretainedValue() as? NSObject
    }

    @objc private func statusClicked() {
        MainActor.assumeIsolated {
            if !usesExpandedSession {
                MenuBarActions.perform(.hotkey)
                return
            }
            let generation = clickGeneration
            let staleWhenClicked = !GlobalHotkey.isPanelOpen && MenuBarActions.lifecycle.hasStaleSession
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.clickGeneration == generation else { return }
                    if GlobalHotkey.isPanelOpen {
                        MenuBarActions.perform(.userClose)
                    } else if staleWhenClicked, MenuBarActions.lifecycle.hasStaleSession {
                        MenuBarActions.lifecycle.recoverClosedClick()
                        self.finishRecoveryClick()
                    }
                }
            }
        }
    }

    @objc(statusItem:didBeginExpandedInterfaceSession:)
    func statusItem(_ statusItem: NSStatusItem, didBeginExpandedInterfaceSession session: NSObject) {
        MainActor.assumeIsolated {
            clickGeneration &+= 1
            let generation = clickGeneration
            MenuBarActions.lifecycle.begin(session)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.clickGeneration == generation else { return }
                    self.clickGeneration &+= 1
                }
            }
        }
    }

    @objc(statusItemDidEndExpandedInterfaceSession:animated:)
    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        MainActor.assumeIsolated { MenuBarActions.lifecycle.systemDidEnd() }
    }
}
