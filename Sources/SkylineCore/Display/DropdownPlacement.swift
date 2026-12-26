import Foundation

/// Where the menu-bar dropdown sits, and whether a click is allowed to open it.
///
/// Both bugs came from SwiftUI's `MenuBarExtra(.window)` on macOS 27. That scene keeps one
/// window for the life of the process. The window grows with the forecast and does not shrink,
/// and AppKit applies the new size from the bottom-left, so the top edge walks down from the
/// status item. After a long run the panel opens with a gap under the menu bar; once that frame
/// is far enough away, a click still toggles SwiftUI's expanded-interface session but nothing
/// visible appears, and the session is left active. The main thread is idle in the run loop the
/// whole time. A new process is the only thing that built a fresh window and a fresh session.
///
/// The panel Skyline owns now asks this type for a frame on every show and every content-size
/// change. The previous window frame is intentionally not an input.
public struct DropdownBox: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
}

public enum DropdownPlacement {
    /// Space between the status item and the top of the panel. Same inset the hotkey panel used.
    public static let gap: Double = 4
    public static let screenInset: Double = 8
    /// The scrolling part of the dropdown keeps at least this much height (the rain card and the hourly row),
    /// however much the rows above and below it take.
    public static let minScrollHeight: Double = 120

    /// Until macOS puts a new status item in the menu bar, its window waits at the bottom left corner
    /// of the screen, and then slides up into place. A panel hung from there is below the screen, or too
    /// low. In place, the item reaches the top of the screen, even when the menu bar hides itself.
    public static func isInMenuBar(_ status: DropdownBox, screenTop: Double) -> Bool {
        status.maxY >= screenTop - 2
    }

    /// `content` contributes only its width and height. `status` is the status item's current
    /// screen rect (nil before the item exists). `visible` is the visible frame of the screen
    /// that contains the item, and `screenTop` the top edge of that whole screen. The top of the
    /// result is `status.minY - gap` for every height that fits above the bottom of `visible`. A taller
    /// panel sits on that bottom instead and reaches up past the gap, so its last row (the footer) is
    /// never under the Dock or off the screen. While the item isn't in the menu bar, the panel goes to
    /// the top right of the screen.
    public static func frame(content: DropdownBox, status item: DropdownBox?, visible: DropdownBox, screenTop: Double) -> DropdownBox {
        let width = content.width
        let height = content.height
        let anchorX = anchor(item, screenTop: screenTop)?.midX ?? (visible.maxX - 200)
        let rawX = anchorX - width / 2
        let low = visible.minX + screenInset
        let high = visible.maxX - width - screenInset
        let x = high >= low ? min(max(rawX, low), high) : low
        let y = max(top(item, visible: visible, screenTop: screenTop) - height - gap, visible.minY)
        return DropdownBox(x: x, y: y, width: width, height: height)
    }

    /// The tallest panel that fits on the status item's screen: from the gap under the item (under the top
    /// of `visible` while the item isn't in the menu bar) down to `screenInset` above the bottom of `visible`.
    /// The dropdown sizes its scrolling part from this, so `frame` only has to move a panel up on a screen
    /// too short for even the smallest one.
    public static func maxHeight(status item: DropdownBox?, visible: DropdownBox, screenTop: Double) -> Double {
        max(0, top(item, visible: visible, screenTop: screenTop) - gap - visible.minY - screenInset)
    }

    /// How tall the dropdown's scrolling part is: its content's `natural` height when that fits in what the
    /// screen leaves after the `fixed` rows (header, alert, headline, footer and the spacing between them),
    /// else that room, where it scrolls. It keeps `minimum` even when the fixed rows leave less.
    public static func scrollHeight(natural: Double, fixed: Double, maxHeight: Double,
                                    minimum: Double = minScrollHeight) -> Double {
        guard natural > 0 else { return 0 }
        return min(natural, max(maxHeight - max(fixed, 0), minimum))
    }

