import XCTest
@testable import MacMouseCore

final class MiddleButtonGestureTests: XCTestCase {
    private let engine = MouseGestureEngine()
    private let origin = Point2D(x: 500, y: 350)
    private let app = AppExecutionContext(bundleIdentifier: "com.apple.Safari")
    private var config: MacMouseConfiguration = {
        var value = MacMouseConfiguration.default
        value.keys[.middle] = KeyBinding(click: "copy", hold: "clipboard", drag: "spaces",
                                         left: "back", right: "forward")
        return value
    }()

    @discardableResult
    private func press() -> [GestureEngineOutput] {
        engine.handleMouseDown(button: .middle, at: origin, nowMs: 1000, config: config, appContext: app)
    }

    private func move(_ x: Double, _ y: Double = 0) -> [GestureEngineOutput] {
        engine.handleMouseMovedOrDragged(button: .middle, at: .init(x: origin.x + x, y: origin.y + y),
                                         config: config, appContext: app)
    }

    private func release(_ x: Double = 0, _ y: Double = 0, elapsed: Double = 100) -> [GestureEngineOutput] {
        engine.handleMouseUp(button: .middle, at: .init(x: origin.x + x, y: origin.y + y),
                             config: config, appContext: app, nowMs: 1000 + elapsed)
    }

    func testEachGestureFiresOnlyItsOwnAction() {
        guard case let .scheduleHoldTimer(click, _) = press().first else { return XCTFail() }
        XCTAssertEqual(release(), [.cancelHoldTimer(token: click), .executeAction(actionID: "copy", context: .browser), .consume])
        XCTAssertEqual(engine.handleHoldTimerFired(token: click, config: config), [])

        guard case let .scheduleHoldTimer(hold, _) = press().first else { return XCTFail() }
        XCTAssertEqual(engine.handleHoldTimerFired(token: hold, config: config), [.executeAction(actionID: "clipboard", context: .browser)])
        XCTAssertEqual(move(60), [.consume])
        XCTAssertEqual(release(65, elapsed: 600), [.consume])

        for (dx, action) in [(-42.0, "back"), (42.0, "forward")] {
            guard case let .scheduleHoldTimer(token, _) = press().first else { return XCTFail() }
            XCTAssertEqual(move(dx / 4), [.cancelHoldTimer(token: token), .consume])
            XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: config), [])
            XCTAssertEqual(move(dx), [.consume])
            XCTAssertEqual(release(dx, 5), [.executeAction(actionID: action, context: .browser), .consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    private func armHoldUp() {
        guard case let .scheduleHoldTimer(token, delay) = press().first else {
            return XCTFail("A middle-button hold with an upward action needs a timer")
        }
        XCTAssertEqual(delay, config.preferences.holdDelayMs)
        XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: config), [])
    }

    func testHoldUpDefersOrdinaryHoldAndFiresOnlyTheChosenActionOnRelease() {
        config.keys[.middle]?.holdUp = "paste"
        armHoldUp()
        XCTAssertEqual(release(elapsed: 600), [.executeAction(actionID: "clipboard", context: .browser), .consume])
        armHoldUp()
        XCTAssertEqual(move(4, -65), [.consume])
        XCTAssertEqual(release(4, -65, elapsed: 600), [.executeAction(actionID: "paste", context: .browser), .consume])
        XCTAssertEqual(engine.state, .idle)
        XCTAssertEqual(release(4, -65, elapsed: 620), [.passThrough])
    }

