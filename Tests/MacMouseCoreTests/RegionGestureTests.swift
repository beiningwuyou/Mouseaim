import XCTest
@testable import MacMouseCore

final class RegionGestureTests: XCTestCase {
    private let engine = MouseGestureEngine()
    private var config = MacMouseConfiguration.default
    private let finder = AppExecutionContext(bundleIdentifier: "com.apple.finder")
    private let other = AppExecutionContext(bundleIdentifier: "com.apple.Safari")
    private let start = Point2D(x: 140, y: 160)
    private let end = Point2D(x: 275, y: 340)

    private func press() throws -> UInt64 {
        let outputs = engine.handleMouseDown(button: .right, at: start, nowMs: 0, config: config, appContext: finder)
        let token = try XCTUnwrap(outputs.compactMap { output -> UInt64? in
            if case let .scheduleHoldTimer(token, _) = output { return token }
            return nil
        }.first)
        XCTAssertEqual(outputs, [.scheduleHoldTimer(token: token, delayMs: config.preferences.holdDelayMs), .consume])
        return token
    }

    private func arm() throws {
        let token = try press()
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        XCTAssertEqual(engine.state, .regionArmed(origin: start, app: finder))
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
    }

    private func begin() throws {
        try arm()
        let first = Point2D(x: 143, y: 164)
        XCTAssertEqual(move(to: first), [.beginCapture(start), .updateCapture(first), .consume])
        XCTAssertEqual(engine.state, .selectingRegion(origin: start, app: finder))
    }

    private func move(to point: Point2D, app: AppExecutionContext? = nil) -> [GestureEngineOutput] {
        engine.handleMouseMovedOrDragged(button: .right, at: point, config: config, appContext: app ?? finder)
    }

    private func release(at point: Point2D, app: AppExecutionContext? = nil) -> [GestureEngineOutput] {
        engine.handleMouseUp(button: .right, at: point, config: config, appContext: app ?? finder)
    }

    private func down(_ button: MouseButtonID, app: AppExecutionContext? = nil) -> [GestureEngineOutput] {
        engine.handleMouseDown(button: button, at: end, nowMs: 500, config: config, appContext: app ?? finder)
    }

    private func up(_ button: MouseButtonID, app: AppExecutionContext? = nil) -> [GestureEngineOutput] {
        engine.handleMouseUp(button: button, at: end, config: config, appContext: app ?? finder)
    }

    func testArmedMiddleClickSelectsRecordingBeforeTheFirstDrag() throws {
        try arm()
        XCTAssertEqual(down(.middle), [.consume])
        XCTAssertEqual(up(.middle), [.consume])
        XCTAssertEqual(move(to: end), [.beginCapture(start), .setRecordingIntent(true), .updateCapture(end), .consume])
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
        XCTAssertEqual(engine.state, .idle)
        try begin()
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
    }

    func testMiddleClickWhileSelectingTogglesOnlyOncePerPressEvenWithNativeBinding() throws {
        config.keys[.middle] = KeyBinding(click: "native")
        try begin()
        XCTAssertEqual(down(.middle), [.setRecordingIntent(true), .consume])
        XCTAssertEqual(down(.middle), [.consume])
        XCTAssertEqual(up(.middle), [.consume])
        XCTAssertEqual(move(to: end), [.updateCapture(end), .consume])
        XCTAssertEqual(down(.middle), [.setRecordingIntent(false), .consume])
        XCTAssertEqual(up(.middle), [.consume])
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
        XCTAssertEqual(down(.middle), [.passThrough])
        XCTAssertEqual(up(.middle), [.passThrough])
    }

