import CoreGraphics
import XCTest
@testable import MacMouseCore

final class WindowSnapTests: XCTestCase {
    private let origin = CGPoint(x: 200, y: 200)
    private let window = CGRect(x: 100, y: 100, width: 900, height: 600)

    func testDistanceBandTracksTheShorterSideAndClampsAtBothEnds() {
        let small = WindowSnap(origin: origin, window: .init(x: 140, y: 140, width: 200, height: 320))
        let normal = WindowSnap(origin: origin, window: window)
        let large = WindowSnap(origin: origin, window: .init(x: 0, y: 0, width: 3440, height: 1440))
        XCTAssertEqual(small.threshold, 55)
        XCTAssertEqual(normal.threshold, 72)
        XCTAssertEqual(normal.upperThreshold, 120)
        XCTAssertEqual(large.threshold, 110)
    }

    func testBriefPauseAndJitterThenDragToReleaseOnce() throws {
        var snap = WindowSnap(origin: origin, window: window)
        let p = CGPoint(x: 264, y: 248) // 80pt diagonal
        XCTAssertFalse(snap.update(to: p, now: 10))
        let deadline = try XCTUnwrap(snap.pendingDeadline)
        XCTAssertEqual(deadline, 10.160, accuracy: 0.00001)
        XCTAssertFalse(snap.update(to: CGPoint(x: 266, y: 247), now: 10.159))
        XCTAssertEqual(snap.pendingDeadline, deadline)
        XCTAssertTrue(snap.update(to: p, now: deadline))
        XCTAssertNil(snap.pendingDeadline)
        XCTAssertTrue(snap.update(to: CGPoint(x: 287, y: 248), now: 10.20))
        XCTAssertFalse(snap.update(to: CGPoint(x: 288, y: 248), now: 10.21))
        XCTAssertFalse(snap.update(to: p, now: 11))
        XCTAssertFalse(snap.update(to: p, now: 12))
        XCTAssertNil(snap.pendingDeadline)
    }

    func testMotionRestartsDwellAndAnOldWakeupCannotSnap() throws {
        var snap = WindowSnap(origin: origin, window: window)
        let p = CGPoint(x: 272, y: 212)
        let q = CGPoint(x: 287, y: 217)
        snap.update(to: p, now: 1)
        let first = try XCTUnwrap(snap.pendingDeadline)
        snap.update(to: q, now: 1.14)
        let second = try XCTUnwrap(snap.pendingDeadline)
        XCTAssertGreaterThan(second, first)
        XCTAssertFalse(snap.update(to: q, now: first))
        XCTAssertTrue(snap.update(to: q, now: second))
    }

    func testSmallAndLargeSelectionsStayFreeAndCanReturnToBand() {
        var snap = WindowSnap(origin: origin, window: window)
        let inside = CGPoint(x: 264, y: 248)
        for (i, p) in [CGPoint(x: 220, y: 220), CGPoint(x: 850, y: 450)].enumerated() {
            let t = Double(i * 2)
            XCTAssertFalse(snap.update(to: inside, now: t))
            XCTAssertNotNil(snap.pendingDeadline)
            XCTAssertFalse(snap.update(to: p, now: t + 0.03))
            XCTAssertNil(snap.pendingDeadline)
            XCTAssertFalse(snap.update(to: p, now: t + 1))
        }
        XCTAssertFalse(snap.update(to: inside, now: 4))
        XCTAssertTrue(snap.update(to: inside, now: 4.2))
    }

    func testCannotAttachAfterStartingOrMovingOutsideTheWindow() {
        let outside = CGPoint(x: 99, y: 170)
        let inside = CGPoint(x: 168, y: 120)
        var fromOutside = WindowSnap(origin: outside, window: window)
        XCTAssertFalse(fromOutside.update(to: inside, now: 0))
        XCTAssertNil(fromOutside.pendingDeadline)

        for pause in [false, true] {
            var snap = WindowSnap(origin: origin, window: window)
            let nearEdge = CGPoint(x: 104, y: 170)
            snap.update(to: nearEdge, now: 0)
            if pause { XCTAssertTrue(snap.update(to: nearEdge, now: 0.2)) }
            XCTAssertFalse(snap.update(to: outside, now: 0.24))
            XCTAssertFalse(snap.update(to: nearEdge, now: 0.30))
            XCTAssertNil(snap.pendingDeadline)
        }
    }

    func testGlobalCoordinatesOnNegativeAndSpanningDisplays() {
        for x: CGFloat in [-1400, -400] {
            let frame = CGRect(x: x, y: -320, width: 800, height: 500)
            var snap = WindowSnap(origin: CGPoint(x: frame.midX - 40, y: -50), window: frame)
            let p = CGPoint(x: frame.midX + 40, y: -90)
            XCTAssertFalse(snap.update(to: p, now: 1))
            XCTAssertTrue(snap.update(to: p, now: 1.2))
        }
    }
}
