import XCTest
@testable import SkylineCore

/// The menu-bar panel is placed from the status item every time. A taller or shorter forecast
/// keeps the same top edge, and a close through the hotkey or the quit path leaves the session
/// clear so the next click can open.
final class DropdownPlacementTests: XCTestCase {
    /// Menu bar along the top of a 1440×900 visible frame. The status item sits on that edge.
    let visible = DropdownBox(x: 0, y: 0, width: 1440, height: 900)
    let status = DropdownBox(x: 800, y: 876, width: 48, height: 24)

    func content(_ height: Double, width: Double = 344) -> DropdownBox {
        DropdownBox(x: -50, y: -50, width: width, height: height)
    }

    func placed(_ height: Double, status: DropdownBox? = nil, visible: DropdownBox? = nil) -> DropdownBox {
        DropdownPlacement.frame(content: content(height), status: status ?? self.status, visible: visible ?? self.visible, screenTop: 900)
    }

    func testTopEdgeStaysOnTheStatusItemForEveryHeight() {
        let top = status.minY - DropdownPlacement.gap
        for height in [120.0, 344, 500, 720, 200] {
            let frame = placed(height)
            XCTAssertEqual(frame.maxY, top, accuracy: 0.001, "height \(height)")
            XCTAssertEqual(frame.height, height, accuracy: 0.001)
            XCTAssertEqual(frame.width, 344, accuracy: 0.001)
        }
    }

    func testShrinkGrowsUpwardInsteadOfLeavingAGap() {
        let tall = placed(600)
        let short = placed(400)
        XCTAssertEqual(short.maxY, tall.maxY, accuracy: 0.001)
        XCTAssertEqual(short.y, tall.y + 200, accuracy: 0.001, "the shorter panel's bottom moves up")
        XCTAssertGreaterThan(short.y, tall.y)
    }

    func testRepeatedOpensDoNotAccumulateOffset() {
        let first = placed(480)
        var heights: [Double] = []
        for i in 0..<40 {
            let height = 180 + Double((i * 53) % 540)
            heights.append(height)
            let frame = placed(height)
            XCTAssertEqual(frame.maxY, first.maxY, accuracy: 0.001, "open \(i) height \(height)")
            XCTAssertEqual(frame.height, height, accuracy: 0.001, "open \(i) kept a stale height")
            // The content's own origin is junk on purpose. It must not leak into the panel.
            XCTAssertNotEqual(frame.x, content(height).x)
        }
        let again = placed(480)
        XCTAssertEqual(again, first)
        XCTAssertEqual(heights.count, 40)
    }

    func testHorizontalCenterFollowsTheStatusItemAndClampsToTheScreen() {
        let frame = placed(400)
        XCTAssertEqual(frame.midX, status.midX, accuracy: 0.001)

        let left = DropdownBox(x: 4, y: 876, width: 30, height: 24)
        let clampedLeft = DropdownPlacement.frame(content: content(300), status: left, visible: visible, screenTop: 900)
        XCTAssertEqual(clampedLeft.x, visible.minX + DropdownPlacement.screenInset, accuracy: 0.001)

        let right = DropdownBox(x: 1400, y: 876, width: 30, height: 24)
        let clampedRight = DropdownPlacement.frame(content: content(300), status: right, visible: visible, screenTop: 900)
        XCTAssertEqual(clampedRight.maxX, visible.maxX - DropdownPlacement.screenInset, accuracy: 0.001)
        XCTAssertEqual(clampedRight.maxY, right.minY - DropdownPlacement.gap, accuracy: 0.001)
    }

    func testMissingStatusItemAnchorsToTheVisibleFrame() {
        let frame = DropdownPlacement.frame(content: content(250), status: nil, visible: visible, screenTop: 900)
        XCTAssertEqual(frame.maxY, visible.maxY - DropdownPlacement.gap, accuracy: 0.001)
        let raw = (visible.maxX - 200) - 344 / 2
        XCTAssertEqual(frame.x, raw, accuracy: 0.001)
    }