    func testMiddleDragTracksRightSelectionAndLateMiddleReleaseIsConsumed() throws {
        try arm()
        XCTAssertEqual(down(.middle), [.consume])
        let output = engine.handleMouseMovedOrDragged(button: .middle, at: end, config: config)
        XCTAssertEqual(output, [.beginCapture(start), .setRecordingIntent(true), .updateCapture(end), .consume])
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .middle, at: end, config: config), [.consume])
        XCTAssertEqual(up(.middle), [.consume])
        XCTAssertTrue(engine.pendingCaptureReleases.isEmpty)
        let next = down(.middle)
        guard case .scheduleHoldTimer(let token, _) = next.first else { return XCTFail("Missing panel hold timer") }
        XCTAssertEqual(up(.middle), [.cancelHoldTimer(token: token), .replayNativeClick(button: .middle, location: end), .consume])
    }

    func testStationaryChordAndDegenerateSelectionDoNotOpenMenuOrCapture() throws {
        for count in 1...2 {
            try arm()
            for _ in 0..<count {
                XCTAssertEqual(down(.middle), [.consume])
                XCTAssertEqual(up(.middle), [.consume])
            }
            XCTAssertEqual(release(at: start), [.consume])
        }
        try begin()
        XCTAssertEqual(down(.middle), [.setRecordingIntent(true), .consume])
        XCTAssertEqual(release(at: start), [.cancelCapture, .consume])
        XCTAssertEqual(up(.middle), [.consume])
        XCTAssertEqual(engine.state, .idle)
    }

    func testSnappedWindowCanFinishAnAxisAlignedDragButNotAcrossApps() throws {
        for point in [Point2D(x: start.x, y: end.y), Point2D(x: end.x, y: start.y)] {
            try arm()
            XCTAssertEqual(move(to: point), [.beginCapture(start), .updateCapture(point), .consume])
            let finish = engine.handleMouseUp(button: .right, at: point, config: config,
                                              appContext: finder, hasSnappedWindow: true)
            XCTAssertEqual(finish, [.finishCapture(point), .consume])
            try begin()
            let rejected = engine.handleMouseUp(button: .right, at: point, config: config,
                                                appContext: other, hasSnappedWindow: true)
            XCTAssertEqual(rejected, [.cancelCapture, .consume])
        }
    }

    func testEscapeAndWorkspaceResetSwallowBothChordReleases() throws {
        try begin()
        XCTAssertEqual(down(.middle), [.setRecordingIntent(true), .consume])
        XCTAssertEqual(engine.cancelCapture(), [.cancelCapture])
        XCTAssertEqual(up(.middle), [.consume])
        XCTAssertEqual(release(at: end), [.consume])

        try begin()
        XCTAssertEqual(down(.middle), [.setRecordingIntent(true), .consume])
        XCTAssertEqual(engine.reset(), [.cancelCapture])
        XCTAssertEqual(release(at: end, app: other), [.consume])
        XCTAssertEqual(up(.middle, app: other), [.consume])
        XCTAssertTrue(engine.pendingCaptureReleases.isEmpty)
        try begin()
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
    }

    func testFreshRightPressRecoversFromMissingReleaseAfterEscape() throws {
        try begin()
        XCTAssertEqual(engine.cancelCapture(), [.cancelCapture])
        try begin()
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
        XCTAssertTrue(engine.pendingCaptureReleases.isEmpty)
    }

    func testAppChangeOnEitherMiddleEventAbortsSelection() throws {
        try begin()
        XCTAssertEqual(down(.middle, app: other), [.cancelCapture, .consume])
        XCTAssertEqual(up(.middle, app: other), [.consume])
        XCTAssertEqual(release(at: end), [.consume])
        try begin()
        XCTAssertEqual(down(.middle), [.setRecordingIntent(true), .consume])
        XCTAssertEqual(up(.middle, app: other), [.cancelCapture, .consume])
        XCTAssertEqual(release(at: end), [.consume])
    }

    func testUnrelatedButtonDoesNotOverrideOrTriggerTheChord() throws {
        try begin()
        XCTAssertEqual(down(.left), [.passThrough])
        XCTAssertEqual(up(.left), [.passThrough])
        XCTAssertEqual(down(.back), [.consume])
        XCTAssertEqual(down(.middle), [.setRecordingIntent(true), .consume])
        XCTAssertEqual(up(.back), [.consume])
        XCTAssertEqual(up(.middle), [.consume])
        XCTAssertEqual(move(to: end), [.updateCapture(end), .consume])
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
    }

    func testRegionIsADedicatedRightHoldAndLegacyOptOutSurvivesCoding() throws {
        XCTAssertEqual(config.binding(for: .right), KeyBinding(click: "native", hold: "region"))
        XCTAssertFalse(ActionCatalog.assignableActionIDs(customActions: [:]).contains("region"))
        config.keys[.right]?.hold = "none"
        let restored = try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(restored.binding(for: .right).isPureNative)
    }

    func testShortPressOpensNativeContextMenuExactlyOnce() throws {
        config.preferences.holdDelayMs = 500
        let token = try press()
        let jitter = Point2D(x: 142, y: 161)
        XCTAssertEqual(move(to: jitter), [.consume])
        XCTAssertEqual(release(at: jitter), [
            .cancelHoldTimer(token: token), .replayNativeClick(button: .right, location: jitter), .consume
        ])
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        XCTAssertEqual(engine.state, .idle)
    }

    func testStationaryLongPressAndSmallJitterStillOpenNativeMenuWithoutOverlay() throws {
        for releasePoint in [start, Point2D(x: 140, y: 164)] {
            try arm()
            if releasePoint != start { XCTAssertEqual(move(to: releasePoint), [.consume]) }
            XCTAssertEqual(engine.state, .regionArmed(origin: start, app: finder))
            XCTAssertEqual(release(at: releasePoint), [
                .replayNativeClick(button: .right, location: releasePoint), .consume
            ])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testArmedCaptureIgnoresOtherButtonsAndBeginsOnlyOnDeliberateMovement() throws {
        try arm()
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .left, at: end, config: config), [.passThrough])
        XCTAssertEqual(engine.handleMouseUp(button: .left, at: end, config: config), [.passThrough])
        XCTAssertEqual(move(to: Point2D(x: 137, y: 157)), [.consume])
        XCTAssertEqual(move(to: end), [.beginCapture(start), .updateCapture(end), .consume])
        XCTAssertEqual(release(at: end), [.finishCapture(end), .consume])
    }

    func testHoldAndDragUsesReleasePointInAllQuadrants() throws {
        for x in [-180.0, 320.0] {
            for y in [-125.0, 410.0] {
                try begin()
                let finish = Point2D(x: x, y: y)
                XCTAssertEqual(move(to: end), [.updateCapture(end), .consume])
                XCTAssertEqual(release(at: finish), [.finishCapture(finish), .consume])
                XCTAssertEqual(engine.state, .idle)
            }
        }
    }

    func testDragBackOrNarrowSelectionCancelsWithoutMenuOrClipboardAction() throws {
        for point in [start, Point2D(x: 141, y: 250), Point2D(x: 0, y: 161)] {
            try begin()
            if point != start { XCTAssertEqual(move(to: end), [.updateCapture(end), .consume]) }
            XCTAssertEqual(release(at: point), [.cancelCapture, .consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testExplicitCancelSwallowsReleaseAndDoesNotAffectNextClick() throws {
        try begin()
        XCTAssertEqual(engine.cancelCapture(), [.cancelCapture])
        XCTAssertTrue(engine.cancelCapture().isEmpty)
        XCTAssertEqual(move(to: end), [.consume])
        XCTAssertEqual(release(at: end), [.consume])
        XCTAssertEqual(engine.state, .idle)
        let token = try press()
        XCTAssertEqual(release(at: start), [
            .cancelHoldTimer(token: token), .replayNativeClick(button: .right, location: start), .consume
        ])
    }

    func testEarlyDragRetainsOriginalRightButtonDrag() throws {
        let token = try press()
        XCTAssertEqual(move(to: Point2D(x: 143, y: 164)), [
            .cancelHoldTimer(token: token), .beginNativeDrag(button: .right, downAt: start), .passThrough
        ])
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        XCTAssertEqual(move(to: start), [.passThrough])
        XCTAssertEqual(release(at: end), [.passThrough])
        XCTAssertEqual(engine.state, .idle)
    }

    func testCancelBeforeMovementSuppressesBothSelectionAndRightClick() throws {
        try arm()
        XCTAssertTrue(engine.cancelCapture().isEmpty)
        XCTAssertEqual(move(to: end), [.consume])
        XCTAssertEqual(release(at: end), [.consume])
        XCTAssertEqual(engine.state, .idle)
    }

    func testArmedAppSwitchNeverReplaysClickOrStartsCapture() throws {
        try arm()
        XCTAssertEqual(move(to: end, app: other), [.consume])
        XCTAssertEqual(release(at: end), [.consume])
        try arm()
        XCTAssertEqual(release(at: start, app: other), [.consume])
        XCTAssertEqual(engine.state, .idle)
    }

    func testCrossAppInterruptionCancelsOnMoveOrRelease() throws {
        try begin()
        XCTAssertEqual(move(to: end, app: other), [.cancelCapture, .consume])
        XCTAssertEqual(release(at: end, app: other), [.consume])
        try begin()
        XCTAssertEqual(release(at: end, app: other), [.cancelCapture, .consume])
        XCTAssertEqual(engine.state, .idle)
    }

    func testResetCancelsPendingTimerOrActiveCaptureOnlyOnce() throws {
        let token = try press()
        XCTAssertEqual(engine.reset(), [.cancelHoldTimer(token: token)])
        XCTAssertTrue(engine.handleHoldTimerFired(token: token, config: config).isEmpty)
        try arm()
        XCTAssertTrue(engine.reset().isEmpty)
        XCTAssertEqual(engine.state, .idle)
        try begin()
        XCTAssertEqual(engine.reset(), [.cancelCapture])
        XCTAssertTrue(engine.reset().isEmpty)
        XCTAssertEqual(engine.state, .idle)
    }
}
