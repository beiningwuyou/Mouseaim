import XCTest
@testable import MacMouseCore

final class GestureEngineTests: XCTestCase {
    private let finderApp = AppExecutionContext(bundleIdentifier: "com.apple.finder", appName: "访达")
    private let safariApp = AppExecutionContext(bundleIdentifier: "com.apple.Safari", appName: "Safari")
    private let notesApp = AppExecutionContext(bundleIdentifier: "com.apple.Notes", appName: "备忘录")
    private var panelConfig: MacMouseConfiguration {
        var config = MacMouseConfiguration.default
        config.usesAppPanels = true
        config.keys[.middle] = KeyBinding(click: "native", hold: "panel", drag: "native")
        return config
    }

    private func openPanel(at origin: Point2D, bounds: Rect2D? = nil) throws -> MouseGestureEngine {
        let engine = MouseGestureEngine()
        let down = engine.handleMouseDown(button: .middle, at: origin, nowMs: 0, config: panelConfig, appContext: finderApp)
        let token = try XCTUnwrap(down.compactMap { output -> UInt64? in
            if case .scheduleHoldTimer(let token, _) = output { return token }
            return nil
        }.first)
        let fired = engine.handleHoldTimerFired(token: token, config: panelConfig, visibleBounds: bounds)
        let center = RadialWheelMath.clampedPanelCenter(origin: origin, visibleBounds: bounds)
        XCTAssertEqual(fired, [.openRadialPanel(center: center, context: .finder)])
        return engine
    }

    func testNativeLeftAndRightButtonsPassThroughUntouched() {
        let engine = MouseGestureEngine()
        var config = MacMouseConfiguration.default
        config.keys[.right]?.hold = "none"

        XCTAssertEqual(
            engine.handleMouseDown(button: .left, at: Point2D(x: 100, y: 100), nowMs: 0, config: config, appContext: finderApp),
            [.passThrough]
        )
        XCTAssertEqual(
            engine.handleMouseDown(button: .right, at: Point2D(x: 100, y: 100), nowMs: 10, config: config, appContext: finderApp),
            [.passThrough]
        )
        XCTAssertEqual(engine.state, .idle)
    }

    func testBackSideButtonClickAndSuppressedDrags() {
        let engine = MouseGestureEngine()
        let config = MacMouseConfiguration.default

        let down = engine.handleMouseDown(button: .back, at: Point2D(x: 200, y: 200), nowMs: 0, config: config, appContext: safariApp)
        XCTAssertEqual(down, [.consume])
        let up = engine.handleMouseUp(button: .back, at: Point2D(x: 205, y: 203), config: config, appContext: safariApp)
        XCTAssertEqual(up, [.executeAction(actionID: "back", context: .browser), .consume])
        XCTAssertEqual(engine.state, .idle)

        let cases = [
            Point2D(x: 150, y: 200),
            Point2D(x: 260, y: 200),
            Point2D(x: 200, y: 140),
            Point2D(x: 200, y: 260)
        ]
        for target in cases {
            _ = engine.handleMouseDown(button: .back, at: Point2D(x: 200, y: 200), nowMs: 100, config: config, appContext: finderApp)
            _ = engine.handleMouseMovedOrDragged(button: .back, at: target, config: config, appContext: finderApp)
            let release = engine.handleMouseUp(button: .back, at: target, config: config, appContext: finderApp)
            XCTAssertEqual(release, [.consume])
        }
    }

    func testFrontSideButtonClickForwardAndNoPan() {
        let engine = MouseGestureEngine()
        let config = MacMouseConfiguration.default

        _ = engine.handleMouseDown(button: .front, at: Point2D(x: 100, y: 100), nowMs: 0, config: config, appContext: safariApp)
        let clickOut = engine.handleMouseUp(button: .front, at: Point2D(x: 102, y: 101), config: config, appContext: safariApp)
        XCTAssertEqual(clickOut, [.executeAction(actionID: "forward", context: .browser), .consume])

        _ = engine.handleMouseDown(button: .front, at: Point2D(x: 100, y: 100), nowMs: 50, config: config, appContext: safariApp)
        let pan1 = engine.handleMouseMovedOrDragged(button: .front, at: Point2D(x: 130, y: 110), config: config, appContext: safariApp)
        XCTAssertEqual(pan1, [.consume])
        let pan2 = engine.handleMouseMovedOrDragged(button: .front, at: Point2D(x: 135, y: 125), config: config, appContext: safariApp)
        XCTAssertEqual(pan2, [.consume])
        let release = engine.handleMouseUp(button: .front, at: Point2D(x: 135, y: 125), config: config, appContext: safariApp)
        XCTAssertEqual(release, [.consume])
    }