    /// The status item, once it is in the menu bar.
    private static func anchor(_ item: DropdownBox?, screenTop: Double) -> DropdownBox? {
        item.flatMap { isInMenuBar($0, screenTop: screenTop) ? $0 : nil }
    }

    /// The edge the panel hangs from.
    private static func top(_ item: DropdownBox?, visible: DropdownBox, screenTop: Double) -> Double {
        anchor(item, screenTop: screenTop)?.minY ?? visible.maxY
    }
}

/// The dropdown's scrolling part: whether it has to scroll at all (the scroll bar then stays visible), and
/// whether more is waiting below what's on screen (the bottom edge then fades out).
public struct DropdownScroll: Equatable, Sendable {
    public var overflows: Bool
    public var hasMoreBelow: Bool

    /// Nothing to scroll: before the first measurement, and whenever the content fits.
    public static let fits = DropdownScroll(overflows: false, hasMoreBelow: false)

    /// Layout rounding leaves the content a fraction of a point taller than its viewport.
    public static let tolerance: Double = 1

    public init(overflows: Bool, hasMoreBelow: Bool) {
        self.overflows = overflows
        self.hasMoreBelow = hasMoreBelow
    }

    /// `visibleBottom` is the bottom edge of what's on screen, measured from the top of the content: the
    /// viewport's height before any scrolling, the content's height at the end, and past either while it bounces.
    public init(contentHeight: Double, viewportHeight: Double, visibleBottom: Double) {
        let overflows = viewportHeight > 0 && contentHeight - viewportHeight > Self.tolerance
        self.init(overflows: overflows, hasMoreBelow: overflows && contentHeight - visibleBottom > Self.tolerance)
    }
}

/// Open/closed state for the dropdown. `session` is macOS 27's expanded-interface session:
/// while it is active the status item swallows clicks instead of beginning another one.
/// Closing through the hotkey, Esc, resign-key, or the quit / close-windows path has to cancel
/// that session. A system `sessionEnded` (the click that dismisses, or the callback our own
/// cancel provokes) must not cancel again.
public struct DropdownPresentation: Equatable, Sendable {
    public var open: Bool
    public var session: Bool

    public static let closed = DropdownPresentation(open: false, session: false)

    public init(open: Bool, session: Bool) {
        self.open = open
        self.session = session
    }

    public enum Event: Equatable, Sendable {
        /// Status item click began a session (macOS 27). Shows, unless the hotkey panel is already up.
        case sessionBegan
        /// The system ended the session. Hide if the panel is still up. Do not cancel.
        case sessionEnded
        /// ⌃⌥W. Opens when the panel is down, closes when it is up.
        case hotkey
        /// Resign-key, Esc, ⌘Q / close-windows, or a dropdown button that dismisses the panel.
        case userClose
    }

    public enum Command: Equatable, Sendable {
        case show
        case hide
        case cancelSession
    }

    public static func handle(_ state: DropdownPresentation, _ event: Event, panelVisible: Bool) -> (DropdownPresentation, [Command]) {
        switch event {
        case .sessionBegan:
            // A click while the hotkey panel is up (no session yet) is a close. A click that
            // begins a session with the panel down, or that repeats for a session already
            // showing, opens and re-anchors.
            if panelVisible && !state.session {
                return (.closed, commands(hide: true, cancel: true, thenShow: false))
            }
            return (DropdownPresentation(open: true, session: true), [.show])
        case .sessionEnded:
            return (.closed, panelVisible ? [.hide] : [])
        case .userClose:
            return (.closed, commands(hide: panelVisible, cancel: state.session, thenShow: false))
        case .hotkey:
            if panelVisible {
                return (.closed, commands(hide: true, cancel: state.session, thenShow: false))
            }
            // The panel is gone but the session is still active: the next status click would
            // do nothing. Cancel it, then show.
            return (DropdownPresentation(open: true, session: false), commands(hide: false, cancel: state.session, thenShow: true))
        }
    }

