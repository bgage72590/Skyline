import AppKit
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
    static var state = DropdownPresentation.closed
    private static var endGate = DropdownEndGate.idle
    private static var handling = false

    static func perform(_ event: DropdownPresentation.Event) {
        if handling {
            // A hide resigns key, which asks to close again. Fold the state and do not cancel twice.
            state = DropdownPresentation.handle(state, event, panelVisible: false).0
            return
        }
        handling = true
        defer { handling = false }
        let visible = GlobalHotkey.isPanelOpen
        let (next, commands) = DropdownPresentation.handle(state, event, panelVisible: visible)
        state = next
        for command in commands {
            switch command {
            case .show:
                if !GlobalHotkey.showPanel() { state.open = false } else if !visible { MenuBarController.shared.dropdownShown() }
            case .hide:
                GlobalHotkey.hidePanel()
                MenuBarController.shared.dropdownHidden()
            case .cancelSession:
                // Count the cancel before invoking it: a synchronous did-end must be ignored,
                // or it hides a panel this same call is about to show.
                if MenuBarController.shared.hasExpandedSession() {
                    endGate.noteOwnCancel()
                    MenuBarController.shared.cancelExpandedSession()
                }
            }
        }
    }

    static func systemDidEnd() {
        switch endGate.receiveSystemEnd() {
        case .ignore:
            state.session = false
        case .deliver:
            perform(.sessionEnded)
        }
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
            // After the change has landed (onChange runs just before it), and on the main thread.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.spokenGeneration == generation else { return }
                    self.trackSpokenLabel()
                }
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

    func hasExpandedSession() -> Bool { currentSession() != nil }

    func cancelExpandedSession() {
        guard let session = currentSession() else { return }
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
        // On macOS 27 the session delegate opens the panel, and `dropdownShown` watches for the click
        // that closes it. The action is still set for keyboard navigation (Return), and in case a later
        // macOS delivers the closing click here. The opening click's action is dropped (clickGeneration).
        button.target = self
        button.action = #selector(statusClicked)
    }

    /// macOS 27 tells Skyline nothing when the icon is clicked with the dropdown open (`DropdownIconPress`),
    /// so watch for that click while it is open. Mouse events need no permission.
    @MainActor
    func dropdownShown() {
        guard usesExpandedSession, iconMonitor == nil else { return }
        iconPress.shown(at: ProcessInfo.processInfo.systemUptime)
        iconMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            // A global event has no window, so its location is already in screen coordinates.
            let isDown = event.type == .leftMouseDown, began = event.timestamp, point = event.locationInWindow
            MainActor.assumeIsolated { self?.iconMouse(isDown: isDown, began: began, point: point) }
        }
    }

    @MainActor
    func dropdownHidden() {
        if let iconMonitor { NSEvent.removeMonitor(iconMonitor) }
        iconMonitor = nil
        iconPress.hidden()
    }

    @MainActor
    private func iconMouse(isDown: Bool, began: TimeInterval, point: NSPoint) {
        guard let frame = item?.button?.window?.frame else { return }
        let onIcon = DropdownIconPress.isOnIcon(
            x: point.x, y: point.y,
            status: DropdownBox(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height))
        if isDown {
            iconPress.mouseDown(at: began, onIcon: onIcon)
        } else if iconPress.mouseUp(onIcon: onIcon), GlobalHotkey.isPanelOpen {
            MenuBarActions.perform(.userClose)
        }
    }

    private func currentSession() -> NSObject? {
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
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.clickGeneration == generation, GlobalHotkey.isPanelOpen else { return }
                    MenuBarActions.perform(.userClose)
                }
            }
        }
    }

    @objc(statusItem:didBeginExpandedInterfaceSession:)
    func statusItem(_ statusItem: NSStatusItem, didBeginExpandedInterfaceSession session: NSObject) {
        MainActor.assumeIsolated {
            clickGeneration &+= 1
            let generation = clickGeneration
            MenuBarActions.perform(.sessionBegan)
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
        MainActor.assumeIsolated { MenuBarActions.systemDidEnd() }
    }
}