    func testHoldUpCanStandAloneWithoutSwallowingShortClicksOrHorizontalGestures() {
        config.keys[.middle]?.hold = "none"
        config.keys[.middle]?.holdUp = "paste"
        armHoldUp()
        XCTAssertEqual(release(elapsed: 600), [.consume])
        armHoldUp()
        XCTAssertEqual(move(0, -90), [.consume])
        XCTAssertEqual(release(0, -90, elapsed: 600), [.executeAction(actionID: "paste", context: .browser), .consume])

        guard case let .scheduleHoldTimer(click, _) = press().first else { return XCTFail() }
        XCTAssertEqual(release(), [.cancelHoldTimer(token: click), .executeAction(actionID: "copy", context: .browser), .consume])
        for (dx, dy, action) in [(0.0, -90.0, "none"), (-55, 0, "back"), (55, 0, "forward")] {
            guard case let .scheduleHoldTimer(token, _) = press().first else { return XCTFail() }
            XCTAssertEqual(move(dx, dy), [.cancelHoldTimer(token: token), .consume])
            XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: config), [])
            XCTAssertEqual(release(dx, dy, elapsed: 600), action == "none" ? [.consume] :
                [.executeAction(actionID: action, context: .browser), .consume])
        }
    }

    func testHoldUpUsesReleasePositionAndConfiguredThresholdWithoutMoveEvents() {
        config.keys[.middle]?.holdUp = "pinClipboard"
        config.preferences.dragThresholdPx = 36
        for (dx, dy) in [(0.0, -35.0), (35, -36), (0, 60)] {
            armHoldUp()
            XCTAssertEqual(release(dx, dy, elapsed: 600), [.consume])
        }
        armHoldUp()
        XCTAssertEqual(release(0, -36, elapsed: 600), [.executeAction(actionID: "pinClipboard", context: .browser), .consume])
    }

    func testReturningFromHoldUpOrReleasingOffAxisCancelsBothCommands() {
        config.keys[.middle]?.holdUp = "paste"
        for (x, y) in [(0.0, 0.0), (75, -5), (0, 60)] {
            armHoldUp()
            XCTAssertEqual(move(0, -85), [.consume])
            XCTAssertEqual(move(x, y), [.consume])
            XCTAssertEqual(release(x, y, elapsed: 700), [.consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testHoldUpCancelsAcrossApplicationsOrOnReset() {
        config.keys[.middle]?.holdUp = "paste"
        let other = AppExecutionContext(bundleIdentifier: "com.apple.finder")
        let up = Point2D(x: origin.x, y: origin.y - 80)
        armHoldUp()
        XCTAssertEqual(move(0, -80), [.consume])
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: up, config: config,
                                            appContext: other, nowMs: 1600), [.consume])
        XCTAssertEqual(engine.state, .idle)
        armHoldUp()
        XCTAssertEqual(engine.reset(), [])
        XCTAssertEqual(release(0, -80, elapsed: 600), [.passThrough])
        config.rules = [AppRule(name: "Safari", bundleIdentifier: app.bundleIdentifier, gestureEnabled: false)]
        XCTAssertEqual(press(), [.passThrough])
    }

    func testUnassignedHoldDoesNotRunClickOnRelease() {
        config.keys[.middle]?.hold = "none"
        let delay = Double(config.preferences.holdDelayMs)
        XCTAssertEqual(press(), [.consume])
        XCTAssertEqual(release(elapsed: delay), [.consume])
        press()
        XCTAssertEqual(release(elapsed: delay - 1), [.executeAction(actionID: "copy", context: .browser), .consume])
        config.keys[.middle]?.click = "none"
        config.keys[.middle]?.left = "none"
        press()
        XCTAssertEqual(release(), [.consume])
        press()
        XCTAssertEqual(release(-80), [.consume])
    }

    func testFlickWithoutMoveEventsUsesConfiguredHorizontalThreshold() {
        config.keys[.middle]?.hold = "none"
        config.preferences.dragThresholdPx = 30
        for (x, y) in [(29.0, 0.0), (30, 28), (0, -100), (0, 100)] {
            press()
            XCTAssertEqual(release(x, y), [.consume])
            XCTAssertEqual(engine.state, .idle)
        }
        press()
        XCTAssertEqual(release(30), [.executeAction(actionID: "forward", context: .browser), .consume])
    }

    func testReturningOrChangingDirectionDoesNotFireAStaleCommand() {
        config.keys[.middle]?.hold = "none"
        for (x, y) in [(0.0, 0.0), (65, 0), (-40, 80)] {
            press()
            XCTAssertEqual(move(-50), [.consume])
            XCTAssertEqual(move(x, y), [.consume])
            XCTAssertEqual(release(x, y), [.consume])
        }
        press()
        XCTAssertEqual(move(-50), [.consume])
        let other = AppExecutionContext(bundleIdentifier: "com.apple.finder")
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: .init(x: 450, y: 350),
                                            config: config, appContext: other), [.consume])
    }

    func testOneDesktopDirectionCanCoexistWithACustomCommand() {
        config.keys[.middle]?.hold = "none"
        config.keys[.middle]?.right = "next"
        press()
        XCTAssertEqual(release(-55), [.executeAction(actionID: "back", context: .browser), .consume])
        press()
        XCTAssertEqual(move(8), [.spaceSwipe(phase: .began, displacement: 8), .consume])
        XCTAssertEqual(release(90), [.spaceSwipe(phase: .ended, displacement: 90), .consume])
        press()
        XCTAssertEqual(move(40), [.spaceSwipe(phase: .began, displacement: 40), .consume])
        XCTAssertEqual(move(-70), [.spaceSwipe(phase: .changed, displacement: 0), .consume])
        XCTAssertEqual(release(-70), [.spaceSwipe(phase: .ended, displacement: 0), .consume])
    }

    func testReversedDesktopDestinationsKeepContinuousSignedDisplacement() {
        config.keys[.middle]?.hold = "none"
        config.keys[.middle]?.left = "next"
        config.keys[.middle]?.right = "prev"
        press()
        XCTAssertEqual(move(-12), [.spaceSwipe(phase: .began, displacement: 12), .consume])
        XCTAssertEqual(move(-180), [.spaceSwipe(phase: .changed, displacement: 180), .consume])
        XCTAssertEqual(release(-200), [.spaceSwipe(phase: .ended, displacement: 200), .consume])
        press()
        XCTAssertEqual(move(45), [.spaceSwipe(phase: .began, displacement: -45), .consume])
        XCTAssertEqual(engine.reset(), [.spaceSwipe(phase: .cancelled, displacement: -45)])
    }
}
