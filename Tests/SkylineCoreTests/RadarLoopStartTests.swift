import XCTest
@testable import SkylineCore

/// Opening the big radar map loads its frames, then starts the loop. Closed in between, the map was gone but the
/// loop still started, and played on in the small one.
final class RadarLoopStartTests: XCTestCase {
    private func starts(cancelled: Bool = false, isPanel: Bool = false, expanded: Bool = true, frames: Int = 12) -> Bool {
        RadarPolicy.startsLoop(cancelled: cancelled, isPanel: isPanel, expanded: expanded, frameCount: frames)
    }

    func testTheBigMapStartsPlayingOnceItsFramesAreIn() {
        XCTAssertTrue(starts())
        XCTAssertTrue(starts(frames: 2))
    }

    func testAMapClosedWhileItLoadedDoesNot() {
        XCTAssertFalse(starts(expanded: false), "closed, and its load has only now finished")
        XCTAssertFalse(starts(cancelled: true), "its view is gone")
        XCTAssertFalse(starts(cancelled: true, expanded: false))
    }

    func testThePanelWaitsForPlay() {
        XCTAssertFalse(starts(isPanel: true))
        XCTAssertFalse(starts(isPanel: true, expanded: false))
    }

    func testThereHasToBeSomethingToPlay() {
        XCTAssertFalse(starts(frames: 0), "the load failed")
        XCTAssertFalse(starts(frames: 1))
    }
}
