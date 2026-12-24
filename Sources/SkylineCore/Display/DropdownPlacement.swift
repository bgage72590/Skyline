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

/// `cancel()` on an expanded-interface session delivers `sessionEnded`. That callback is the
/// session we just cancelled, not the user closing the panel a second time. Counting our own
/// cancels keeps a hotkey-open that had to clear a stuck session from immediately hiding again,
/// and still delivers a later real end.
public struct DropdownEndGate: Equatable, Sendable {
    public private(set) var pendingOwnEnds: Int

    public init(pendingOwnEnds: Int = 0) {
        self.pendingOwnEnds = pendingOwnEnds
    }

    public static let idle = DropdownEndGate()

    public enum Result: Equatable, Sendable {
        case ignore
        case deliver
    }

    public mutating func noteOwnCancel() {
        pendingOwnEnds += 1
    }

    public mutating func receiveSystemEnd() -> Result {
        if pendingOwnEnds > 0 {
            pendingOwnEnds -= 1
            return .ignore
        }
        return .deliver
    }
}