    /// What GitHub's Mac reported in the first second after launch, on a 1512×982 screen: the icon's window waits at
    /// the bottom left, then passes 15 pt below the menu bar on its way up. The dropdown used to open below the screen.
    func testAnIconNotYetInTheMenuBarDoesNotMoveTheDropdown() {
        let visible = DropdownBox(x: 0, y: 0, width: 1512, height: 951)
        func at(_ status: DropdownBox?) -> DropdownBox {
            DropdownPlacement.frame(content: content(841), status: status, visible: visible, screenTop: 982)
        }
        for early in [DropdownBox(x: 0, y: 0, width: 60, height: 30), DropdownBox(x: 1205, y: 937, width: 60, height: 30)] {
            XCTAssertFalse(DropdownPlacement.isInMenuBar(early, screenTop: 982))
            XCTAssertEqual(at(early), at(nil))
        }
        XCTAssertEqual(at(nil).maxY, 947, accuracy: 0.001)

        let placed = DropdownBox(x: 1205, y: 952, width: 60, height: 30)
        XCTAssertTrue(DropdownPlacement.isInMenuBar(placed, screenTop: 982))
        XCTAssertEqual(at(placed).midX, placed.midX, accuracy: 0.001)
        XCTAssertEqual(at(placed).maxY, 948, accuracy: 0.001)
    }

    /// A lower display to the left of the main one, and a menu bar that hides itself, where the visible frame
    /// is the whole screen.
    func testOtherScreensAndAHiddenMenuBarStillCountAsTheMenuBar() {
        let second = DropdownBox(x: -1920, y: -200, width: 1920, height: 1049)
        let onSecond = DropdownBox(x: -300, y: 850, width: 60, height: 30)
        let frame = DropdownPlacement.frame(content: content(400), status: onSecond, visible: second, screenTop: 880)
        XCTAssertEqual(frame.maxY, 846, accuracy: 0.001)
        XCTAssertEqual(frame.midX, onSecond.midX, accuracy: 0.001)

        let whole = DropdownBox(x: 0, y: 0, width: 1512, height: 982)
        for y in [952.0, 982] {
            let status = DropdownBox(x: 1205, y: y, width: 60, height: 30)
            let frame = DropdownPlacement.frame(content: content(400), status: status, visible: whole, screenTop: 982)
            XCTAssertEqual(frame.midX, status.midX, accuracy: 0.001)
            XCTAssertEqual(frame.maxY, y - DropdownPlacement.gap, accuracy: 0.001)
        }
    }

    func testClickWhileTheMainWindowIsOpenCanOpenAgainAfterResign() {
        // Click begins the session and shows the panel. The main window then takes key
        // (userClose). That has to cancel the session. The next click begins a new one.
        var state = DropdownPresentation.closed
        let (opened, show) = DropdownPresentation.handle(state, .sessionBegan, panelVisible: false)
        state = opened
        XCTAssertEqual(show, [.show])
        XCTAssertTrue(state.open)
        XCTAssertTrue(state.session)

        let (closed, dismiss) = DropdownPresentation.handle(state, .userClose, panelVisible: true)
        state = closed
        XCTAssertEqual(dismiss, [.hide, .cancelSession])
        XCTAssertEqual(state, .closed)

        let (again, reshow) = DropdownPresentation.handle(state, .sessionBegan, panelVisible: false)
        XCTAssertEqual(reshow, [.show])
        XCTAssertEqual(again, DropdownPresentation(open: true, session: true))
    }

