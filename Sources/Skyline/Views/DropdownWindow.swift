import AppKit
import SwiftUI
import SkylineCore

/// Reaches the window hosting the dropdown (the MenuBarExtra panel or HotkeyPanel) with public AppKit
/// only, to make it transparent and give it the dropdown's rounded shape (build 57, glass spec path B).
struct DropdownWindowConfigurator: NSViewRepresentable {
    let cornerRadius: CGFloat
    /// Called each time the dropdown's window becomes key, i.e. every time it opens. The MenuBarExtra
    /// keeps its view alive between openings, so `.task` alone ran only on the first open (QA item 5).
    var onBecomeKey: (() -> Void)? = nil
    /// Menu-extra panel closed, resigned key, or occluded. `onDisappear` does not always arrive.
    /// Delivered only when the panel is not visible, or when it is closing.
    var onDismiss: ((MenuExtraGate.PanelEvent) -> Void)? = nil
    /// Receives a live read of this panel: visible, or hidden/gone.
    /// The probe is stored on the weather store, so the function parameter is escaping.
    var onPanelProbe: ((@escaping () -> MenuExtraGate.PanelPresence) -> Void)? = nil
    /// The hosting view's bounds changed size. The owner re-anchors on the next turn;
    /// setFrame from inside layout() is not safe.
    var onLayout: (() -> Void)? = nil

    func makeNSView(context: Context) -> ProbeView {
        ProbeView(cornerRadius: cornerRadius, onBecomeKey: onBecomeKey, onDismiss: onDismiss,
                  onPanelProbe: onPanelProbe, onLayout: onLayout)
    }
    func updateNSView(_ view: ProbeView, context: Context) {
        view.onBecomeKey = onBecomeKey
        view.onDismiss = onDismiss
        view.onPanelProbe = onPanelProbe
        view.onLayout = onLayout
        view.publishPanelProbe()
    }

    final class ProbeView: NSView {
        let cornerRadius: CGFloat
        var onBecomeKey: (() -> Void)?
        var onDismiss: ((MenuExtraGate.PanelEvent) -> Void)?
        var onPanelProbe: ((@escaping () -> MenuExtraGate.PanelPresence) -> Void)?
        var onLayout: (() -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var lastShadowSize: CGSize = .zero
        init(cornerRadius: CGFloat, onBecomeKey: (() -> Void)?, onDismiss: ((MenuExtraGate.PanelEvent) -> Void)?,
             onPanelProbe: ((@escaping () -> MenuExtraGate.PanelPresence) -> Void)?, onLayout: (() -> Void)?) {
            self.cornerRadius = cornerRadius
            self.onBecomeKey = onBecomeKey
            self.onDismiss = onDismiss
            self.onPanelProbe = onPanelProbe
            self.onLayout = onLayout
            super.init(frame: .zero)
        }

        /// Visible only when the window is on screen and not occluded. A missing window is gone.
        func panelPresence() -> MenuExtraGate.PanelPresence {
            guard let window else { return .hidden }
            let onScreen = window.isVisible && window.occlusionState.contains(.visible)
            return onScreen ? .visible : .hidden
        }

        func publishPanelProbe() {
            onPanelProbe?({ [weak self] in
                self?.panelPresence() ?? .hidden
            })
        }
        required init?(coder: NSCoder) { fatalError() }
        deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        override func layout() {
            super.layout()
            // invalidateShadow() every pass can move the frame. Only a real size change needs a
            // new shadow, and the panel then re-anchors from the status item (not from here).
            let size = bounds.size
            guard size.width > 1, size.height > 1 else { return }
            guard abs(size.width - lastShadowSize.width) > 0.5 || abs(size.height - lastShadowSize.height) > 0.5 else { return }
            lastShadowSize = size
            window?.invalidateShadow()
            // layout() is not MainActor-isolated. The re-anchor touches the panel on the main actor.
            MainActor.assumeIsolated { onLayout?() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
            guard let window else { return }
            publishPanelProbe()
            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onBecomeKey?() }
            })
            let dismiss: [(Notification.Name, MenuExtraGate.PanelEvent)] = [
                (NSWindow.didResignKeyNotification, .didResignKey),
                (NSWindow.willCloseNotification, .willClose),
                (NSWindow.didChangeOcclusionStateNotification, .occluded)
            ]
            for pair in dismiss {
                let name = pair.0
                let event = pair.1
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        // Closing is gone. Resign-key and occlusion clear only when the panel
                        // is actually not visible; a visible panel stays deferred and re-arms.
                        if event == .willClose {
                            self.onDismiss?(.willClose)
                            return
                        }
                        if self.panelPresence() == .visible {
                            self.onBecomeKey?()
                            return
                        }
                        self.onDismiss?(event)
                    }
                })
            }
            // Root cause of the square-ish corners: the panel is transparent already, but the dropdown
            // painted an opaque rectangle edge to edge, so the only rounding was the window server's small
            // default corner mask (about 5 pt). The content is now clipped to 22 pt; make sure the window
            // stays clear and recompute its shadow from the rounded alpha shape.
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = !UserDefaults.standard.bool(forKey: "SkylineNoShadowTest")
            // The panel also draws SwiftUI's own backdrop (blur + opaque dark fill) edge to edge, which
            // showed as grey wedges outside the dropdown's corners. Round the window's frame view (its
            // layer already masks to bounds), so everything in the window, backdrop included, is clipped
            // to the same 22 pt continuous corners. Public AppKit/Core Animation on our own window.
            if let frameView = window.contentView?.superview {
                frameView.wantsLayer = true
                frameView.layer?.cornerRadius = cornerRadius
                frameView.layer?.cornerCurve = .continuous
                frameView.layer?.masksToBounds = true
            }
            DispatchQueue.main.async { window.invalidateShadow() }
            if UserDefaults.standard.bool(forKey: "SkylineDumpDropdownWindow") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Self.dump(window) }
            }
        }

        static func dump(_ w: NSWindow) {
            print("[dropdown-window] \(w.className) style=\(w.styleMask.rawValue) opaque=\(w.isOpaque) bg=\(String(describing: w.backgroundColor)) shadow=\(w.hasShadow) frame=\(w.frame)")
            func walk(_ v: NSView, _ depth: Int) {
                let layer = v.layer.map { "layer \(type(of: $0)) r=\($0.cornerRadius) mask=\($0.masksToBounds) bg=\(String(describing: $0.backgroundColor)) sub=\($0.sublayers?.map { String(describing: type(of: $0)) } ?? []) filters=\(String(describing: $0.backgroundFilters))" } ?? "no layer"
                print("[dropdown-window] " + String(repeating: "  ", count: depth) + "\(v.className) \(v.frame.size) \(layer)")
                if depth < 4 { v.subviews.forEach { walk($0, depth + 1) } }
            }
            if let frameView = w.contentView?.superview { walk(frameView, 0) }
            fflush(stdout)
        }
    }
}