    func testPanUsesLastPositionAndIgnoresOtherButtons() {
        let engine = MouseGestureEngine()
        var config = MacMouseConfiguration.default
        config.keys[.front] = KeyBinding(click: "copy", drag: "pan")
        let start = Point2D(x: 100, y: 100)
        let first = Point2D(x: 150, y: 110)
        let last = Point2D(x: 147, y: 120)

        _ = engine.handleMouseDown(button: .front, at: start, nowMs: 0, config: config, appContext: finderApp)
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .front, at: first, config: config),
                       [.panDelta(dx: 50, dy: 10), .consume])
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .back, at: start, config: config), [.passThrough])
        XCTAssertEqual(engine.handleMouseUp(button: .back, at: start, config: config), [.passThrough])
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .front, at: last, config: config),
                       [.panDelta(dx: -3, dy: 10), .consume])
        XCTAssertEqual(engine.handleMouseUp(button: .front, at: last, config: config), [.consume])
    }

    func testMiddleClickReplaysNativeOnceAndHold350msOpensRadialPanel() {
        let engine = MouseGestureEngine()
        let config = panelConfig
        let origin = Point2D(x: 500, y: 500)

        let down = engine.handleMouseDown(button: .middle, at: origin, nowMs: 0, config: config, appContext: finderApp)
        guard case .scheduleHoldTimer(let token, let delay) = down.first else {
            return XCTFail("Expected hold timer schedule")
        }
        XCTAssertEqual(delay, 350)
        let quickUp = engine.handleMouseUp(button: .middle, at: origin, config: config, appContext: finderApp)
        XCTAssertEqual(quickUp, [.cancelHoldTimer(token: token), .replayNativeClick(button: .middle, location: origin), .consume])
        let replayCount = quickUp.filter {
            if case .replayNativeClick = $0 { return true }
            return false
        }.count
        XCTAssertEqual(replayCount, 1)

        // Hold 350ms -> open panel -> drag top-left (slot 7 = "path" in finder) -> release executes "path"
        let down2 = engine.handleMouseDown(button: .middle, at: origin, nowMs: 100, config: config, appContext: finderApp)
        guard case .scheduleHoldTimer(let token2, _) = down2.first else {
            return XCTFail("Expected hold timer schedule")
        }
        let fired = engine.handleHoldTimerFired(token: token2, config: config)
        XCTAssertEqual(fired, [.openRadialPanel(center: origin, context: .finder)])

        let moveTopLeft = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: 420, y: 420), config: config, appContext: finderApp)
        XCTAssertEqual(moveTopLeft, [.updateRadialPanelHighlight(slotIndex: 7), .consume])

        let releaseTopLeft = engine.handleMouseUp(button: .middle, at: Point2D(x: 420, y: 420), config: config, appContext: finderApp)
        XCTAssertEqual(releaseTopLeft, [.closeRadialPanel, .executeAction(actionID: "path", context: .finder), .consume])
    }

    /// Regression test (Run #3 Item 1):
    /// Middle open panel -> hover UP (slot 0 = "new") -> directly mouseUp at center WITHOUT intermediate mouseMoved
    /// MUST cancel cleanly and NEVER fall back to stale highlight!
    func testRadialPanelHoverUpThenDirectCenterReleaseWithoutIntermediateMoveCancels() {
        let engine = MouseGestureEngine()
        let config = panelConfig
        let origin = Point2D(x: 500, y: 500)

        let down = engine.handleMouseDown(button: .middle, at: origin, nowMs: 0, config: config, appContext: finderApp)
        guard case .scheduleHoldTimer(let token, _) = down.first else {
            return XCTFail("Expected hold timer")
        }
        _ = engine.handleHoldTimerFired(token: token, config: config)

        // Hover directly UP -> highlights slot 0 ("new")
        let hoverUp = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: 500, y: 380), config: config, appContext: finderApp)
        XCTAssertEqual(hoverUp, [.updateRadialPanelHighlight(slotIndex: 0), .consume])

        // Directly release at origin center WITHOUT any intermediate mouseMoved event
        let releaseAtCenter = engine.handleMouseUp(button: .middle, at: origin, config: config, appContext: finderApp)
        XCTAssertEqual(releaseAtCenter, [.closeRadialPanel, .consume])
    }

    /// Regression test (Run #3 Item 1):
    /// Hover UP -> directly release outside outer ring limit MUST cancel cleanly!
    func testRadialPanelHoverUpThenOutOfRangeReleaseCancels() {
        let engine = MouseGestureEngine()
        let config = panelConfig
        let origin = Point2D(x: 500, y: 500)

        let down = engine.handleMouseDown(button: .middle, at: origin, nowMs: 0, config: config, appContext: finderApp)
        guard case .scheduleHoldTimer(let token, _) = down.first else {
            return XCTFail("Expected hold timer")
        }
        _ = engine.handleHoldTimerFired(token: token, config: config)
        _ = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: 500, y: 380), config: config, appContext: finderApp)

        // Release far outside outer limit (distance > 360 * 1.6 = 576)
        let releaseOut = engine.handleMouseUp(button: .middle, at: Point2D(x: 500, y: -300), config: config, appContext: finderApp)
        XCTAssertEqual(releaseOut, [.closeRadialPanel, .consume])
    }

    /// Regression test (Run #3 Item 1):
    /// Edge-clamped panel screen center matches coordinate space for angle & center-cancel calculations.
    func testRadialPanelClampedScreenEdgeCenterConsistency() {
        let engine = MouseGestureEngine()
        let config = panelConfig
        let screen = Rect2D(x: 0, y: 0, width: 1440, height: 900)
        // User presses middle near top-left edge (20, 20)
        let rawOrigin = Point2D(x: 20, y: 20)
        // Clamped center with 360 diameter + 8 margin = (188, 188)
        let expectedCenter = Point2D(x: 188, y: 188)

        let down = engine.handleMouseDown(button: .middle, at: rawOrigin, nowMs: 0, config: config, appContext: finderApp)
        guard case .scheduleHoldTimer(let token, _) = down.first else {
            return XCTFail("Expected hold timer")
        }
        let opened = engine.handleHoldTimerFired(token: token, config: config, visibleBounds: screen)
        XCTAssertEqual(opened, [.openRadialPanel(center: expectedCenter, context: .finder)])

        // Moving directly above clampedCenter (188, 68) highlights slot 0 ("new")
        let moveUp = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: 188, y: 68), config: config, appContext: finderApp)
        XCTAssertEqual(moveUp, [.updateRadialPanelHighlight(slotIndex: 0), .consume])

        // Releasing at clampedCenter (188, 188) cancels cleanly
        let releaseCenter = engine.handleMouseUp(button: .middle, at: expectedCenter, config: config, appContext: finderApp)
        XCTAssertEqual(releaseCenter, [.closeRadialPanel, .consume])
    }

    func testUtilityHitBoxesTakePriorityOverWheelAndCancelBelow() {
        let center = Point2D(x: 0, y: 0)
        func index(_ x: Double, _ y: Double) -> Int? {
            RadialWheelMath.actionIndex(from: center, to: Point2D(x: x, y: y))
        }
        XCTAssertEqual(index(0, 183.99), 4)
        XCTAssertEqual(index(-170, 184), 8)
        XCTAssertEqual(index(-102, 184), 9)
        XCTAssertEqual(index(-34, 184), 10)
        XCTAssertEqual(index(34, 184), 11)
        XCTAssertEqual(index(102, 184), 12)
        XCTAssertEqual(index(169.99, 247.99), 12)
        XCTAssertEqual(index(170, 216), 3)
        XCTAssertNil(index(-170, 248))
        XCTAssertNil(index(170, 248))
        XCTAssertNil(index(0, 310))
        XCTAssertEqual(index(-171, 248), 5)
        XCTAssertEqual(RadialWheelMath.slotIndex(from: center, to: Point2D(x: 0, y: 216)), 4)
    }

    func testUtilityHighlightAndReleaseExecuteAllFiveActions() throws {
        let origin = Point2D(x: 500, y: 500)
        let ids = ["snip", "record", "commands", "clipboard", "ai"]
        XCTAssertEqual(RadialWheelMath.utilityIDs, ids)
        for (index, action) in ids.enumerated() {
            let engine = try openPanel(at: origin)
            let point = Point2D(x: origin.x - 136 + Double(index) * 68, y: origin.y + 216)
            let move = engine.handleMouseMovedOrDragged(button: .middle, at: point, config: panelConfig, appContext: finderApp)
            XCTAssertEqual(move, [.updateRadialPanelHighlight(slotIndex: index + 8), .consume])
            let release = engine.handleMouseUp(button: .middle, at: point, config: panelConfig, appContext: finderApp)
            XCTAssertEqual(release, [.closeRadialPanel, .executeAction(actionID: action, context: .finder), .consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testReleaseBelowUtilityBarIgnoresPreviousHighlight() throws {
        let origin = Point2D(x: 500, y: 500)
        let engine = try openPanel(at: origin)
        let move = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: 500, y: 700), config: panelConfig)
        XCTAssertEqual(move, [.updateRadialPanelHighlight(slotIndex: 10), .consume])
        let release = engine.handleMouseUp(button: .middle, at: Point2D(x: 500, y: 748), config: panelConfig)
        XCTAssertEqual(release, [.closeRadialPanel, .consume])
    }

    func testClampedWheelAndToolbarDoNotFireWhenPointerStaysNearPress() throws {
        let screen = Rect2D(x: 0, y: 0, width: 1440, height: 900)
        let bottom = Point2D(x: 500, y: 860)
        XCTAssertEqual(RadialWheelMath.clampedPanelCenter(origin: bottom, visibleBounds: screen),
                       Point2D(x: 500, y: 644))
        for origin in [bottom, Point2D(x: 20, y: 20)] {
            let engine = try openPanel(at: origin, bounds: screen)
            let jitter = Point2D(x: origin.x + 2, y: origin.y + 2)
            XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .middle, at: jitter, config: panelConfig), [.consume])
            let release = engine.handleMouseUp(button: .middle, at: origin, config: panelConfig)
            XCTAssertEqual(release, [.closeRadialPanel, .consume])
        }
    }

    func testFrozenPointerCanSelectWheelUsingAccumulatedDeltas() throws {
        let origin = Point2D(x: 500, y: 500)
        let engine = try openPanel(at: origin)
        var tracker = DesktopDragTracker(origin: origin)
        var highlights: [GestureEngineOutput] = []
        for _ in 0..<12 {
            let point = tracker.move(location: origin, dx: 0, dy: -10)
            let moves = engine.handleMouseMovedOrDragged(button: .middle, at: point, config: panelConfig)
            highlights += moves.filter { $0 != .consume }
        }
        XCTAssertEqual(highlights, [.updateRadialPanelHighlight(slotIndex: 0)])
        let release = engine.handleMouseUp(button: .middle, at: tracker.release(location: origin), config: panelConfig)
        XCTAssertEqual(release, [.closeRadialPanel,
                                 .executeAction(actionID: panelConfig.wheelSlots(for: .finder)[0], context: .finder),
                                 .consume])
    }

    /// Regression test (Run #3 Item 2):
    /// Middle native drag (>12px) MUST NOT turn into a synthetic click on mouseUp!
    func testMiddleNativeDragDoesNotBecomeClickOnRelease() {
        let engine = MouseGestureEngine()
        let config = panelConfig
        let origin = Point2D(x: 300, y: 300)

        let down = engine.handleMouseDown(button: .middle, at: origin, nowMs: 0, config: config, appContext: safariApp)
        guard case .scheduleHoldTimer(let token, _) = down.first else {
            return XCTFail("Expected hold timer")
        }

        // Dragging > 12px cancels hold timer and begins native drag passthrough
        let drag1 = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: 340, y: 310), config: config, appContext: safariApp)
        XCTAssertEqual(drag1, [.cancelHoldTimer(token: token), .beginNativeDrag(button: .middle, downAt: origin), .passThrough])

        // Subsequent drag passes through untouched
        let drag2 = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: 380, y: 350), config: config, appContext: safariApp)
        XCTAssertEqual(drag2, [.passThrough])

        // MouseUp passes through untouched — ZERO replayNativeClick!
        let up = engine.handleMouseUp(button: .middle, at: Point2D(x: 380, y: 350), config: config, appContext: safariApp)
        XCTAssertEqual(up, [.passThrough])
        XCTAssertEqual(engine.state, .idle)
    }

    /// Regression test (Run #3 Item 2):
    /// Switching active app mid-gesture cancels pending action and prevents cross-app key injection.
    func testCrossAppSwitchAbortsGestureWithoutFiringAction() {
        let engine = MouseGestureEngine()
        let config = MacMouseConfiguration.default

        _ = engine.handleMouseDown(button: .back, at: Point2D(x: 200, y: 200), nowMs: 0, config: config, appContext: safariApp)
        // Active app switches to Finder before release
        let release = engine.handleMouseUp(button: .back, at: Point2D(x: 202, y: 200), config: config, appContext: finderApp)
        XCTAssertEqual(release, [.consume])
        XCTAssertEqual(engine.state, .idle)
    }

    func testDragCancelsPendingHoldTimerAndMutexPreventsDoubleTrigger() {
        let engine = MouseGestureEngine()
        var config = MacMouseConfiguration.default
        config.keys[.back]?.hold = "search"
        config.keys[.back]?.drag = "dirs"

        let down = engine.handleMouseDown(button: .back, at: Point2D(x: 100, y: 100), nowMs: 0, config: config, appContext: finderApp)
        guard case .scheduleHoldTimer(let token, _) = down.first else {
            return XCTFail("Expected hold timer")
        }

        let dragged = engine.handleMouseMovedOrDragged(button: .back, at: Point2D(x: 140, y: 100), config: config, appContext: finderApp)
        XCTAssertEqual(dragged, [.cancelHoldTimer(token: token), .consume])

        XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: config), [])

        let up = engine.handleMouseUp(button: .back, at: Point2D(x: 140, y: 100), config: config, appContext: finderApp)
        XCTAssertEqual(up, [.executeAction(actionID: "next", context: .finder), .consume])
    }

    func testAppRuleDisablesGesturesAndResetClosesOpenPanelSafely() {
        let engine = MouseGestureEngine()
        var config = panelConfig
        config.rules.append(AppRule(name: "Blender", bundleIdentifier: "org.blenderfoundation.blender", profile: .global, gestureEnabled: false, scrollEnabled: false))

        let blender = AppExecutionContext(bundleIdentifier: "org.blenderfoundation.blender", appName: "Blender")
        XCTAssertEqual(
            engine.handleMouseDown(button: .back, at: Point2D(x: 10, y: 10), nowMs: 0, config: config, appContext: blender),
            [.passThrough]
        )

        let down = engine.handleMouseDown(button: .middle, at: Point2D(x: 200, y: 200), nowMs: 10, config: config, appContext: finderApp)
        if case .scheduleHoldTimer(let token, _) = down.first {
            _ = engine.handleHoldTimerFired(token: token, config: config)
        }
        XCTAssertEqual(engine.reset(), [.closeRadialPanel])
        XCTAssertEqual(engine.state, .idle)
    }

    func testSwapSideButtons() {
        var config = MacMouseConfiguration.default
        let origFront = config.binding(for: .front)
        let origBack = config.binding(for: .back)
        config.swapSideButtons()
        XCTAssertEqual(config.binding(for: .front), origBack)
        XCTAssertEqual(config.binding(for: .back), origFront)
    }
}