    func testHotkeyAndQuitLeaveTheNextOpenWorking() {
        var state = DropdownPresentation(open: true, session: true)
        let (byHotkey, hotkeyCommands) = DropdownPresentation.handle(state, .hotkey, panelVisible: true)
        XCTAssertEqual(hotkeyCommands, [.hide, .cancelSession])
        XCTAssertEqual(byHotkey, .closed)

        state = DropdownPresentation(open: true, session: true)
        let (byQuit, quitCommands) = DropdownPresentation.handle(state, .userClose, panelVisible: true)
        XCTAssertEqual(quitCommands, [.hide, .cancelSession])
        XCTAssertEqual(byQuit, .closed)

        // ⌘Q with the panel already ordered out still has to cancel a session that survived.
        let (stuck, repair) = DropdownPresentation.handle(
            DropdownPresentation(open: false, session: true), .userClose, panelVisible: false)
        XCTAssertEqual(repair, [.cancelSession])
        XCTAssertEqual(stuck, .closed)

        let (opened, commands) = DropdownPresentation.handle(.closed, .hotkey, panelVisible: false)
        XCTAssertEqual(commands, [.show])
        XCTAssertEqual(opened, DropdownPresentation(open: true, session: false))
        let (shut, shutCommands) = DropdownPresentation.handle(opened, .hotkey, panelVisible: true)
        XCTAssertEqual(shutCommands, [.hide])
        XCTAssertEqual(shut, .closed)
    }

    func testStatusClickClosesAPanelTheHotkeyOpened() {
        let opened = DropdownPresentation(open: true, session: false)
        let (closed, commands) = DropdownPresentation.handle(opened, .sessionBegan, panelVisible: true)
        XCTAssertEqual(commands, [.hide, .cancelSession])
        XCTAssertEqual(closed, .closed)
    }

    func testSessionBeganWhileThatSessionIsShowingReanchors() {
        let open = DropdownPresentation(open: true, session: true)
        let (next, commands) = DropdownPresentation.handle(open, .sessionBegan, panelVisible: true)
        XCTAssertEqual(commands, [.show])
        XCTAssertEqual(next, open)
    }

    func testHotkeyClearsAStuckSessionBeforeShowing() {
        let stuck = DropdownPresentation(open: false, session: true)
        let (next, commands) = DropdownPresentation.handle(stuck, .hotkey, panelVisible: false)
        XCTAssertEqual(commands, [.cancelSession, .show])
        XCTAssertEqual(next, DropdownPresentation(open: true, session: false))
    }

    func testSystemEndHidesWithoutCancelling() {
        let open = DropdownPresentation(open: true, session: true)
        let (closed, commands) = DropdownPresentation.handle(open, .sessionEnded, panelVisible: true)
        XCTAssertEqual(commands, [.hide])
        XCTAssertEqual(closed, .closed)
        let (already, none) = DropdownPresentation.handle(.closed, .sessionEnded, panelVisible: false)
        XCTAssertEqual(none, [])
        XCTAssertEqual(already, .closed)
    }

    func testSecondClickOnTheIconClosesAndTheOpeningClickDoesNot() {
        // The opening click: pressed at 10.00, the panel appears at 10.05, released at 10.12.
        var press = DropdownIconPress()
        press.shown(at: 10.05)
        XCTAssertFalse(press.mouseUp(onIcon: true), "releasing the click that opened it")
        // The same click again, but its press is delivered after the panel appeared.
        press.shown(at: 10.05)
        press.mouseDown(at: 10.00, onIcon: true)
        XCTAssertFalse(press.mouseUp(onIcon: true), "a late event is still the opening click")

        press.mouseDown(at: 11.5, onIcon: true)
        XCTAssertTrue(press.mouseUp(onIcon: true), "the second click closes")
        XCTAssertFalse(press.mouseUp(onIcon: true), "one release closes once")
    }

    func testReopeningFromTheIconStaysOpen() {
        // Open, close from the icon, open again. The third click's press arrives while nothing is open,
        // and its release arrives just after the panel appears. That release must not close it.
        var press = DropdownIconPress()
        press.shown(at: 1.0)
        press.mouseDown(at: 2.0, onIcon: true)
        XCTAssertTrue(press.mouseUp(onIcon: true))
        press.hidden()
        press.mouseDown(at: 3.0, onIcon: true)
        press.shown(at: 3.02)
        XCTAssertFalse(press.mouseUp(onIcon: true), "the click that reopened it")
        press.mouseDown(at: 4.0, onIcon: true)
        XCTAssertTrue(press.mouseUp(onIcon: true), "the next click closes")
    }

