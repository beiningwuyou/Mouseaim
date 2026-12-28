import XCTest
@testable import MacMouseCore

final class DesktopSwipeTests: XCTestCase {
    private let engine = MouseGestureEngine()
    private var config: MacMouseConfiguration = {
        var value = MacMouseConfiguration.default
        value.keys[.middle]?.hold = "none"
        return value
    }()
    private let context = AppExecutionContext(bundleIdentifier: "com.apple.finder")
    private let origin = Point2D(x: 0, y: 0)

    @discardableResult
    private func press() -> [GestureEngineOutput] {
        engine.handleMouseDown(button: .middle, at: origin, nowMs: 0, config: config, appContext: context)
    }

    @discardableResult
    private func move(_ dx: Double, _ dy: Double = 0) -> [GestureEngineOutput] {
        engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: dx, y: dy), config: config, appContext: context)
    }

    private func up(_ dx: Double, _ dy: Double = 0) -> [GestureEngineOutput] {
        engine.handleMouseUp(button: .middle, at: Point2D(x: dx, y: dy), config: config, appContext: context)
    }

    func testDefaultMiddleDragCancelsPanelAndSuppressesVerticalMotion() throws {
        config = .default
        XCTAssertEqual(config.panelTriggerButton, .middle)
        guard case let .scheduleHoldTimer(token, _) = press().first else { return XCTFail() }
        XCTAssertEqual(move(9), [.cancelHoldTimer(token: token), .spaceSwipe(phase: .began, displacement: 9), .consume])
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        XCTAssertEqual(up(54), [.spaceSwipe(phase: .ended, displacement: 54), .consume])
        guard case let .scheduleHoldTimer(second, _) = press().first else { return XCTFail() }
        XCTAssertEqual(move(0, -40), [.cancelHoldTimer(token: second), .consume])
        XCTAssertEqual(up(0, -40), [.consume])
    }

    func testMiddleClickAndBothDirectionsWithoutHold() {
        XCTAssertEqual(config.binding(for: .middle).action(for: .left), "prev")
        XCTAssertEqual(config.binding(for: .middle).action(for: .right), "next")
        XCTAssertEqual(press(), [.consume])
        XCTAssertEqual(up(0), [.replayNativeClick(button: .middle, location: origin), .consume])
        for sign: Double in [-1, 1] {
            XCTAssertEqual(press(), [.consume])
            XCTAssertEqual(move(6 * sign), [.spaceSwipe(phase: .began, displacement: 6 * sign), .consume])
            XCTAssertEqual(move(70 * sign, 99), [.spaceSwipe(phase: .changed, displacement: 70 * sign), .consume])
            XCTAssertEqual(up(100 * sign), [.spaceSwipe(phase: .ended, displacement: 100 * sign), .consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testFirstMotionCancelsExplicitHoldBeforeLongDragThreshold() {
        config.keys[.middle]?.hold = "prev"
        guard case let .scheduleHoldTimer(token, _) = press().first else { return XCTFail() }
        XCTAssertEqual(move(8), [.cancelHoldTimer(token: token), .spaceSwipe(phase: .began, displacement: 8), .consume])
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        XCTAssertEqual(move(0), [.spaceSwipe(phase: .changed, displacement: 0), .consume])
        XCTAssertEqual(up(0), [.spaceSwipe(phase: .ended, displacement: 0), .consume])
    }

    func testSlowPanDoesNotAccidentallyFirePreviousDesktopOrClick() {
        config.keys[.middle]?.drag = "pan"
        config.keys[.middle]?.hold = "prev"
        guard case let .scheduleHoldTimer(token, _) = press().first else { return XCTFail() }
        XCTAssertEqual(move(10), [.cancelHoldTimer(token: token), .consume])
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        XCTAssertEqual(up(2), [.consume])
        press()
        XCTAssertEqual(move(40), [.cancelHoldTimer(token: token + 1), .panDelta(dx: 40, dy: 0), .consume])
    }

    func testVerticalGesturesIgnoreOldBindings() {
        config.keys[.middle]?.up = "custom"
        press()
        XCTAssertEqual(move(0, -10), [.consume])
        XCTAssertEqual(up(0, -10), [.consume])
        for dy in [-24.0, 24.0] {
            press()
            XCTAssertEqual(move(0, dy), [.consume])
            XCTAssertEqual(up(12, dy), [.consume])
        }
    }

    func testInitiallyDiagonalMovementCanCancelVertically() {
        for dy in [-60.0, 60.0] {
            press()
            // A slight horizontal lead in the initial jitter must not start a desktop swipe.
            XCTAssertEqual(move(7, dy / 10), [.consume])
            XCTAssertEqual(move(9, dy), [.consume])
            XCTAssertEqual(up(9, dy), [.consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testDiagonalJitterCanResolveToHorizontalAndRetainFullDisplacement() {
        for sign: Double in [-1, 1] {
            press()
            XCTAssertEqual(move(sign * 6, 7), [.consume])
            XCTAssertEqual(move(sign * 24, 7), [.spaceSwipe(phase: .began, displacement: sign * 24), .consume])
            XCTAssertEqual(move(sign * 44, 70), [.spaceSwipe(phase: .changed, displacement: sign * 44), .consume])
            XCTAssertEqual(up(sign * 50, 95), [.spaceSwipe(phase: .ended, displacement: sign * 50), .consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testUnresolvedDiagonalReleaseCannotTriggerClickOrHold() {
        config.keys[.middle]?.hold = "panel"
        guard case let .scheduleHoldTimer(token, _) = press().first else { return XCTFail() }
        XCTAssertEqual(move(7, -7), [.cancelHoldTimer(token: token), .consume])
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        XCTAssertEqual(up(7, -7), [.consume])
        XCTAssertEqual(engine.state, .idle)
        guard case let .scheduleHoldTimer(next, _) = press().first else { return XCTFail() }
        XCTAssertEqual(up(-7, 7), [.cancelHoldTimer(token: next), .consume])
        XCTAssertEqual(engine.state, .idle)
    }

    func testQuickReleaseWithNoMoveEventNeverReplaysClick() {
        press()
        XCTAssertEqual(up(-105), [.spaceSwipe(phase: .began, displacement: -105),
                                  .spaceSwipe(phase: .ended, displacement: -105), .consume])
    }

    func testInterruptionCancelsExactlyOnceAndNeverSendsAKey() {
        press()
        move(100)
        XCTAssertEqual(engine.reset(), [.spaceSwipe(phase: .cancelled, displacement: 100)])
        XCTAssertTrue(engine.reset().isEmpty)
        press()
        move(-60)
        let other = AppExecutionContext(bundleIdentifier: "com.apple.Safari")
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: origin, config: config, appContext: other),
                       [.spaceSwipe(phase: .cancelled, displacement: -60), .consume])
        XCTAssertEqual(engine.state, .idle)
        config.rules[0].gestureEnabled = false
        XCTAssertEqual(press(), [.passThrough])
    }

    func testMotionDistanceFlickReversalAndPause() {
        var motion = DesktopSwipeMotion(pageWidth: 1800)
        XCTAssertEqual(motion.update(displacement: -36, time: 0), -0.02, accuracy: 0.0001)
        motion.update(displacement: -216, time: 0.04)
        XCTAssertTrue(motion.shouldSwitch)
        XCTAssertEqual(motion.releaseVelocity, -0.9, accuracy: 0.0001)
        motion.update(displacement: -216, time: 0.3)
        XCTAssertFalse(motion.shouldSwitch)
        XCTAssertEqual(motion.releaseVelocity, 0)
        motion.update(displacement: 645, time: 0.6)
        XCTAssertTrue(motion.shouldSwitch)
        XCTAssertEqual(motion.releaseVelocity, 0)
        motion.update(displacement: 510, time: 0.65)
        XCTAssertFalse(motion.shouldSwitch)
        XCTAssertEqual(motion.releaseVelocity, 0)
        motion.update(displacement: -5, time: 0.67)
        XCTAssertFalse(motion.shouldSwitch)
        XCTAssertLessThan(abs(motion.update(displacement: 4000, time: 1)), 1)
    }

    func testSameMovementOnTwoDisplaysAndPreview() {
        for width in [490.0, 1863, 3503] {
            var motion = DesktopSwipeMotion(pageWidth: width)
            XCTAssertEqual(motion.update(displacement: width * 0.2, time: 0), 0.2, accuracy: 0.00001)
            XCTAssertFalse(motion.shouldSwitch)
            motion.update(displacement: width * 0.25, time: 1)
            XCTAssertTrue(motion.shouldSwitch)
            XCTAssertEqual(motion.releaseVelocity, 0)
        }
    }

    func testShortHighVelocityMovementCannotFlashPastADesktop() {
        for width in [1863.0, 3503] {
            var motion = DesktopSwipeMotion(pageWidth: width)
            motion.update(displacement: 6, time: 0)
            for (i, distance) in [32.0, 90, 128].enumerated() {
                motion.update(displacement: distance, time: Double(i + 1) * 0.007)
                XCTAssertFalse(motion.shouldSwitch)
            }
            XCTAssertLessThan(motion.progress, 0.07)
        }
    }

    func testSpeedSettingRoundTripAndOldBindingCompatibility() throws {
        let existing = KeyBinding(click: "native", drag: "spaces")
        let data = try JSONEncoder().encode(existing)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("swipeSpeedPercent"))
        var restored = try JSONDecoder().decode(KeyBinding.self, from: data)
        XCTAssertEqual(restored.desktopSpeed, 100)
        restored.desktopSpeed = 60
        let adjusted = try JSONDecoder().decode(KeyBinding.self, from: JSONEncoder().encode(restored))
        var motion = DesktopSwipeMotion(pageWidth: 2000, speedPercent: adjusted.desktopSpeed)
        XCTAssertEqual(motion.update(displacement: 500, time: 0), 0.15, accuracy: 0.00001)
        XCTAssertFalse(motion.shouldSwitch)
        restored.desktopSpeed = 100
        XCTAssertEqual(restored, existing)
    }

    func testSuppressedCursorAtEdgeAndDevicesWithoutDeltas() {
        var tracker = DesktopDragTracker(origin: origin)
        for _ in 1...24 { _ = tracker.move(location: origin, dx: -5, dy: 0) }
        XCTAssertEqual(tracker.release(location: origin).x, -120)
        _ = tracker.move(location: origin, dx: 120, dy: 0)
        XCTAssertEqual(tracker.release(location: origin), origin)
        var absolute = DesktopDragTracker(origin: origin)
        let location = Point2D(x: 93, y: 20)
        XCTAssertEqual(absolute.move(location: location, dx: 0, dy: 0), location)
        XCTAssertEqual(absolute.release(location: location), location)
    }
}