    private static func commands(hide: Bool, cancel: Bool, thenShow: Bool) -> [Command] {
        var commands: [Command] = []
        if hide { commands.append(.hide) }
        if cancel { commands.append(.cancelSession) }
        if thenShow { commands.append(.show) }
        return commands
    }
}

/// On macOS 27 the menu bar belongs to another process. While the dropdown is open, a click on the
/// icon begins no session, ends no session, and never calls the button's action: all Skyline can see is
/// a global mouse event. This decides when such a click closes the dropdown.
public struct DropdownIconPress: Equatable, Sendable {
    private var shownAt: Double?
    private var pressed = false

    public init() {}

    /// The status item reaches the top edge of the screen, and a pointer pushed against that edge
    /// reports exactly `maxY`, so the edges count as the icon.
    public static func isOnIcon(x: Double, y: Double, status: DropdownBox) -> Bool {
        x >= status.minX && x <= status.maxX && y >= status.minY && y <= status.maxY
    }

    public mutating func shown(at uptime: Double) {
        shownAt = uptime
        pressed = false
    }

    public mutating func hidden() {
        shownAt = nil
        pressed = false
    }

    /// `began` is the event's own time. The click that opened the dropdown began before it was shown, so
    /// it never counts, even when its event arrives late.
    public mutating func mouseDown(at began: Double, onIcon: Bool) {
        pressed = onIcon && shownAt.map { began > $0 } == true
    }

    /// True when this release finishes a click on the icon that should close the dropdown.
    public mutating func mouseUp(onIcon: Bool) -> Bool {
        defer { pressed = false }
        return pressed && onIcon
    }
}

public enum DropdownLifecycleLog: Equatable, Sendable {
    case sessionBegan
    case sessionEnded(ignored: Bool)
    case reentrant(DropdownPresentation.Event)
    case recovery(String)
}

/// Runs the dropdown's transitions against the actual expanded-interface session objects.
/// AppKit can call back synchronously from show, hide, and cancel, so every transition records
/// its state before invoking AppKit and remembers cancelled sessions by identity.
@MainActor
public final class DropdownLifecycle<Session: AnyObject> {
    private enum Phase { case idle, transitioning, showing, closing }

    private struct Retired {
        let object: Session
        var awaitingEnd: Bool
    }

    public var state = DropdownPresentation.closed
    /// The session delivered by the delegate, retained until that session ends or is cancelled.
    public private(set) var session: Session?
    private var retired: [Retired] = []
    private var phase = Phase.idle
    private var interrupted = false
    private var cancelling: Session?
    private var pendingBegins: [Session] = []

    public var systemSession: () -> Session? = { nil }
    public var isPanelVisible: () -> Bool = { false }
    public var showPanel: () -> Bool = { false }
    public var hidePanel: () -> Void = {}
    public var cancelSession: (Session) -> Void = { _ in }
    public var panelShown: () -> Void = {}
    public var panelHidden: () -> Void = {}
    public var transitionFinished: () -> Void = {}
    public var log: (DropdownLifecycleLog) -> Void = { _ in }

    public init() {}

    /// The panel is down but macOS still holds a session, including one whose cancellation has
    /// not yet cleared it from the status item.
    public var hasStaleSession: Bool {
        guard !isPanelVisible() else { return false }
        return session != nil || systemSession() != nil
    }

    public func begin(_ newSession: Session) {
        log(.sessionBegan)
        if isRetired(newSession) {
            log(.recovery("ignored begin of a cancelled session"))
            finishIfIdle()
            return
        }
        if phase != .idle {
            log(.reentrant(.sessionBegan))
            if session !== newSession, !pendingBegins.contains(where: { $0 === newSession }) {
                pendingBegins.append(newSession)
            }
            return
        }
        phase = .transitioning
        start(newSession)
        finish()
    }