    func testOnlyAWholeClickOnTheIconCloses() {
        var press = DropdownIconPress()
        press.shown(at: 1)
        press.mouseDown(at: 2, onIcon: true)
        XCTAssertFalse(press.mouseUp(onIcon: false), "dragged off the icon")
        press.mouseDown(at: 3, onIcon: false)
        XCTAssertFalse(press.mouseUp(onIcon: true), "pressed somewhere else")
        press.mouseDown(at: 4, onIcon: true)
        press.hidden()
        XCTAssertFalse(press.mouseUp(onIcon: true), "already closed another way")
        press.mouseDown(at: 5, onIcon: true)
        XCTAssertFalse(press.mouseUp(onIcon: true), "nothing is open")
    }

    func testIconIncludesTheTopEdgeOfTheScreen() {
        XCTAssertTrue(DropdownIconPress.isOnIcon(x: 820, y: 900, status: status), "pointer pushed against the top")
        XCTAssertTrue(DropdownIconPress.isOnIcon(x: 800, y: 876, status: status))
        XCTAssertFalse(DropdownIconPress.isOnIcon(x: 799, y: 890, status: status))
        XCTAssertFalse(DropdownIconPress.isOnIcon(x: 820, y: 875, status: status))
    }
}

private final class FakeExpandedSession {}

@MainActor
private final class DropdownHarness {
    enum Cancellation { case synchronous, delayed, never }

    let lifecycle = DropdownLifecycle<FakeExpandedSession>()
    var system: FakeExpandedSession?
    var visible = false
    var monitor = false
    var monitorInstalls = 0
    var hides = 0
    var showSucceeds = true
    var cancellation = Cancellation.synchronous
    var cancelled: [FakeExpandedSession] = []
    var delayedEnds: [FakeExpandedSession] = []
    var duringShow: (() -> Void)?
    var transitions = 0

    init() {
        lifecycle.systemSession = { [unowned self] in system }
        lifecycle.isPanelVisible = { [unowned self] in visible }
        lifecycle.showPanel = { [unowned self] in
            guard showSucceeds else { return false }
            // The nested close may happen before the window is ordered in; the window still
            // becomes visible before show returns.
            let action = duringShow
            duringShow = nil
            visible = true
            action?()
            visible = true
            return true
        }
        lifecycle.hidePanel = { [unowned self] in
            hides += 1
            visible = false
            lifecycle.perform(.userClose) // hiding resigns key
        }
        lifecycle.cancelSession = { [unowned self] session in
            cancelled.append(session)
            switch cancellation {
            case .synchronous:
                if system === session { system = nil }
                lifecycle.systemDidEnd()
            case .delayed:
                delayedEnds.append(session)
            case .never:
                if system === session { system = nil }
            }
        }
        lifecycle.panelShown = { [unowned self] in
            if !monitor { monitorInstalls += 1 }
            monitor = true
        }
        lifecycle.panelHidden = { [unowned self] in monitor = false }
        lifecycle.transitionFinished = { [unowned self] in transitions += 1 }
    }

    @discardableResult
    func open() -> FakeExpandedSession {
        let session = FakeExpandedSession()
        system = session
        lifecycle.begin(session)
        return session
    }

    func endBySystem() {
        system = nil
        lifecycle.systemDidEnd()
    }

    func deliverDelayedEnd() {
        guard !delayedEnds.isEmpty else { return }
        let ended = delayedEnds.removeFirst()
        if system === ended { system = nil }
        lifecycle.systemDidEnd()
    }
}

@MainActor
final class DropdownLifecycleTests: XCTestCase {
    func testRetainsTheSessionDeliveredByTheDelegate() {
        let h = DropdownHarness()
        let session = FakeExpandedSession()
        // The delegate's object is retained even if the status item getter does not return it.
        h.lifecycle.begin(session)
        XCTAssertTrue(h.lifecycle.session === session)
        XCTAssertTrue(h.visible)
        XCTAssertTrue(h.monitor)

        h.lifecycle.perform(.userClose)
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === session)
        XCTAssertNil(h.lifecycle.session)
        XCTAssertFalse(h.visible)
        XCTAssertFalse(h.monitor)
    }

    func testResignKeyDuringShowHidesAndCancelsWithoutInstallingMonitor() {
        let h = DropdownHarness()
        h.duringShow = { [unowned h] in h.lifecycle.perform(.userClose) }
        let a = h.open()

        XCTAssertFalse(h.visible)
        XCTAssertFalse(h.monitor)
        XCTAssertEqual(h.monitorInstalls, 0)
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
        XCTAssertNil(h.lifecycle.session)
        XCTAssertEqual(h.lifecycle.state, .closed)

        h.lifecycle.perform(.userClose)
        h.lifecycle.reconcile()
        XCTAssertEqual(h.cancelled.count, 1)

        let b = h.open()
        XCTAssertTrue(h.visible)
        XCTAssertTrue(h.lifecycle.session === b)
    }

    func testSystemEndDuringShowHidesWithoutCancelling() {
        let h = DropdownHarness()
        h.duringShow = { [unowned h] in h.endBySystem() }
        h.open()

        XCTAssertFalse(h.visible)
        XCTAssertEqual(h.monitorInstalls, 0)
        XCTAssertFalse(h.monitor)
        XCTAssertTrue(h.cancelled.isEmpty)
        XCTAssertNil(h.lifecycle.session)
        XCTAssertEqual(h.lifecycle.state, .closed)
    }

    func testNestedResignKeyDuringCloseIsIgnored() {
        let h = DropdownHarness()
        h.cancellation = .delayed
        let a = h.open()
        h.lifecycle.perform(.userClose)

        XCTAssertEqual(h.hides, 1)
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
        XCTAssertFalse(h.visible)
        XCTAssertFalse(h.monitor)

        h.lifecycle.perform(.userClose)
        XCTAssertEqual(h.hides, 1)
        XCTAssertEqual(h.cancelled.count, 1)
    }

    func testSynchronousCancellationDoesNotCloseTheHotkeyPanel() {
        let h = DropdownHarness()
        let a = h.open()
        h.visible = false // the panel disappeared, leaving its session
        h.lifecycle.perform(.hotkey)

        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
        XCTAssertTrue(h.visible)
        XCTAssertTrue(h.monitor)
        XCTAssertNil(h.lifecycle.session)

        h.lifecycle.perform(.hotkey)
        XCTAssertFalse(h.visible)
        XCTAssertEqual(h.cancelled.count, 1)
    }

    func testDelayedCancellationDoesNotCloseTheHotkeyPanel() {
        let h = DropdownHarness()
        h.cancellation = .delayed
        h.open()
        h.visible = false
        h.lifecycle.perform(.hotkey)
        XCTAssertTrue(h.visible)

        h.deliverDelayedEnd()
        XCTAssertTrue(h.visible, "the delayed end belongs to the cancelled session")
        XCTAssertTrue(h.monitor)
        XCTAssertEqual(h.cancelled.count, 1)
    }

    func testDelayedOldEndDoesNotAffectANewSession() {
        let h = DropdownHarness()
        h.cancellation = .delayed
        let a = h.open()
        h.lifecycle.perform(.userClose)
        let b = h.open()

        h.deliverDelayedEnd()
        XCTAssertTrue(h.visible)
        XCTAssertTrue(h.monitor)
        XCTAssertTrue(h.lifecycle.session === b)
        XCTAssertTrue(h.lifecycle.state.session)

        h.lifecycle.perform(.userClose)
        XCTAssertEqual(h.cancelled.count, 2)
        XCTAssertTrue(h.cancelled[0] === a)
        XCTAssertTrue(h.cancelled[1] === b)
        XCTAssertFalse(h.visible)
    }

    func testCancellationWithNoCallbackDoesNotSwallowALaterSystemEnd() {
        let h = DropdownHarness()
        h.cancellation = .never
        let a = h.open()
        h.lifecycle.perform(.userClose)
        XCTAssertNil(h.lifecycle.session)

        let b = h.open()
        XCTAssertTrue(h.lifecycle.session === b)
        h.endBySystem()

        XCTAssertFalse(h.visible)
        XCTAssertFalse(h.monitor)
        XCTAssertNil(h.lifecycle.session)
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
    }

    func testFailedShowCancelsTheSessionOnce() {
        let h = DropdownHarness()
        h.cancellation = .never
        h.showSucceeds = false
        let a = h.open()

        XCTAssertFalse(h.visible)
        XCTAssertFalse(h.monitor)
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
        XCTAssertNil(h.lifecycle.session)
        XCTAssertEqual(h.lifecycle.state, .closed)

        h.lifecycle.reconcile()
        XCTAssertEqual(h.cancelled.count, 1)
    }

    func testCloseCancelsLiveSessionWhenCachedFlagIsFalse() {
        let h = DropdownHarness()
        let a = h.open()
        h.lifecycle.state.session = false
        h.lifecycle.perform(.userClose)
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
        XCTAssertFalse(h.visible)

        // A live session that the status item reports, without a delivered begin callback.
        let b = FakeExpandedSession()
        h.system = b
        h.lifecycle.state = .closed
        h.lifecycle.perform(.userClose)
        XCTAssertEqual(h.cancelled.count, 2)
        XCTAssertTrue(h.cancelled.last === b)
    }

    func testReconciliationCancelsASessionLeftBehindByThePanel() {
        let h = DropdownHarness()
        h.cancellation = .never
        let a = h.open()
        h.visible = false
        h.lifecycle.state = .closed

        h.lifecycle.reconcile()
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
        XCTAssertFalse(h.monitor)
        XCTAssertNil(h.lifecycle.session)

        let b = h.open()
        h.lifecycle.reconcile()
        XCTAssertTrue(h.visible)
        XCTAssertTrue(h.lifecycle.session === b)
        XCTAssertEqual(h.cancelled.count, 1)
    }

    func testClosedIconClickRecoversAStaleSessionWithoutCancellingTwice() {
        let h = DropdownHarness()
        h.cancellation = .delayed
        let a = h.open()
        h.visible = false
        h.lifecycle.state = .closed

        XCTAssertTrue(h.lifecycle.hasStaleSession)
        XCTAssertTrue(h.lifecycle.recoverClosedClick())
        XCTAssertTrue(h.lifecycle.recoverClosedClick(), "macOS has not cleared the session yet")
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)

        h.deliverDelayedEnd()
        XCTAssertFalse(h.lifecycle.hasStaleSession)
        XCTAssertFalse(h.lifecycle.recoverClosedClick())

        let b = h.open()
        XCTAssertFalse(h.lifecycle.recoverClosedClick(), "an open panel is not stale")
        XCTAssertTrue(h.lifecycle.session === b)
        XCTAssertEqual(h.cancelled.count, 1)
    }

    func testStatusClickClosesHotkeyPanelAndCancelsItsNewSession() {
        let h = DropdownHarness()
        h.lifecycle.perform(.hotkey)
        XCTAssertTrue(h.visible)
        let a = h.open()
        XCTAssertFalse(h.visible)
        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
    }

    func testNewSessionBeginningDuringCloseOpensAfterTheClose() {
        let h = DropdownHarness()
        let a = h.open()
        let b = FakeExpandedSession()
        h.lifecycle.hidePanel = { [unowned h] in
            h.visible = false
            h.system = b
            h.lifecycle.begin(b)
        }
        h.lifecycle.perform(.userClose)

        XCTAssertEqual(h.cancelled.count, 1)
        XCTAssertTrue(h.cancelled.first === a)
        XCTAssertTrue(h.lifecycle.session === b)
        XCTAssertTrue(h.visible)
        XCTAssertTrue(h.monitor)
    }
}