    public func perform(_ event: DropdownPresentation.Event) {
        if phase != .idle {
            nested(event)
            return
        }
        phase = .transitioning
        adoptSystemSession()
        switch event {
        case .sessionBegan:
            if let session { start(session) } else { show() }
        case .userClose, .sessionEnded:
            closeNow()
        case .hotkey:
            if isPanelVisible() {
                closeNow()
            } else {
                if session != nil || uncancelledSystemSession() != nil {
                    log(.recovery("hotkey cleared a stale session"))
                    phase = .closing
                    cancelActiveSessions()
                    phase = .transitioning
                }
                if pendingBegins.isEmpty { show() }
            }
        }
        finish()
    }

    /// AppKit clears the status item's session before calling the end delegate, which does not
    /// itself carry the session. A session still reported there is therefore a newer one.
    public func systemDidEnd() {
        let live = systemSession()

        if let cancelling, live == nil || live === cancelling {
            markEndReceived(cancelling)
            log(.sessionEnded(ignored: true))
            return
        }

        if let live {
            if let current = session, current !== live, !isRetired(live) {
                // The retained session ended and macOS already has another one.
                session = nil
                consumePendingEnd()
                if phase == .idle {
                    phase = .transitioning
                    closePanelOnly()
                    adoptSystemSession()
                    if !isPanelVisible() { cancelActiveSessions() }
                    finish()
                } else if phase == .showing {
                    interrupted = true
                    state.open = false
                }
                log(.sessionEnded(ignored: false))
                return
            }
            consumePendingEnd()
            log(.sessionEnded(ignored: true))
            finishIfIdle()
            return
        }

        guard session != nil else {
            let ignored = consumePendingEnd()
            log(.sessionEnded(ignored: ignored))
            if !ignored {
                // Preserve the system's dismissal even if the session was never delivered.
                if phase == .idle {
                    if isPanelVisible() || state.open { perform(.sessionEnded) }
                    else { finishIfIdle() }
                } else if phase == .showing {
                    nested(.sessionEnded)
                }
            } else {
                finishIfIdle()
            }
            return
        }

        session = nil
        syncCache()
        log(.sessionEnded(ignored: false))
        if phase != .idle {
            nested(.sessionEnded)
        } else {
            phase = .transitioning
            closeNow()
            finish()
        }
    }

    /// Brings the panel, its monitors, and the session back into agreement. Does not schedule
    /// another reconciliation by itself.
    public func reconcile() {
        guard phase == .idle else { return }
        phase = .transitioning
        adoptSystemSession()
        if isPanelVisible() && state.open {
            panelShown()
        } else if isPanelVisible() || state.open || session != nil || uncancelledSystemSession() != nil {
            log(.recovery("reconciled a closed or inconsistent dropdown"))
            closeNow()
        } else {
            panelHidden()
        }
        drainPendingBegins()
        syncCache()
        phase = .idle
    }

    /// A click on the icon while the panel is closed. Cancels a stale session so the icon can
    /// begin a new one. Returns true when there was a stale session.
    @discardableResult
    public func recoverClosedClick() -> Bool {
        guard phase == .idle, hasStaleSession else { return false }
        phase = .transitioning
        log(.recovery("icon click cleared a stale session"))
        adoptSystemSession()
        closeNow()
        finish()
        return true
    }

    private func start(_ newSession: Session) {
        let visible = isPanelVisible()
        let hadSession = session != nil
        if let previous = session, previous !== newSession {
            // A newer session replaced it. Cancel the older object itself, never the new one.
            session = newSession
            cancel(previous)
        }
        session = newSession
        syncCache()

        // A click while the hotkey panel is up (no session yet) closes that panel.
        if visible && !hadSession {
            closeNow()
            return
        }
        show()
    }

    private func show() {
        let wasVisible = isPanelVisible()
        phase = .showing
        interrupted = false
        state.open = true
        syncCache()
        let success = showPanel()
        phase = .transitioning
        if !success || interrupted {
            if !success { log(.recovery("dropdown failed to show")) }
            closeNow()
            return
        }
        syncCache()
        if !wasVisible { panelShown() }
    }

    private func nested(_ event: DropdownPresentation.Event) {
        log(.reentrant(event))
        switch phase {
        case .closing, .idle:
            // Hiding the panel resigns key. That expected close must not run again.
            return
        case .showing:
            switch event {
            case .userClose, .hotkey, .sessionEnded:
                interrupted = true
                state.open = false
                phase = .closing
                if isPanelVisible() { hidePanel() }
                panelHidden()
                cancelActiveSessions()
                phase = .showing
                syncCache()
            case .sessionBegan:
                return
            }
        case .transitioning:
            switch event {
            case .userClose, .hotkey, .sessionEnded:
                closeNow()
            case .sessionBegan:
                return
            }
        }
    }

    private func closePanelOnly() {
        let previous = phase
        phase = .closing
        state.open = false
        if isPanelVisible() { hidePanel() }
        panelHidden()
        phase = previous
    }

    private func closeNow() {
        let previous = phase
        phase = .closing
        state.open = false
        if isPanelVisible() { hidePanel() }
        panelHidden()
        cancelActiveSessions()
        phase = previous == .idle ? .transitioning : previous
        syncCache()
    }

    private func cancelActiveSessions() {
        var targets: [Session] = []
        if let session { targets.append(session) }
        if let live = systemSession(), !targets.contains(where: { $0 === live }) {
            targets.append(live)
        }
        for target in targets where !isRetired(target) && !isPending(target) {
            cancel(target)
        }
    }

    private func cancel(_ target: Session) {
        guard !isRetired(target) else { return }
        retired.append(Retired(object: target, awaitingEnd: true))
        if session === target { session = nil }
        syncCache()
        let previous = cancelling
        cancelling = target
        cancelSession(target)
        cancelling = previous
        trimRetired()
    }

    private func adoptSystemSession() {
        if let live = systemSession(), !isRetired(live), !isPending(live) {
            if let current = session {
                if current !== live {
                    retired.append(Retired(object: current, awaitingEnd: false))
                    session = live
                }
            } else {
                session = live
            }
        }
        syncCache()
    }

    private func uncancelledSystemSession() -> Session? {
        guard let live = systemSession(), !isRetired(live), !isPending(live) else { return nil }
        return live
    }

    private func isRetired(_ candidate: Session) -> Bool {
        retired.contains { $0.object === candidate }
    }

    private func isPending(_ candidate: Session) -> Bool {
        pendingBegins.contains { $0 === candidate }
    }

    private func markEndReceived(_ ended: Session) {
        if let i = retired.firstIndex(where: { $0.object === ended }) {
            retired[i].awaitingEnd = false
        }
    }

    @discardableResult
    private func consumePendingEnd() -> Bool {
        guard let i = retired.firstIndex(where: { $0.awaitingEnd }) else { return false }
        retired[i].awaitingEnd = false
        return true
    }

    /// Retain cancelled objects so their addresses cannot be reused by a new session. Bound the
    /// history, always keeping a session macOS still reports.
    private func trimRetired() {
        let limit = 16
        guard retired.count > limit else { return }
        let live = systemSession()
        while retired.count > limit {
            guard let i = retired.firstIndex(where: { $0.object !== live && $0.object !== cancelling }) else { return }
            retired.remove(at: i)
        }
    }

    private func syncCache() {
        state.session = session != nil
    }

    private func drainPendingBegins() {
        while !pendingBegins.isEmpty {
            let next = pendingBegins.removeFirst()
            if !isRetired(next) {
                phase = .transitioning
                start(next)
            }
        }
    }

    private func finish() {
        drainPendingBegins()
        syncCache()
        phase = .idle
        transitionFinished()
    }

    private func finishIfIdle() {
        if phase == .idle {
            syncCache()
            transitionFinished()
        }
    }
}
